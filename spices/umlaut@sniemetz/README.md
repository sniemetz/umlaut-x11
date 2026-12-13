# Ümlaut

Panel applet for Ümlaut: system-wide keyboard compose sequences for Linux (X11).

Hold your trigger key (default: Alt), press a compose key (e.g. `;`), release, then press a target key (`a` → `ä`). Works in every application.

The applet shows the daemon state in the panel (running / stopped / failed), starts, stops and restarts it, and opens the sequence editor.

## Requirements

- X11 session (Wayland is not supported)
- `python3-evdev`, `xdotool`, `python3-gi`, GTK 4

## Status

Skeleton: setup flow not implemented yet.
