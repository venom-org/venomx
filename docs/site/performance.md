---
title: Performance
order: 190
section: Run and look up
---

venomx keeps a full terminal emulator per pane in the server and another in
each attached client. `test/muxbench.py` compares it with the multiplexers it
replaces by driving each one's real client on a PTY, the way a person would.

## Results

200×50 pane, 16 MiB flood, 5 trials, medians, venomx built with
ReleaseFast. AMD Ryzen 7 9800X3D (performance governor), Linux 7.3; tmux
3.8a, zellij 0.46.1, tuios 0.13.3, each with its default config.

**Text with heavy styling** (256-colour foreground plus bold or dim on every
word):

| Metric | Better | venomx | tmux | zellij | tuios |
|---|---|---|---|---|---|
| Flood throughput (MiB/s) | higher | **133.0** | 25.2 | 109.2 | 87.7 |
| Flood CPU (s) | lower | 0.24 | 0.46 | **0.18** | 0.45 |
| Startup (ms) | lower | **16.3** | 19.2 | 104.2 | 68.5 |
| Echo latency p50 / p90 (ms) | lower | 0.59 / 0.68 | **0.31 / 0.39** | 0.62 / 0.72 | 1.59 / 1.66 |
| Idle memory, PSS (MiB) | lower | 16.6 | **4.4** | 57.8 | 83.5 |
| Memory after flood (MiB) | lower | 34.6 | **6.6** | 95.0 | 124.5 |

**Plain ASCII:**

| Metric | Better | venomx | tmux | zellij | tuios |
|---|---|---|---|---|---|
| Flood throughput (MiB/s) | higher | **896.5** | 77.9 | 502.5 | 197.5 |
| Flood CPU (s) | lower | **0.04** | 0.19 | 0.06 | 0.21 |
| Startup (ms) | lower | **16.4** | 19.8 | 104.2 | 69.6 |
| Echo latency p50 / p90 (ms) | lower | 0.62 / 0.68 | **0.30 / 0.39** | 0.63 / 0.71 | 1.60 / 1.67 |
| Idle memory, PSS (MiB) | lower | 16.6 | **4.4** | 57.9 | 81.4 |
| Memory after flood (MiB) | lower | 26.4 | **5.8** | 78.3 | 109.9 |

tmux keeps 2000 lines of history by default and zellij 10000; venomx keeps
at least 2000.

venomx starts fastest and floods fastest, and on plain ASCII it also uses
the least CPU. zellij uses the least CPU on styled text, and tmux has the
lowest echo latency and memory. venomx comes second on each of those.

Styled text is the harder case for venomx: the server gets ahead of the
attached screen, which then skips to the newest screen a few times instead
of drawing every one in between. Nothing is lost from the pane or its
history. A flood with those skips leaves more memory in use than one
without, which is why the styled figure is higher than the plain one.

## What is measured

- **Startup:** from launch until the pane's first text shows.
- **Echo latency:** from a keystroke to its echo on screen.
- **Flood:** throughput and CPU time while a pane prints 16 MiB.
- **Memory:** PSS summed over each multiplexer's client and server
  processes, idle and after the flood.

The harness plays the host terminal: it reads all output and answers the
usual queries (device attributes, cursor position, colours, size), but draws
nothing, so the numbers measure the multiplexer and not a terminal emulator.
Each trial starts in fresh HOME and XDG directories, and the first trial is a
warmup.

## Run it yourself

```sh
zig build bench-compare -Doptimize=ReleaseFast                  # every installed multiplexer
zig build bench-compare -Doptimize=ReleaseFast -- --data sgr --report sgr.json
python3 test/muxbench.py --compare old.json new.json            # deltas; >10% regressions marked !
```

Multiplexers that are not installed are skipped. `--mux`, `--tmux`,
`--zellij` and `--tuios` choose which run and which binaries they use.
