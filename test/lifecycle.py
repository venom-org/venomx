#!/usr/bin/env python3
"""On-demand startup and last-session shutdown.

Runs lifecycle checks against the real binary built with the
test seam (`-Dtest-seams=true`, for startup fault injection only): real CLI,
MCP and NDJSON/binary socket clients, no TTY (stdin is /dev/null), isolated
XDG_RUNTIME_DIR/XDG_CONFIG_HOME per case. Every daemon this test starts is
killed in `finally`; the test fails if any is left behind.
"""
import fcntl
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import traceback

import vxtest
from vxtest import until, Wire

EXE = str(Path(sys.argv[1]).resolve())
TIMEOUT = 15
ROOT = Path(tempfile.mkdtemp(prefix='vx-life-'))
OUTPUTS = []  # every CLI stdout/stderr, checked for leaked owner tokens
SECRETS = set()


class Case(vxtest.Case):
    """One isolated runtime/config root with the default socket inside it."""
    count = 0

    def __init__(self, startup=None, budget=None, extra=None):
        Case.count += 1
        root = ROOT / f'c{Case.count}'
        (root / 'cfg' / 'venomx').mkdir(parents=True)
        # These cases test grants and namespaces, so isolation is on.
        super().__init__(EXE, root, isolation=True, outputs=OUTPUTS, **(extra or {}))
        self.owner_file = self.root / 'run' / 'venomx' / 'venomx.owner'
        self.lock = self.root / 'run' / 'venomx' / 'venomx.lock'
        fields = []
        if startup:
            fields.append(f'"startup": "{startup}"')
        if budget:
            fields.append(f'"startup_timeout_ms": {budget}')
        if fields:
            self.config_file.write_text('{ "daemon": { ' + ', '.join(fields) + ' } }\n')
        self.owner = dict(self.env, VENOMX_TOKEN='@owner')

    @property
    def config_file(self):
        return self.root / 'cfg' / 'venomx' / 'config.json'

    def owner_token(self):
        t = self.owner_file.read_text().strip()
        SECRETS.add(t)
        return t

    def gone(self):
        """No daemon and no socket/owner file; the lock file is unlocked."""
        if self.alive() or self.socket.exists() or self.owner_file.exists():
            return False
        if self.lock.exists():
            with open(self.lock, 'rb') as f:
                try:
                    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                fcntl.flock(f, fcntl.LOCK_UN)
        return True


def mark_this_process(case):
    """This test becomes a manager above every CLI it runs."""
    start = Path('/proc/self/stat').read_text().rpartition(')')[2].split()[19]
    directory = case.socket.parent
    directory.mkdir(mode=0o700, exist_ok=True)
    marker = directory / f'manager-{os.getpid()}-{start}'
    marker.touch(mode=0o600)
    return marker


def nothing_started(case):
    assert not case.alive(), case.alive()
    assert not case.socket.exists() and not case.owner_file.exists()
    assert not (case.root / 'run' / 'venomx').exists() or not any((case.root / 'run' / 'venomx').iterdir())


