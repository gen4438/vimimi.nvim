<p align="center">
  <img src="assets/logo-wordmark.svg" alt="vimimi.nvim logo" width="480">
</p>

# vimimi.nvim

*vimimi* = Vim + *mimi* (耳, Japanese for "ear"). Vim listens while you keep editing.

Dictate into Neovim (0.10+) and fix mistakes at the same time. Recognized text goes to its own
insertion point, shown as `●`, so your cursor is free to move and edit anywhere while you keep talking.

![Correcting a misheard word and typing another line while dictation continues](assets/demo.gif)

<sub>The speech in this recording is scripted (see [scripts/demo](scripts/demo/record.py)).</sub>

Recognition runs on your machine; the plugin sends no audio over the network.

| Backend | Platform | Text while you speak |
|---|---|---|
| [yap](https://github.com/finnvoor/yap) (Apple's on-device speech recognition) | macOS 26+ | Finalized text only |
| `whisper-stream` from [whisper.cpp](https://github.com/ggml-org/whisper.cpp) | Windows, Linux, macOS | Interim text is shown dimmed, then finalized about every 8 seconds |

> **Windows:** tried on one Windows 11 laptop. How well whisper works depends on your computer's speed, see
> [Tuning whisper for your machine](#tuning-whisper-for-your-machine).

## Installation (lazy.nvim)

```lua
{
  "gen4438/vimimi.nvim",
  cmd = "Vimimi",
  keys = {
    { "<leader>vv", "<Cmd>Vimimi toggle<CR>", desc = "Dictation: start at the end of the line / stop" },
    { "<leader>vi", "<Cmd>Vimimi insert<CR>", desc = "Dictation: before the cursor" },
    { "<leader>va", "<Cmd>Vimimi append<CR>", desc = "Dictation: after the cursor" },
    { "<leader>vI", "<Cmd>Vimimi line_start<CR>", desc = "Dictation: start of the line" },
    { "<leader>vA", "<Cmd>Vimimi line_end<CR>", desc = "Dictation: end of the line" },
    { "<leader>vo", "<Cmd>Vimimi line_below<CR>", desc = "Dictation: new line below" },
    { "<leader>vO", "<Cmd>Vimimi line_above<CR>", desc = "Dictation: new line above" },
    { "<leader>vgg", "<Cmd>Vimimi top<CR>", desc = "Dictation: start of the buffer" },
    { "<leader>vG", "<Cmd>Vimimi bottom<CR>", desc = "Dictation: end of the buffer" },
  },
  opts = {},
}
```

### Required programs

Run this once in Neovim. It shows `Ready` when it is done.

```vim
:Vimimi install
```

| | What it does | By hand |
|---|---|---|
| macOS 26+ | Runs `brew install yap` (needs [Homebrew](https://brew.sh)) | `brew install yap` |
| Windows | Downloads whisper.cpp (9 MB) and a speech model (190 MB) to `stdpath("data")/vimimi` and checks their SHA-256 | `scoop install whisper-cpp`, and the model below |
| Linux | Downloads the speech model; install whisper.cpp with `whisper-stream` yourself first | The model below |

Model: [ggml-small-q5_1.bin](https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin),
saved in `stdpath("data")/vimimi` (Windows: `%LOCALAPPDATA%\nvim-data\vimimi`).

These programs are not in the Mason registry. The `yapf` there is an unrelated Python formatter.

### Microphone permission

- **macOS:** allow your terminal under System Settings > Privacy & Security > Microphone, then restart it.
- **Windows:** turn on Settings > Privacy & security > Microphone > "Let desktop apps access your microphone".

If something does not work, run `:checkhealth vimimi`.

## Usage

| Command | Action |
|---|---|
| `:Vimimi` or `:Vimimi toggle` | Start at the end of the cursor line, or stop |
| `:Vimimi start` / `:Vimimi stop` | Start / stop |
| `:Vimimi insert` / `append` | Dictate before / after the cursor, like `i` / `a` |
| `:Vimimi line_start` / `line_end` | Dictate at the start / end of the cursor line, like `I` / `A` |
| `:Vimimi line_below` / `line_above` | Dictate on a new line below / above, like `o` / `O` |
| `:Vimimi top` / `bottom` | Dictate at the start / end of the buffer, like `gg` / `G` |
| `:Vimimi install` | Install the required programs |

The positions start dictation, or move the insertion point if it is already running.

There is one dictation at a time in each Neovim. If you switch to another buffer, the text keeps going to the buffer where you started.
Separate Neovim instances do not know about each other: if you start dictation in two, both hear you.

### Stopping and quitting

Stopping waits for the words you have already said, for up to `stop_timeout_ms`. Stop again to skip the wait.

Dictation also stops by itself when no speech is recognized for a minute (`idle_timeout_ms`), so a forgotten
dictation does not keep the microphone open or type what it overhears.

Closing the buffer's last window or quitting Neovim also waits; press `Ctrl-C` to skip.

- `:wq`, `:x` and `:wqa` save the last words too.
- After `:q`, if the last words were added, Neovim refuses to quit (E37) because they are not saved.
- `:bdelete` cannot wait. The last words go to the unnamed register, so `p` pastes them.

The marker shows the state: `● starting…` (not hearing you yet), `● listening`, `● stopping…`.
To see it when the marker is off screen, add it to your statusline. For lualine, without loading the plugin early:

```lua
lualine_x = {
  function()
    local vimimi = package.loaded["vimimi"]
    return vimimi and vimimi.status() or ""
  end,
}
```

Recognized text is part of the normal undo history, so `u` can undo the latest dictated text instead of your last edit.

## Configuration

Defaults:

```lua
opts = {
  backend = "auto", -- "yap" on macOS if installed, otherwise "whisper"
  language = "en-US", -- see "Languages" below
  marker = "●",
  labels = { starting = "starting…", listening = "listening", stopping = "stopping…" },
  stop_timeout_ms = 10000, -- how long to wait for the last words when stopping or quitting
  idle_timeout_ms = 60000, -- stop when no speech is recognized for this long; 0 to never stop
  yap = { bin = "yap", extra_args = {} },
  whisper = {
    bin = "whisper-stream",
    model = vim.fn.stdpath("data") .. "/vimimi/ggml-small-q5_1.bin",
    step_ms = 4000, -- how often the interim text is updated; recognition must be faster than this
    length_ms = 12000, -- text is finalized about every (length_ms - step_ms)
    extra_args = {}, -- for example { "--capture", "1" } to choose a microphone
  },
}
```

The same information is in `:help vimimi`.

### Tuning whisper for your machine

This section is for Windows and Linux, and for a Mac that uses whisper instead of yap. With yap, the default on
macOS 26+, there is nothing to tune.

**With whisper, accuracy depends on how fast your computer is.** It recognizes the last few
seconds again every `step_ms`. If that takes longer than `step_ms`, the speech in between is lost and the text
gets much worse. The defaults are meant for a laptop without a GPU, but you may need to adjust them.

vimimi warns you when recognition is too slow. Then try these, one at a time:

| Change | Example | Downside |
|---|---|---|
| Longer steps | `step_ms = 6000, length_ms = 18000, stop_timeout_ms = 14000` | Text appears later, stopping takes longer |
| Smaller model | `ggml-base-q5_1.bin` | More misheard words |
| More CPU threads (default 4) | `extra_args = { "--threads", "8" }` | Can slow down other programs while you dictate |

`stop_timeout_ms` is a top-level option, the others go in `whisper`. Keep it above twice `step_ms`, and make
`length_ms` a multiple of `step_ms`.

On a fast machine, go the other way: a lower `step_ms` shows text sooner, and a larger model
(`ggml-large-v3-turbo-q5_0.bin`) mishears less. Models are
[here](https://huggingface.co/ggerganov/whisper.cpp/tree/main); set `model` to the downloaded file.

Even when it keeps up, whisper can repeat a phrase or invent words, mostly where a sentence is cut at the end of
a window or during silence. Stop dictation when you pause for long, and check the text.

Highlight groups: `VimimiMarker` (listening), `VimimiWaiting` (starting, stopping), `VimimiInterim`.

## Languages

The default is US English. For another language, for example Japanese:

```lua
opts = { language = "ja-JP" }
```

Use a language code with a region, such as `en-US`, `en-GB`, `ja-JP`, `zh-CN`, `ko-KR`, `fr-FR`, `de-DE` or `es-ES`.
These work with both backends. See [docs/languages.md](docs/languages.md) for all languages and for switching
between two languages with a key.

## Checking on Windows

1. Run the tests: `nvim --headless -u NONE -i NONE --cmd "set rtp+=." -l tests/run_tests.lua`
2. Run `:Vimimi install` and wait for `Ready`.
3. Check the recognizer alone, in PowerShell:

   ```powershell
   $dir = "$env:LOCALAPPDATA\nvim-data\vimimi"
   & "$dir\whisper\Release\whisper-stream.exe" --model "$dir\ggml-small-q5_1.bin" --language ja --step 4000 --length 12000 --audio-ctx 676 --max-tokens 128
   ```

4. Run `:Vimimi` in Neovim, speak, and edit another line meanwhile.
5. Stop, and then quit Neovim during dictation. In both cases `Get-Process whisper-stream` should find nothing.

## Versions

See [CHANGELOG.md](CHANGELOG.md). To stay on released versions, add `version = "*"` to the lazy.nvim spec.

## License

[MIT](LICENSE)
