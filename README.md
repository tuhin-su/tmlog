# tmlog — tmux Session Recorder, Event Logger & Playback Engine

`tmlog` is a standalone utility for recording `tmux` panes, windows, and full sessions into `.tmlog` bundles in your **current working directory (`PWD`)** and replaying them later with synchronized multi-pane layout reconstruction and adjustable playback speed.

## Features

- **PWD-First Recording**: `tmlog start` saves `.tmlog/` bundles into the invoking shell's `PWD` while keeping state in `~/.local/state/tmlog/`.
- **Three Recording Scopes**:
  - Full session by default (`tmlog start` or `tmlog start --session`) with dynamic tmux hook + event monitoring for new/closed windows, split panes, resizes, layout changes, and window/pane focus switches.
  - Window (`tmlog start --window 1`)
  - Single pane (`tmlog start --pane %0`)
- **`.tmlog` Bundle Format**:
  - `manifest.json` (session metadata, windows, panes, streams, monotonic clock origin)
  - `events.jsonl` & `layouts.jsonl` (timestamped layout snapshots & structural events)
  - `index.json` (seek keyframes & stream integrity summary)
  - `streams/pane-%N.bin` (binary-safe monotonic-timestamped output frames)
- **Synchronized Playback Engine**:
  - `tmlog -f recording.tmlog --playback [SPEED]` (`0.25x`, `0.5x`, `1x`, `2x`, `3x`, `5x`, `10x`)
  - Reconstructs full multi-window, split-pane tmux layouts in an isolated, read-only playback session using inert FIFO renderers (never executes recorded commands or SSH).
  - Interactive controls: `Space` (pause/resume), `Left`/`Right` (rewind/forward 5s), `Up`/`Down` (speed), `0` (1x), `Home`/`End` (restart/end), `q` (quit).
- **Join & Resume Existing Sessions**:
  - `tmlog join <recording.tmlog | rec-ID>` (or `tmlog -f recording.tmlog --join`)
  - Restores the last recorded window/split-pane layout with previous terminal output, drops into live interactive shells, and appends all new work and layout changes to the same `.tmlog` bundle.
- **Chronological Markdown Report**:
  - `tmlog -f recording.tmlog --report [report.md]` (or `tmlog report <recording.tmlog | rec-ID> [--output report.md]`)
  - Exports a single editable Markdown document ordered chronologically by timestamp from start to end, containing session metadata, all commands/outputs (ANSI-cleaned), and layout/pane events.

## Recording Limitations

`tmlog` uses `tmux pipe-pane -O`, which captures **pane output** (ANSI colors, cursor movement, SSH output, interactive TUIs). It does **not** capture hidden password prompts or un-echoed keystrokes.

## Installation & Uninstallation

```bash
cd tmlog
./install.sh          # Installs to ~/.local/bin/tmlog and ~/.local/lib/tmlog/
./uninstall.sh        # Removes installed binary and libraries
```

## Testing

```bash
make check            # Syntax check + Python compile + 22-scenario isolated tmux test suite
```
