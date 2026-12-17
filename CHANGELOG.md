# Changelog

## 0.1.2 - 2026-12-17

- Dictation stops by itself after a minute without speech. Change it with `idle_timeout_ms`, or set it to 0 to keep listening
- Linux/Windows: `:checkhealth vimimi` and `:Vimimi install` no longer crash when `backend = "yap"` or an unknown backend is configured
- Expand `~` and environment variables in `bin` paths (such as `whisper.bin`)

## 0.1.1 - 2026-12-17

- Whisper: much better accuracy on machines where recognition could not keep up and speech was lost.
  Each pass now takes about half the time, and the defaults are `step_ms = 4000` and `length_ms = 12000`
- Whisper: long Japanese sentences are no longer cut off
- A warning when recognition is too slow and speech is being lost
- `stop_timeout_ms` is now 10000, because stopping can take two steps

## 0.1.0 - 2026-12-16

First version.

- Dictation at an insertion point that is independent of the cursor, placed like `i` `a` `I` `A` `o` `O` `gg` `G`
- Backends: yap on macOS 26+, whisper.cpp on Windows and Linux (not yet tried with a microphone on Windows)
- `:Vimimi install` for the required programs, and `:checkhealth vimimi`
- The last words are kept when you stop dictation or quit Neovim
