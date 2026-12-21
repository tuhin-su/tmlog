# tmlog Security Model & Considerations

## Sensitive Data Warning

Terminal output captured by `tmlog` can contain:

- Passwords typed at prompts that echo or fail to mask input
- API keys, bearer tokens, cloud credentials, and environment variables (`env`, `export`)
- Private SSH keys, hostnames, IP addresses, and internal infrastructure details
- Command outputs from databases, secrets managers, or configuration files

**Never commit `.log` or `.json` recording files to version control, and never transmit them over untrusted channels.** `tmlog` operates 100% locally and never transmits recordings.

## File & Directory Permissions

`tmlog` enforces restrictive permissions by default:

- **Output directories created by `tmlog`**: `0700` (owner read/write/execute only). Note: if you record into an *existing* directory (such as `~/Desktop/investigation`), `tmlog` preserves that directory's existing permissions and does not alter them.
- **Log files (`*.log`)**: created atomically with `umask 077` + `set -C` (`noclobber`) and `chmod 0600` before `tmux pipe-pane` attaches.
- **JSON sidecars (`*.json`)**: written atomically via `mktemp` (`0600`) and `mv -f`.
- **State directory (`~/.local/state/tmlog/`)**: `0700`, with `0600` state and lock files.

## Safe Path & Command Handling

- `tmux pipe-pane` executes its command via `/bin/sh -c`. `tmlog` escapes the absolute log path using POSIX single-quote escaping (`'` -> `'\''`) and runs `exec cat >> '<escaped_path>'`, preventing shell injection from spaces, `$()`, backticks, or quotes in directory names.
- Internal state files and user config files (`~/.config/tmlog/config`) are **never** `source`d or `eval`ed; state values are base64-encoded and parsed line-by-line.
- Existing `.log` and `.json` files are **never overwritten**; unique numeric suffixes (`-1`, `-2`, ...) are allocated atomically.
