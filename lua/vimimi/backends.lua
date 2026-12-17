-- Speech recognizers. A backend builds a command line and a parser for its stdout.
--
-- parser.feed(data) returns (final, interim): `final` is text to insert now,
-- `interim` is the current guess for the text that follows it.
--
-- The first output on stdout means that the recognizer is listening. A backend with
-- `ready_on_tty` says so earlier: it prints that pattern to stderr if it is a terminal.
--
-- A backend that loses the last words when interrupted sets `stop_after_redraws`: it is
-- stopped only after that many more redraws, as counted by parser.redraws().
local install = require("vimimi.install")

local M = {}

-- Split off a multibyte character cut in half at the end of a chunk.
local function split_complete(bytes)
  local len = #bytes
  if len == 0 then
    return "", ""
  end
  local head = len + vim.str_utf_start(bytes, len)
  local lead = bytes:byte(head)
  local need = lead >= 0xF0 and 4 or lead >= 0xE0 and 3 or lead >= 0xC0 and 2 or 1
  if len - head + 1 < need then
    return bytes:sub(1, head - 1), bytes:sub(head)
  end
  return bytes, ""
end

-- yap (macOS 26+) prints finalized text only, without separators.
M.yap = {
  ready_on_tty = "Dictating",

  build = function(config, language)
    local bin = vim.fn.expand(config.bin)
    if vim.fn.executable(bin) == 0 then
      return nil, config.bin .. " not found. Run :Vimimi install (macOS 26+)"
    end
    local cmd = { bin, "dictate", "--txt", "--locale", language }
    return vim.list_extend(cmd, config.extra_args)
  end,

  parser = function()
    local rest = ""
    return {
      feed = function(data)
        local text
        text, rest = split_complete(rest .. data)
        return (text:gsub("[\r\n]+", "")), ""
      end,
    }
  end,
}

-- whisper-stream (whisper.cpp) in sliding window mode redraws the current line as
-- it hears more, and ends the line with a newline once the window is full.
local REDRAW = "\27[2K\r"
-- Each redraw blanks the line with spaces once
local BLANKED = (" "):rep(10) .. REDRAW

-- Text after the last redraw, or nil for lines that are not transcription.
local function last_drawn(line)
  local start
  local from = 1
  while true do
    local _, e = line:find(REDRAW, from, true)
    if not e then
      break
    end
    start, from = e + 1, e + 1
  end
  if not start then
    return nil
  end
  local text = split_complete(line:sub(start))
  text = text:gsub("\27.*$", ""):gsub("%s+$", "")
  -- Whisper labels silence and noise as "[BLANK_AUDIO]", "(music)" and so on
  if text:match("^%s*%[[^%]]*%]$") or text:match("^%s*%([^%)]*%)$") then
    return ""
  end
  return text
end

-- "en-US" -> "en". Whisper has one code for each language, without a region.
local function whisper_language(language)
  local code = language:match("^%a+"):lower()
  return code == "nb" and "no" or code
end

-- Whisper always processes 30 seconds (1500 units of 20 ms), mostly silence here. Only the
-- window and some room are needed, which takes about half the time.
local function audio_ctx(length_ms)
  return math.min(1500, math.ceil(length_ms / 20) + 76)
end

M.whisper = {
  -- The next redraw may be for audio from before the stop, the one after it is not
  stop_after_redraws = 2,

  build = function(config, language)
    local bin = vim.fn.expand(config.bin)
    if vim.fn.executable(bin) == 0 then
      bin = install.windows_bin(config.bin)
      if vim.fn.executable(bin) == 0 then
        return nil, config.bin .. " not found. Run :Vimimi install"
      end
    end
    local model = vim.fn.expand(config.model)
    if vim.fn.filereadable(model) == 0 then
      return nil, "Whisper model not found: " .. model .. ". Run :Vimimi install"
    end
    local cmd = {
      bin,
      "--model", model,
      "--language", whisper_language(language),
      "--step", tostring(config.step_ms),
      "--length", tostring(config.length_ms),
      "--audio-ctx", tostring(audio_ctx(config.length_ms)),
      -- The default of 32 cuts off a full window of Japanese
      "--max-tokens", "128",
    }
    return vim.list_extend(cmd, config.extra_args)
  end,

  parser = function()
    local rest = ""
    local tail, redraws = "", 0
    return {
      redraws = function()
        return redraws
      end,
      feed = function(data)
        rest = rest .. data
        tail = tail .. data
        redraws = redraws + select(2, tail:gsub(vim.pesc(BLANKED), ""))
        tail = tail:sub(-(#BLANKED - 1))
        local final = {}
        while true do
          local nl = rest:find("\n", 1, true)
          if not nl then
            break
          end
          final[#final + 1] = last_drawn(rest:sub(1, nl - 1))
          rest = rest:sub(nl + 1)
        end
        return table.concat(final), last_drawn(rest) or ""
      end,
    }
  end,
}

function M.default()
  if vim.fn.has("mac") == 0 then
    return "whisper"
  end
  local only_whisper = vim.fn.executable("yap") == 0 and vim.fn.executable("whisper-stream") == 1
  return only_whisper and "whisper" or "yap"
end

return M
