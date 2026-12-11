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
3.8, zellij 0.46.1, tuios 0.13.3, each with its default config.

**Text with heavy styling** (256-colour foreground plus bold or dim on every
word):

| Metric | Better | venomx | tmux | zellij | tuios |
|---|---|---|---|---|---|
| Flood throughput (MiB/s) | higher | 106.7 | 25.3 | **113.0** | 87.5 |
| Flood CPU (s) | lower | 0.24 | 0.45 | **0.18** | 0.46 |
| Startup (ms) | lower | **15.8** | 21.0 | 105.1 | 68.4 |
| Echo latency p50 / p90 (ms) | lower | 0.59 / 0.63 | **0.32 / 0.40** | 0.63 / 0.70 | 1.62 / 1.70 |
| Idle memory, PSS (MiB) | lower | 15.1 | **4.4** | 57.8 | 83.5 |
| Memory after flood (MiB) | lower | 22.8 | **6.6** | 96.2 | 124.6 |

**Plain ASCII:**

| Metric | Better | venomx | tmux | zellij | tuios |
|---|---|---|---|---|---|
| Flood throughput (MiB/s) | higher | 216.5 | 77.9 | **509.7** | 197.7 |
| Flood CPU (s) | lower | 0.11 | 0.19 | **0.06** | 0.21 |
| Startup (ms) | lower | **15.7** | 19.4 | 104.7 | 69.0 |
| Echo latency p50 / p90 (ms) | lower | 0.60 / 0.65 | **0.35 / 0.40** | 0.64 / 0.72 | 1.62 / 1.68 |
| Idle memory, PSS (MiB) | lower | 15.1 | **4.5** | 58.3 | 85.0 |
| Memory after flood (MiB) | lower | 22.4 | **5.9** | 78.6 | 109.8 |

tmux and venomx keep 2000 lines of history by default, zellij 10000.

venomx starts fastest. zellij floods fastest and with the least CPU, and tmux
has the lowest echo latency and memory. venomx comes second on each of those.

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
