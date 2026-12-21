# shellcheck shell=bash
# lib/playback/controls.sh — Playback control reference

playback_print_controls() {
    cat <<'EOF'
Playback Controls:
  Space        Pause / Resume
  Left Arrow   Rewind 5s
  Right Arrow  Fast-forward 5s
  Up Arrow     Increase speed
  Down Arrow   Decrease speed
  0            Reset speed to 1x
  Home         Restart from beginning
  End          Jump to end
  q            Exit playback
EOF
}
