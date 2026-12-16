# Changelog

## 0.1.0 - 2026-12-16

First version.

- Dictation at an insertion point that is independent of the cursor, placed like `i` `a` `I` `A` `o` `O` `gg` `G`
- Backends: yap on macOS 26+, whisper.cpp on Windows and Linux (not yet tried with a microphone on Windows)
- `:Vimimi install` for the required programs, and `:checkhealth vimimi`
- The last words are kept when you stop dictation or quit Neovim