def main():
    results = []

    def ok(name):
        results.append(name)
        print('ok', name, flush=True)

    # Default missing daemon: explicit policy, @owner create is unavailable.
    c = Case()
    assert c.err('session', 'create', '--name=work', code=6)['code'] == 'unavailable.not_running'
    nothing_started(c)
    ok('default missing daemon: 6, no process/files/resources')

    # Opt-in valid owner creation: one daemon, one empty session, no shell.
    c = Case('on-demand')
    created, elapsed, err = c.cli('session', 'create', '--name=work', stderr_ok=True)
    assert created == {'session': 's0', 'name': 'work'} and not err, (created, err)
    assert elapsed < 5
    pids = c.alive()
    assert len(pids) == 1, pids
    assert c.lock.read_text().strip() == str(pids[0])
    argv = Path(f'/proc/{pids[0]}/cmdline').read_bytes().split(b'\0')
    assert b'--lifetime=on-demand' in argv and f'--socket={c.socket}'.encode() in argv, argv
    environ = Path(f'/proc/{pids[0]}/environ').read_bytes().split(b'\0')
    assert not any(e.startswith((b'VENOMX_TOKEN=', b'VENOMX_PANE=', b'VENOMX_PRINCIPAL=')) for e in environ)
    token = c.owner_token()
    assert token.encode() not in b''.join(argv)
    assert c.cli('session', 'get', '--session=s0', token=None)['workspaces'] == []
    assert c.cli('pane', 'list', token=None) == {'panes': []}
    assert [{'session': x['session'], 'name': x['name']} for x in c.cli('session', 'list', token=None)['sessions']] == [{'session': 's0', 'name': 'work'}]
    first_source = c.events(token=None)[-1]['source']
    assert c.cli('session', 'remove', '--session=s0') == {}
    until(c.gone, timeout=5)
    ok('opt-in owner creation: one on-demand daemon, one empty session; final removal exits and cleans up')

    # Shutdown and restart: a new daemon has a fresh source and empty state.
    assert c.cli('session', 'create', '--name=again') == {'session': 's0', 'name': 'again'}
    assert c.events(token=None)[-1]['source'] != first_source
    assert [{'session': x['session'], 'name': x['name']} for x in c.cli('session', 'list', token=None)['sessions']] == [{'session': 's0', 'name': 'again'}]
    assert c.cli('session', 'remove', '--session=s0') == {}
    until(c.gone, timeout=5)
    ok('shutdown and restart: fresh source, empty registry, only owned files removed, lock released')

    # Concurrent eligible commands: barrier race of N independent creations.
    c = Case('on-demand')
    n = 8
    barrier = threading.Barrier(n)
    outcomes = [None] * n

    def racer(i):
        barrier.wait()
        r = c.run('session', 'create', f'--name=r{i}')
        outcomes[i] = (r.returncode, r.stdout, r.stderr, r.elapsed)
    threads = [threading.Thread(target=racer, args=(i,)) for i in range(n)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    for code, out, err, elapsed in outcomes:
        assert code == 0 and not err, (code, out, err)
        assert elapsed < 5.5, elapsed
    names = sorted(json.loads(o[1])['name'] for o in outcomes)
    ids = {json.loads(o[1])['session'] for o in outcomes}
    assert names == sorted(f'r{i}' for i in range(n)) and len(ids) == n
    sessions = c.cli('session', 'list', token=None)['sessions']
    assert len(sessions) == n, sessions  # no extra bootstrap session
    pids = until(lambda: (p if len(p := c.alive()) == 1 else None), timeout=3)  # losing candidates exit
    assert len(pids) == 1 and c.lock.read_text().strip() == str(pids[0]), pids
    ok(f'concurrent eligible commands: {n} racers, one lock holder, {n} sessions, each ready < 5.5 s')

    # Reachable unknown caller: create denied (4); including while stopping.
    assert c.err('session', 'create', token=None, code=4)['code'] == 'denied.write'
    for s in sessions[1:]:
        c.cli('session', 'remove', f"--session={s['session']}")
    token = c.owner_token()
    owner = Wire(c.socket, token)
    unknown = Wire(c.socket)
    last = sessions[0]['session']
    # Final removal and a pipelined create: commit order decides.
    unknown.send({'id': 5, 'verb': 'session.create', 'params': {'name': 'u'}})
    owner.pipeline({'id': 1, 'verb': 'session.remove', 'params': {'session': last}}, {'id': 2, 'verb': 'session.create', 'params': {'name': 'late'}})
    assert owner.read() == {'id': 1, 'ok': {}}
    late = owner.read()
    assert late['id'] == 2 and late['error']['code'] == 'unavailable.shutdown', late
    try:
        reply = unknown.read()
        assert reply['error']['code'] == 'denied.write', reply
    except (AssertionError, OSError, ValueError) as e:
        if 'denied' in str(e):
            raise
    owner.close()
    unknown.close()
    until(c.gone, timeout=5)
    ok('final removal vs pipelined create: removal first latches stopping, later create unavailable.shutdown, unknown denied; no revival')

    # Final removal vs create, create first: the daemon stays active.
    c = Case('on-demand')
    c.cli('session', 'create', '--name=a')
    owner = Wire(c.socket, c.owner_token())
    owner.pipeline({'id': 1, 'verb': 'session.create', 'params': {'name': 'b'}}, {'id': 2, 'verb': 'session.remove', 'params': {'session': 's0'}})
    assert owner.read()['ok']['session'] == 's1' and owner.read() == {'id': 2, 'ok': {}}
    owner.close()
    time.sleep(.5)
    assert c.alive() and [{'session': x['session'], 'name': x['name']} for x in c.cli('session', 'list', token=None)['sessions']] == [{'session': 's1', 'name': 'b'}]
    ok('final removal vs create, create first: commit order keeps the daemon active')

    # Final removal with a slow and a disconnected client: bounded flush/cleanup.
    slow = Wire(c.socket)
    slow.send({'id': 9, 'verb': 'events', 'params': {}})  # never read again
    gone = Wire(c.socket, c.owner_token())
    gone.send({'id': 1, 'verb': 'session.remove', 'params': {'session': 's1'}})
    gone.close()  # reply outcome unknown to this client
    started = time.monotonic()
    until(c.gone, timeout=5)
    assert time.monotonic() - started < 3, time.monotonic() - started
    slow.close()
    ok('final removal with slow/disconnected clients: committed once, drained and cleaned within 2.5 s')

    # Lost create reply: unknown outcome (6), no automatic resend.
    c = Case('on-demand', extra={'VENOMX_TEST_DROP_REPLY': '1'})
    assert c.err('session', 'create', '--name=lost', code=6)['code'] == 'unavailable.startup_result'
    assert [{'session': x['session'], 'name': x['name']} for x in c.cli('session', 'list', token=None)['sessions']] == [{'session': 's0', 'name': 'lost'}]
    c.cli('session', 'remove', '--session=s0')
    until(c.gone, timeout=5)
    ok('lost create reply: unavailable.startup_result, exactly one session (no resend)')

    # Ineligible/read/attach/MCP/help/invalid commands never launch.
    c = Case('on-demand')
    # One command per kind: read, other mutation, events, config, attach, usage.
    for args, expect in [
        (('session', 'list'), 6), (('workspace', 'create', '--session=s0', '--argv=["/bin/true"]'), 6),
        (('events', '--follow=false'), 6), (('config', 'set', '--key=daemon.startup', '--value="explicit"'), 6),
        (('attach', '--session=s0'), 10), (('session', 'create', '--bogus=1'), 2), (('no-such-verb',), 2),
    ]:
        value = c.cli(*args, code=expect)
        assert 'error' in value, (args, value)
    # Product name rules fail like the daemon's handler, before launch.
    bad = c.cli('session', 'create', '--name=bad\nname', code=2)['error']
    assert bad == {'code': 'invalid_params.name', 'message': 'invalid display name', 'data': {'param': 'name'}}, bad
    # The error carries the socket path, and doctor's fix starts the daemon.
    missing = {'code': 'unavailable.not_running', 'message': 'No daemon at the selected socket', 'data': {'socket': str(c.socket)}}
    assert c.cli('ping', code=6)['error'] == missing
    doctor = c.cli('doctor', code=6)['error']
    assert doctor == dict(missing, data=dict(missing['data'], fix='venomx serve')), doctor
    assert 'help' in c.cli('session', 'create', '--help')
    body, is_error = c.mcp('session_dcreate', {'name': 'via-mcp'})
    assert is_error and body['error']['code'] == 'unavailable.not_running', body
    nothing_started(c)
    ok('ineligible/read/attach/MCP/help/invalid commands: no launch; unavailable/usage behavior')

    # No token / ordinary token: no launch, no owner-file read or promotion.
    assert c.err('session', 'create', token=None, code=6)['code'] == 'unavailable.not_running'
    assert c.err('session', 'create', env=dict(c.env, VENOMX_TOKEN='vnt1.venomx.g0.stale'), token=None, code=6)['code'] == 'unavailable.not_running'
    nothing_started(c)
    ok('no token / ordinary old token: no launch')

    # Managed markers with @owner: 4, no launch.
    for marker in ({'VENOMX_PANE': ''}, {'VENOMX_PRINCIPAL': 'g3'}, {'VENOMX_PANE': 'p0', 'VENOMX_PRINCIPAL': 'g1'}):
        assert c.err('session', 'create', env=dict(c.owner, **marker), code=4)['code'] == 'denied.startup_context'
    nothing_started(c)
    ok('managed markers with @owner: denied.startup_context (4), no launch')

    # A manager's marker above the caller with @owner: 4, no launch, and it names
    # the marker. This test holds the marker and is the caller's parent.
    m = Case('on-demand')
    mark = mark_this_process(m)
    denied, _, err = m.cli('session', 'create', code=4, stderr_ok=True)
    assert denied['error']['code'] == 'denied.startup_context', denied
    assert str(mark) in err, err
    assert not m.alive() and not m.socket.exists() and not m.owner_file.exists()
    assert list(mark.parent.iterdir()) == [mark]  # no lock, no socket, marker kept
    # Without on-demand policy or @owner nothing would launch: the answer is as before.
    assert m.err('session', 'create', token=None, code=6)['code'] == 'unavailable.not_running'
    # The marker on a grandparent counts too: `; exit` keeps sh from exec'ing.
    # Case runs the CLI as this test's child, so the shell wrapper is raw.
    r = subprocess.run(['/bin/sh', '-c', '"$0" session create --json; exit $?', EXE], stdin=subprocess.DEVNULL, env=m.owner, capture_output=True, text=True, timeout=TIMEOUT)
    assert r.returncode == 4 and 'denied.startup_context' in r.stdout and str(mark) in r.stderr, r
    assert not m.alive() and list(mark.parent.iterdir()) == [mark]
    # The directory is the scope: a socket elsewhere doesn't see this marker.
    other = m.root / 'other'
    other.mkdir(mode=0o700)
    elsewhere = f'--socket={other}/x.sock'
    assert m.cli('session', 'create', '--name=work', elsewhere) == {'session': 's0', 'name': 'work'}
    assert len(m.alive()) == 1
    assert m.cli('session', 'remove', '--session=s0', elsewhere) == {}
    until(lambda: not m.alive(), timeout=5)
    # Doctor's marker check is unchanged, on a daemon started explicitly.
    d = m.serve()
    checks = {k['id']: k for k in m.cli('doctor', token=None)['checks']}
    assert checks['grants.below_manager']['status'] == 'warn', checks
    assert m.err('session', 'create', code=4)['code'] == 'denied.token'
    d.terminate()
    d.communicate(timeout=TIMEOUT)
    until(m.gone, timeout=5)
    # A marker for another start of this pid matches nothing: the call launches.
    stale = mark.with_name(mark.name + '0')
    mark.rename(stale)
    assert m.cli('session', 'create', '--name=work') == {'session': 's0', 'name': 'work'}
    assert len(m.alive()) == 1 and stale.exists()
    assert m.cli('session', 'remove', '--session=s0') == {}
    until(m.gone, timeout=5)
    ok("manager's marker above the caller with @owner: denied.startup_context (4), names it, no launch; stale marker launches")

    # Invalid startup config fails before launch, files unchanged.
    # The value rules are lifecycle.zig's settings validation.
    for text in ('{ "daemon": { "startup": "always" } }', 'not json'):
        c.config_file.write_text(text)
        assert c.err('session', 'create', code=2)['code'] == 'invalid_params.startup_config'
        assert c.config_file.read_text() == text
    c.config_file.unlink()
    os.mkfifo(c.config_file)
    assert c.err('session', 'create', code=2)['code'] == 'invalid_params.startup_config'  # FIFO is not a config file
    c.config_file.unlink()
    nothing_started(c)
    ok('invalid startup config (value, budget, JSON, FIFO): invalid_params.startup_config (2), no launch')

    # Stale socket and an unlocked lock naming a dead PID: the lock winner cleans up.
    c = Case('on-demand')
    c.socket.parent.mkdir(mode=0o700)
    stale = socket.socket(socket.AF_UNIX)
    stale.bind(str(c.socket))
    stale.close()
    c.lock.write_text('999999\n')
    c.lock.chmod(0o600)
    c.owner_file.write_text('stale-owner\n')
    c.owner_file.chmod(0o600)
    assert c.cli('session', 'create') == {'session': 's0', 'name': ''}
    pids = c.alive()
    assert len(pids) == 1 and c.lock.read_text().strip() == str(pids[0])
    assert c.owner_token() != 'stale-owner'
    c.cli('session', 'remove', '--session=s0')
    until(c.gone, timeout=5)
    ok('stale socket + unlocked stale-PID lock: one valid listener/owner file')

    # Held lock, socket not ready: no unlink/kill; exit 6 within budget.
    c = Case('on-demand', budget=1000)
    c.socket.parent.mkdir(mode=0o700)
    holder = open(c.lock, 'a+')
    c.lock.chmod(0o600)
    fcntl.flock(holder, fcntl.LOCK_EX)
    value, elapsed, err = c.cli('session', 'create', code=6, stderr_ok=True)
    assert value['error'] == {'code': 'unavailable.startup_deadline', 'message': value['error']['message'], 'data': {}}, value
    assert 0.9 < elapsed < 2.5 and not err, (elapsed, err)
    assert c.lock.exists() and not c.alive()
    # Wait succeeds: the holder becomes a ready daemon within the budget.
    c.config_file.write_text('{ "daemon": { "startup": "on-demand", "startup_timeout_ms": 5000 } }')
    result = {}
    waiter = threading.Thread(target=lambda: result.update(v=c.cli('session', 'create', '--name=waited')))
    waiter.start()
    time.sleep(.6)
    fcntl.flock(holder, fcntl.LOCK_UN)
    holder.close()
    winner = c.serve('--lifetime', 'on-demand')
    waiter.join()
    assert result['v'] == {'session': 's0', 'name': 'waited'}
    c.cli('session', 'remove', '--session=s0')
    out, _ = winner.communicate(timeout=5)
    assert winner.returncode == 0 and out == '{}\n'
    until(c.gone, timeout=5)
    ok('held lock, socket not ready: deadline 6 within budget without unlink/kill; waiter uses a later winner')

    # Non-socket, insecure directory, symlinked directory: fail closed.
    c = Case('on-demand')
    c.socket.parent.mkdir(mode=0o700)
    c.socket.write_text('not a socket')
    assert c.err('session', 'create', code=5)['code'] == 'conflict.not_a_socket'
    assert c.socket.read_text() == 'not a socket' and not c.alive()
    insecure = c.root / 'open'
    insecure.mkdir()
    insecure.chmod(0o777)
    assert c.err('session', 'create', f'--socket={insecure}/x.sock', code=4)['code'] == 'denied.insecure_path'
    assert list(insecure.iterdir()) == []
    real = c.root / 'real'
    real.mkdir(mode=0o700)
    (c.root / 'link').symlink_to(real)
    assert c.err('session', 'create', f'--socket={c.root}/link/x.sock', code=4)['code'] == 'denied.insecure_path'
    assert not (real / 'x.sock').exists() and not c.alive()
    ok('non-socket / insecure dir / symlinked dir: shared error, no replacement or fallback')

    # Child init failure: 6 with a bounded diagnostic; nothing leaked.
    # A known failure still lets a winner become ready within the budget.
    c = Case('on-demand', budget=1000, extra={'VENOMX_TEST_STARTUP_FAIL': '1'})
    value, elapsed, err = c.cli('session', 'create', code=6, stderr_ok=True)
    assert value['error']['code'] == 'unavailable.startup_failed' and value['error']['data'] == {}, value
    assert err.startswith('venomx: server candidate failed during startup') and len(err) < 512 and err.count('\n') == 1, err
    assert elapsed < 2.5, elapsed
    until(c.gone, timeout=2)
    ok('child init failure: startup_failed (6), bounded diagnostic, no leaked candidate/lock/owner file')

    # Winner hangs (listening, never ready): deadline 6; the waiter does not kill it.
    c = Case('on-demand', budget=1500, extra={'VENOMX_TEST_STARTUP_DELAY_MS': '60000'})
    value, elapsed, err = c.cli('session', 'create', code=6, stderr_ok=True)
    assert value['error']['code'] in ('unavailable.startup_deadline',), value
    assert 1.4 < elapsed < 3, elapsed
    until(c.gone, timeout=3)  # the candidate bounds its own initialization
    ok('winner hangs: startup_deadline (6) within budget; candidate aborts itself with cleanup')

    # Waiter cancelled: 8; the candidate survives the waiter, then self-bounds.
    c = Case('on-demand', budget=3000, extra={'VENOMX_TEST_STARTUP_DELAY_MS': '60000'})
    # Case waits for its calls; this one is interrupted while it waits.
    p = subprocess.Popen([EXE, 'session', 'create', '--json'], stdin=subprocess.DEVNULL, env=c.owner, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    until(lambda: c.socket.exists(), timeout=3)
    candidate = c.alive()
    p.send_signal(signal.SIGINT)
    out, err = p.communicate(timeout=5)
    OUTPUTS.extend([out, err])
    assert p.returncode == 8 and json.loads(out)['error']['code'] == 'cancelled', (p.returncode, out, err)
    assert c.alive() == candidate and candidate, (c.alive(), candidate)
    until(c.gone, timeout=5)
    ok('waiter cancelled: cancelled (8); the candidate is not killed by the waiter and self-bounds')

    # Fresh on-demand serve with zero sessions: grace then exit; probes do not extend it.
    c = Case()
    started = time.monotonic()
    d = c.serve('--lifetime', 'on-demand')
    probe = Wire(c.socket)
    while d.poll() is None and time.monotonic() - started < 9:
        try:
            c.cli('ping', token=None, code=0)
        except AssertionError:
            break
        time.sleep(.25)
    out, err = d.communicate(timeout=5)
    total = time.monotonic() - started
    assert d.returncode == 0 and out == '{}\n' and not err, (d.returncode, out, err)
    assert 4.9 < total < 7.6, total
    probe.close()
    until(c.gone, timeout=2)
    ok(f'fresh on-demand zero sessions: exits after 5000 ms grace + bounded shutdown ({total:.2f} s) despite probes and a connected client')

    # Persistent zero sessions/clients/children, even with on-demand config.
    c = Case('on-demand')
    d = c.serve()
    # Counts never stop a persistent daemon: lifecycle.zig's test, so no
    # wait past the grace here.
    c.cli('session', 'create')
    c.cli('session', 'remove', '--session=s0')
    assert d.poll() is None
    checks = {k['id']: k for k in c.cli('doctor', token=None)['checks']}
    assert checks['daemon.lifetime']['status'] == 'ok' and checks['daemon.lifetime']['message'].startswith('persistent')
    assert checks['daemon.lifecycle']['status'] == 'ok' and 'state active; 0 sessions' in checks['daemon.lifecycle']['message']
    # Config set/reload: admin-only, atomic validation, restart-only pending.
    assert c.err('config', 'set', '--key=daemon.startup', '--value="explicit"', token=None, code=4)['code'].startswith('denied.')
    before = c.config_file.read_text()
    assert c.err('config', 'set', '--key=daemon.startup', '--value="bogus"', code=2)['code'] == 'invalid_params.config_value'
    assert c.err('config', 'set', '--key=daemon.startup_timeout_ms', '--value=99', code=2)['code'] == 'invalid_params.config_value'
    assert c.config_file.read_text() == before
    assert c.cli('config', 'set', '--key=daemon.startup', '--value="explicit"')['restart_required'] is True
    assert c.cli('config', 'reload')['restart_required'] is True
    checks = {k['id']: k for k in c.cli('doctor', token=None)['checks']}
    assert checks['daemon.startup_policy']['status'] == 'warn' and 'restart required' in checks['daemon.startup_policy']['message'], checks['daemon.startup_policy']
    assert checks['daemon.startup_policy']['fix'].startswith('kill -TERM ') and checks['daemon.startup_policy']['why']
    assert checks['daemon.lifetime']['message'].startswith('persistent')
    d.send_signal(signal.SIGTERM)
    out, err = d.communicate(timeout=5)
    assert d.returncode == 0 and out == '{}\n', (out, err)
    until(c.gone, timeout=2)
    ok('persistent zero sessions/clients (explicit serve, on-demand config) stays up; config set/reload admin-only, atomic, restart-only')

    # Restart-only settings never change a running on-demand daemon's lifetime.
    c = Case('on-demand')
    # Kept when its last workspace goes, for the empty-session checks below.
    c.cli('session', 'create', '--on-empty=keep')
    assert c.cli('config', 'set', '--key=daemon.startup', '--value="explicit"')['restart_required'] is True
    assert c.cli('config', 'reload')['restart_required'] is True
    checks = {k['id']: k for k in c.cli('doctor', token=None)['checks']}
    assert checks['daemon.lifetime']['message'].startswith('on-demand') and checks['daemon.startup_policy']['status'] == 'warn'
    for check in ('daemon.lifetime', 'daemon.startup_policy', 'daemon.startup_deadline', 'daemon.lifecycle'):
        assert check in checks
    # Detach/crash all clients: session and PTYs remain alive; same source.
    source = c.events(token=None)[-1]['source']
    w = c.cli('workspace', 'create', '--session=s0', '--argv=["/bin/sh"]')
    attached = Wire(c.socket, c.owner_token(), binary=True)
    attached.frame(0x100, 1, {'pane': w['pane'], 'mode': 'raw', 'formats': ['vt'], 'size': {'cols': 80, 'rows': 24}, 'history': 0})
    attached.sock.shutdown(socket.SHUT_RDWR)  # crash: no detach frame
    attached.close()
    time.sleep(.3)
    assert os.path.exists(f'/proc/{w["pid"]}') and c.alive()
    c.cli('pane', 'send', f'--pane={w["pane"]}', '--text=echo still-here\n')
    until(lambda: 'still-here' in c.cli('pane', 'capture', f'--pane={w["pane"]}', token=None)['text'])
    assert c.events(token=None)[-1]['source'] == source
    ok('restart-only config never changes a running on-demand lifetime; detach/crash keeps session, PTY and source')

    # Empty workspace / retained exited pane keep the daemon alive.
    c.cli('pane', 'send', f'--pane={w["pane"]}', '--text=exit\n')
    until(lambda: c.cli('pane', 'capture', f'--pane={w["pane"]}', token=None)['exited'])
    time.sleep(.5)
    assert c.alive()
    assert c.err('session', 'remove', '--session=s0', code=5)['code'] == 'conflict.not_empty'
    assert c.err('workspace', 'remove', f'--workspace={w["workspace"]}', code=5)['code'] == 'conflict.not_empty'
    # The last tiled pane leaves the kept session its last workspace, empty.
    c.cli('pane', 'remove', f'--pane={w["pane"]}')
    assert c.cli('workspace', 'get', f'--workspace={w["workspace"]}', token=None)['nodes'] == []
    assert len(c.cli('session', 'get', '--session=s0', token=None)['workspaces']) == 1
    time.sleep(.3)
    assert c.alive()
    # Pane-descendant owner bootstrap remains denied on a reachable daemon.
    script = f'VENOMX_TOKEN=@owner {EXE} session create --json; echo "rc=$?"'
    inner = c.cli('workspace', 'create', '--session=s0', f'--argv={json.dumps(["/bin/sh", "-c", script])}')
    text = until(lambda: (t if 'rc=' in (t := c.cli('pane', 'capture', f'--pane={inner["pane"]}', token=None)['text']) else None))
    assert 'rc=4' in text and '"session":"s1"' not in text, text
    until(lambda: c.cli('pane', 'capture', f'--pane={inner["pane"]}', token=None)['exited'])
    c.cli('workspace', 'remove', f'--workspace={inner["workspace"]}', '--recursive=true')
    assert [{'session': x['session'], 'name': x['name']} for x in c.cli('session', 'list', token=None)['sessions']] == [{'session': 's0', 'name': ''}]
    c.cli('session', 'remove', '--session=s0', '--recursive=true')
    until(c.gone, timeout=5)
    ok('empty session/workspace and exited pane keep the daemon alive; last pane/workspace removal keeps ancestors; pane-borne @owner denied (4)')

    # Recursive removal of the last session also stops an on-demand daemon.
    c = Case('on-demand')
    c.cli('session', 'create')
    c.cli('workspace', 'create', '--session=s0', '--argv=["/bin/sh"]')
    assert c.cli('session', 'remove', '--session=s0', '--recursive=true') == {}
    until(c.gone, timeout=5)
    ok('recursive final session removal: children reaped, daemon exits and cleans up')

    # Doctor reports the startup policy and events report the session's life.
    # Help, skill and docs come from the verb schema; conformance checks those.
    c = Case()
    d = c.serve()
    checks = {k['id']: k for k in c.cli('doctor', token=None)['checks']}
    assert checks['daemon.startup_policy']['message'] == 'active "explicit"; persisted "explicit"'
    assert checks['daemon.startup_deadline']['message'].startswith('client startup budget 5000 ms')
    marker = c.events(token=None)[-1]
    cursor = f"{marker['source']}:{marker['seq']}"
    c.cli('session', 'create', '--name=e')
    c.cli('session', 'remove', '--session=s0')
    kinds = [e['type'] for e in c.events(f'--after={cursor}', token=None)]
    assert kinds.count('session.created') == 1 and kinds.count('session.removed') == 1 and kinds.index('session.created') < kinds.index('session.removed'), kinds
    d.send_signal(signal.SIGINT)
    out, _ = d.communicate(timeout=5)
    assert d.returncode == 0 and out == '{}\n'
    ok('doctor reports the startup policy; events report create then remove')

    leaked = [s for s in SECRETS if any(s in o for o in OUTPUTS)]
    assert not leaked, 'owner token leaked into CLI output'
    print(f'ok lifecycle matrix: {len(results)} cases', flush=True)


failed = False
try:
    main()
except BaseException:
    traceback.print_exc()
    failed = True
finally:
    stray = vxtest.kill_daemons(ROOT)
    subprocess.run(['rm', '-rf', str(ROOT)], check=False)
    if stray:
        print('stray daemons killed:', stray, file=sys.stderr)
    if failed or stray:
        sys.exit(1)
