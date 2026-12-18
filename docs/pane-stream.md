# The pane-stream component

Notes for working on venomx itself, or for embedding its pane-stream module. The user guide is in
[site/](site/index.md); the measured defaults are in
[pane-stream-defaults.md](pane-stream-defaults.md).

## The server side

The `pane-stream` build module implements the daemon side of the pane-stream protocol.
It imports venom-term's headless `vt` module; no renderer is loaded. The
installed daemon embeds it alongside the schema dispatcher.

- `Server.init(allocator, source)` borrows the daemon's lifetime
  `venomx/<uuid>` identity. `createPane(size)` allocates monotonically
  increasing IDs. `pane.spawn(argv, try server.readerWake())` owns the PTY
  and child process; `pane.vt` is the authoritative terminal for capture and
  agent queries.
- Install `server.handler()` on `proto.Server`, negotiate
  `venomx.pane_stream`, and set `server.control` to the product's
  `proto.Dispatcher.handler()` to share binary CONTROL and NDJSON traffic.
  Set `authorize` to the product's pane-scoped grant resolver. The default
  grants read only; no client-provided JSON can make a watcher a writer.
- Call `server.pump(monotonic_ms)` around `proto.Server.poll(...)` on one
  reactor thread. Each live PTY has a reader thread of its own that reads the
  master into a bounded queue (256 KiB); the reactor emulates from that queue
  and does everything else: input writes, resizes, frames. Before the owner
  sleeps it calls `server.sleeping()`, which returns false when a reader
  already has output, and adds `server.wakeFd()` to its wait set with pending
  PTY input writability, socket work and held resize deadlines; after the
  wait it calls `server.woke(raised)`. Readers raise that fd only while the
  owner sleeps, so a busy reactor costs them no syscall. No hidden timers are
  created. Never block the reactor writing a client. Each pump emulates at
  most 64 KiB per pane within a time budget, then queues at most one frame per
  empty connection, rotating pane streams. A full queue stops its reader, so
  the program blocks in `write` instead of the daemon growing.
  Destroy the transport before the component so disconnect callbacks run
  while its borrowed connections and streams are alive.
- `removePane` joins the reader, closes the master, queues CLOSE after any
  in-flight frame drains, refuses new attaches and releases the pane after
  its final attachment closes. Process exit is reported only after every byte
  the program wrote before it is emulated (within 500 ms of the reap), then
  the reader stops; the pane stays for snapshots until explicit removal.
- `pane.observers` forwards validated OSC 7501 and OSC 133 observations from
  the authoritative parser. Strings are borrowed during the callback;
  observers must not reenter the same Vt. The product owns event publication.
  Observations never come from attached clients, and they cannot grant rights
  or establish trusted execution results.

Each pane retains a bounded ring of raw output with ordered resize markers.
Clients have independent cursors into it. Snapshot prefixes and history are
owned per stream and emitted lazily; live bytes take priority over history.
History records too large for the negotiated frame limit, or beyond the
requested row budget, end backfill early with LAST. Epoch changes end it
with LAST|ABORTED. Repeated overflow encodes at most one snapshot per second.

The reactor can emulate a flood faster than a client takes it for a moment,
while the client draws. When a pane's fastest live stream is more than half
its backlog limit behind, the pane may skip emulating while that stream
catches up, from a small time credit: at most 4 ms, earned back at 5% of
elapsed time. A stream that spends the credit, or overflows, is slower than
the program. For it a resync is the fast path, so the pane stops waiting
until the stream has kept up for 150 ms. Meanwhile it overflows and resyncs
as without the credit. A stuck client costs a pane the credit once. A pane
with no client never waits. A slow watcher next to a faster stream holds
nothing.
A `vt` snapshot uses a ground-state offset and waits if its unfinished
sequence is older than the retained ring.

`stream.Config` has the protocol defaults and validation. `pane.reconfigure`
changes the policy at the next activity and ring storage at the next PTY
feed. The embedding product exposes these fields through its JSON config
and the config verbs. No-client panes continue to read, emulate and retain output.
Input and terminal query replies enter one bounded, nonblocking queue;
input frames cannot interleave. Host colors come from the active writer,
then the latest writer that reported colors, and never from a watcher.

## The screen's side

One binary connection carries CONTROL (`session.get`, the `workspace.*` event
subscription staged through its checkpoint, bound verbs) and one odd-ID
stream per displayed pane. Each stream has its own venom-term `Vt` (no query
replies, no OSC side effects), offset check, snapshot decoder and backfill:
the pane paints at `READY`, history rows still in flight show as a loading
band, a PTY gap or misplaced `RESIZE` sends `RESYNC` for that stream only,
and the old screen stays up until the new `READY`. A lost connection
reconnects for up to 5 s and resumes each stream at its applied offset.

Raw attach (`attach --pane p0 --raw=true`) skips the client VT; its design and
measurements are in [raw-attach.md](raw-attach.md).

## Tests

The component's tests cover two clients, overflow isolation and resync, offset
resume with resize replay, stale resume fallback, ghostty prefix/history
restoration, epoch aborts, VT continuations, input grants and ordering, size
policies, host colors, config validation/reload, and two real Unix socket
clients sharing a shell PTY through exit. All use `std.testing.allocator`.

`zig build test` also runs the screen against the real stream server in memory
(backfill, pending rows, gap and resize resync, resume, removal, topology,
local scroll/selection) and `test/attach.py`, which drives two real attach
processes on PTYs and reads their screens through a test-only Vt helper. It
runs the installed binary through headless socket acceptance (including two
clients, detach/reattach, split/removal, scoped grants, spawn rollback, OSC
ordering and shutdown) and the packaged venom-std agent-contract suite using
its event-only stream profile. Resource creation and layout tests inject
allocation failures with the testing allocator and check for leaked state,
PTYs, children and principals.
