# tmlog Troubleshooting Guide

## Common Issues

### 1. "No active tmux server found"
`tmlog` requires a running `tmux` server. Start one with `tmux new-session` or run `tmlog` from inside a tmux pane.

### 2. "Pane %X is already being recorded (rec-001)"
`tmlog` prevents duplicate recordings on the same pane.
- Check active recordings: `tmlog status`
- Stop the existing recording: `tmlog stop --pane %X`

### 3. "Pane %X already has an active tmux pipe-pane process outside tmlog"
Another tool or manual `tmux pipe-pane` command is already piping that pane. Close it with `tmux pipe-pane -t %X` before starting `tmlog`.

### 4. Recording stopped unexpectedly (`STATUS: INTERRUPTED`)
Run `tmlog show <rec-id>` to see the `Reason` field:
- `pane_deleted`: The pane or window was closed while recording.
- `server_terminated`: The tmux server exited or was killed.
- `pipe_closed`: The underlying `cat` pipe process exited or was closed externally.

All output written before the interruption remains safely saved in the `.log` file.

### 5. Permission denied when writing to output directory
Ensure your user owns and has write permission on the target directory (or specify another with `tmlog start --output /path/to/dir`).

### 6. Viewing ANSI-colored logs cleanly
- In terminal: `less -R window-1-20261221-051500.log`
- Plain text (strip ANSI): `sed 's/\x1b\[[0-9;]*[a-zA-Z]//g' window-1-20261221-051500.log`
