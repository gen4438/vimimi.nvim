-- Dictation with its own insertion point. Recognized text goes to an extmark,
-- so the cursor stays free to edit anything while you keep talking.
local backends = require("vimimi.backends")
local install = require("vimimi.install")

local M = {}

M.version = "0.1.1"

local ns = vim.api.nvim_create_namespace("vimimi")
local RETRY_MS = 200
-- Warn after this many redraws in a row that took this much longer than step_ms
local SLOW_REDRAWS = 3
local SLOW_FACTOR = 1.25
local is_windows = vim.fn.has("win32") == 1

M.config = {
  backend = "auto", -- "auto" | "yap" | "whisper"
  language = "en-US", -- see docs/languages.md
  marker = "●",
  labels = { -- shown next to the marker and returned by status()
    starting = "starting…",
    listening = "listening",
    stopping = "stopping…",
  },
  stop_timeout_ms = 10000, -- how long to wait for the last words when stopping or quitting
  idle_timeout_ms = 60000, -- stop when no speech is recognized for this long; 0 to never stop
  yap = {
    bin = "yap",
    extra_args = {},
  },
  whisper = {
    bin = "whisper-stream",
    model = install.model_path(),
    step_ms = 4000, -- how often the interim text is updated; recognition must be faster than this
    length_ms = 12000, -- text is finalized about every (length_ms - step_ms)
    extra_args = {},
  },
}

-- Running session: { buf, mark, proc, tty, backend, parser, pending, interim, errors,
--   step_ms, last_redraw, slow, idle, listening, stopping, stop_at, exited, retrying, saved, buffer_gone, finished }
local session = nil

local stop_gently

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "vimimi" })
end

local STATE_HL = {
  starting = "VimimiWaiting",
  listening = "VimimiMarker",
  stopping = "VimimiWaiting",
}

local function state_of(s)
  return s.stopping and "stopping" or s.listening and "listening" or "starting"
end

local function status_text(s)
  return vim.trim(M.config.marker .. " " .. M.config.labels[state_of(s)])
end

-- Words are separated by spaces in this character's script (not in Japanese or Chinese)
local function is_spaced_word(char)
  local class = vim.fn.charclass(char)
  return class == 2 or class == 0xac00 -- Hangul
end

-- Adjust the space between `text` and what is before it at (row, col).
local function fit(s, text, row, col)
  local before = vim.api.nvim_buf_get_text(s.buf, row, 0, row, col, {})[1]
  local last = vim.fn.matchstr(before, ".$")
  if last == "" or last:match("^%s$") then
    return (text:gsub("^%s+", ""))
  end
  if is_spaced_word(vim.fn.matchstr(text, "^.")) and (is_spaced_word(last) or last:match("^[.,!?;:)]$")) then
    return " " .. text
  end
  return text
end

local function set_mark(s, row, col)
  if s.buffer_gone then
    return
  end
  local chunks = { { status_text(s), STATE_HL[state_of(s)] } }
  if s.interim ~= "" then
    table.insert(chunks, 1, { fit(s, s.interim, row, col), "VimimiInterim" })
  end
  s.mark = vim.api.nvim_buf_set_extmark(s.buf, ns, row, col, {
    id = s.mark,
    right_gravity = true,
    virt_text = chunks,
    virt_text_pos = "inline",
  })
end

local function mark_pos(s)
  if s.buffer_gone then
    return
  end
  local pos = vim.api.nvim_buf_get_extmark_by_id(s.buf, ns, s.mark, {})
  return pos[1], pos[2]
end

-- Add an empty line before `row` (0-based), indented like the cursor line
local function open_line(row)
  local indent = vim.bo.autoindent and vim.api.nvim_get_current_line():match("^%s*") or ""
  vim.api.nvim_buf_set_lines(0, row, row, false, { indent })
  return row, #indent
end

-- Insertion points (0-based), named after the Vim commands they resemble
local positions = {
  insert = function() -- i
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    return row - 1, col
  end,
  append = function() -- a
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    if not vim.api.nvim_get_mode().mode:match("^i") then
      local line = vim.api.nvim_get_current_line()
      if col < #line then
        col = col + vim.str_utf_end(line, col + 1) + 1
      end
    end
    return row - 1, col
  end,
  line_start = function() -- I
    return vim.api.nvim_win_get_cursor(0)[1] - 1, #vim.api.nvim_get_current_line():match("^%s*")
  end,
  line_end = function() -- A
    return vim.api.nvim_win_get_cursor(0)[1] - 1, #vim.api.nvim_get_current_line()
  end,
  line_below = function() -- o
    return open_line(vim.api.nvim_win_get_cursor(0)[1])
  end,
  line_above = function() -- O
    return open_line(vim.api.nvim_win_get_cursor(0)[1] - 1)
  end,
  top = function() -- gg
    return 0, 0
  end,
  bottom = function() -- G
    local last = vim.api.nvim_buf_line_count(0)
    return last - 1, #vim.api.nvim_buf_get_lines(0, last - 1, last, false)[1]
  end,
}

-- (Re)start the countdown to stopping when nothing more is heard.
local function watch_idle(s)
  local ms = M.config.idle_timeout_ms
  if not ms or ms <= 0 or s.stopping then
    return
  end
  s.idle = s.idle or vim.uv.new_timer()
  s.idle:start(ms, 0, vim.schedule_wrap(function()
    if not s.stopping then
      notify(("No speech for %g s"):format(ms / 1000))
      stop_gently(s)
    end
  end))
end

local function set_listening(s)
  if not s.listening and not s.stopping then
    s.listening = true
    set_mark(s, mark_pos(s))
    notify("Listening")
    watch_idle(s)
  end
end

-- Open a terminal for the recognizer's stderr. Returns its device name, or nil.
local function open_tty(s, pattern)
  local ok, job = pcall(vim.fn.jobstart, { "cat" }, {
    pty = true,
    on_stdout = function(_, data)
      s.errors = s.errors .. table.concat(data, "\n"):gsub("\r", "")
      if s.errors:find(pattern, 1, true) then
        set_listening(s)
      end
    end,
  })
  if not ok or job <= 0 then
    return nil
  end
  s.tty = job
  return vim.api.nvim_get_chan_info(job).pty
end

-- End the process. "sigint" lets it print the rest of the speech first.
local function kill(s, signal)
  if s.exited then
    return
  end
  if is_windows then
    -- Windows has no SIGINT for child processes. /T also ends the real program
    -- behind a Scoop shim, which would otherwise keep the microphone open.
    return vim.system({ "taskkill", "/PID", tostring(s.proc.pid), "/T", "/F" })
  end
  s.proc:kill(signal)
end

local function finish(s)
  if s.finished then
    return
  end
  s.finished = true
  if s.idle then
    s.idle:close()
  end
  if s.tty then
    vim.fn.jobstop(s.tty)
  end
  if s.buffer_gone then
    if s.pending ~= "" then
      vim.fn.setreg('"', s.pending)
      notify("The buffer was closed. Press p to paste the last words: " .. s.pending, vim.log.levels.WARN)
    end
  else
    vim.api.nvim_buf_del_extmark(s.buf, ns, s.mark)
  end
  if session == s then
    session = nil
  end
  notify("Stopped")
end

-- Write pending text at the mark. Retries later if the buffer cannot be changed now.
local function flush(s)
  if not s.buffer_gone then
    local row, col = mark_pos(s)
    local text = fit(s, s.pending, row, col)
    if text ~= "" then
      if not pcall(vim.api.nvim_buf_set_text, s.buf, row, col, row, col, { text }) then
        if not s.retrying then
          s.retrying = true
          vim.defer_fn(function()
            s.retrying = false
            if not s.finished then
              flush(s)
            end
          end, RETRY_MS)
        end
        return
      end
    end
    s.pending = ""
    set_mark(s, mark_pos(s))
  end
  if s.exited then
    finish(s)
  end
end

-- The recognizer is done: keep what was on screen and end the session.
local function conclude(s)
  s.exited = true
  s.pending = s.pending .. s.interim
  s.interim = ""
  flush(s)
end

local function on_exit(s, result)
  if s.exited then
    return
  end
  if not s.stopping then
    local err = vim.trim(s.errors .. (result.stderr or ""))
    notify("Recognizer exited: " .. (err ~= "" and err:sub(-500) or "code " .. result.code), vim.log.levels.ERROR)
  end
  conclude(s)
end

-- Stop without waiting for the last words.
local function stop_now(s)
  s.stopping = true
  local killer = kill(s, "sigkill")
  conclude(s)
  return killer
end

-- Speech is lost without a word from whisper-stream when it needs longer than step_ms.
local function check_speed(s, new_redraws)
  if not s.step_ms or new_redraws == 0 or s.slow == SLOW_REDRAWS then
    return
  end
  local now = vim.uv.now()
  local took = s.last_redraw and now - s.last_redraw
  s.last_redraw = now
  if not took then
    return
  end
  s.slow = took > s.step_ms * SLOW_FACTOR * new_redraws and s.slow + 1 or 0
  if s.slow == SLOW_REDRAWS then
    notify(("Recognition is too slow, so some speech is lost: %.1f s for each %.1f s of speech. "
      .. "Raise step_ms or use a smaller model (:help vimimi-slow)"):format(took / 1000, s.step_ms / 1000),
      vim.log.levels.WARN)
  end
end

local function on_stdout(s, data)
  if s.exited then
    return
  end
  set_listening(s)
  local redraws = s.step_ms and s.parser.redraws()
  local final, interim = s.parser.feed(data)
  -- Whisper redraws the same interim text while you are silent
  if final ~= "" or (interim ~= "" and interim ~= s.interim) then
    watch_idle(s)
  end
  s.interim = interim
  if redraws then
    check_speed(s, s.parser.redraws() - redraws)
  end
  s.pending = s.pending .. final
  flush(s)
  if s.stop_at and s.parser.redraws() >= s.stop_at then
    s.stop_at = nil
    kill(s, "sigint")
  end
end

-- Stop after the words spoken so far have been recognized.
function stop_gently(s)
  if s.stopping then
    return
  end
  s.stopping = true
  if s.idle then
    s.idle:stop()
  end
  set_mark(s, mark_pos(s))
  if s.backend.stop_after_redraws and s.listening then
    s.stop_at = s.parser.redraws() + s.backend.stop_after_redraws
  else
    kill(s, "sigint")
  end
  vim.defer_fn(function()
    if not s.exited then
      stop_now(s)
    end
  end, M.config.stop_timeout_ms)
end

-- Stop and block until the last words are in the buffer. Ctrl-C skips the wait.
local function stop_and_wait(s)
  local saved = s.saved
  stop_gently(s)
  vim.api.nvim_echo({ { "vimimi: waiting for the last words (Ctrl-C to skip)" } }, false, {})
  vim.cmd.redraw()
  local tick = vim.api.nvim_buf_get_changedtick(s.buf)
  vim.wait(M.config.stop_timeout_ms, function()
    return s.finished
  end, 20)
  if not s.finished then
    stop_now(s)
  end
  -- `:wq` writes before it quits, so the file does not have the last words yet
  if saved and vim.api.nvim_buf_get_changedtick(s.buf) ~= tick then
    vim.api.nvim_buf_call(s.buf, function()
      vim.cmd("silent update")
    end)
  end
end

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
end

function M.is_running()
  return session ~= nil
end

-- The current state: "starting", "listening", "stopping", or nil when not running.
function M.state()
  return session and state_of(session)
end

-- Text for a statusline. Empty when not running.
function M.status()
  return session and status_text(session) or ""
end

local function backend_name()
  return M.config.backend == "auto" and backends.default() or M.config.backend
end

-- Returns the backend name and its command line, or the name, nil and an error.
function M.command()
  local name = backend_name()
  local backend = backends[name]
  if type(backend) ~= "table" then
    return name, nil, "Unknown backend: " .. name
  end
  return name, backend.build(M.config[name], M.config.language)
end

-- Install what the configured backend needs.
function M.install()
  local name = backend_name()
  if type(backends[name]) ~= "table" then
    notify("Unknown backend: " .. name, vim.log.levels.ERROR)
    return
  end
  install.install({
    backend = name,
    bin = M.config[name].bin,
    model = M.config[name].model,
  }, notify)
end

local function start(position)
  if not vim.bo.modifiable then
    notify("This buffer is not modifiable", vim.log.levels.WARN)
    return
  end
  local name, cmd, err = M.command()
  local backend = backends[name]
  if not cmd then
    notify(err, vim.log.levels.ERROR)
    return
  end

  local s = {
    buf = vim.api.nvim_get_current_buf(),
    backend = backend,
    parser = backend.parser(),
    pending = "",
    interim = "",
    errors = "",
    step_ms = M.config[name].step_ms,
    slow = 0,
  }
  local tty = backend.ready_on_tty and open_tty(s, backend.ready_on_tty)
  if tty then
    cmd = vim.list_extend({ "sh", "-c", 'exec "$@" 2>"$0"', tty }, cmd)
  end
  local ok, proc = pcall(vim.system, cmd, {
    stdout = function(_, data)
      if data then
        vim.schedule(function()
          on_stdout(s, data)
        end)
      end
    end,
  }, vim.schedule_wrap(function(result)
    -- Output on the terminal can arrive after the exit
    vim.defer_fn(function()
      on_exit(s, result)
    end, s.tty and 100 or 0)
  end))
  if not ok then
    if s.tty then
      vim.fn.jobstop(s.tty)
    end
    notify("Could not start " .. cmd[1] .. ": " .. tostring(proc), vim.log.levels.ERROR)
    return
  end
  s.proc = proc
  set_mark(s, position())
  session = s
end

-- Put the insertion point at `where`, one of the keys of `positions`. Starts dictation
-- if it is not running.
function M.dictate(where)
  local position = positions[where]
  if not session then
    start(position)
  elseif session.stopping then
    notify("Still stopping", vim.log.levels.WARN)
  elseif session.buf ~= vim.api.nvim_get_current_buf() then
    notify("Dictation is running in another buffer", vim.log.levels.WARN)
  else
    set_mark(session, position())
  end
end

function M.start()
  if not session then
    M.dictate("line_end")
  end
end

-- Stop after the last words. A second call stops at once.
function M.stop()
  if session then
    (session.stopping and stop_now or stop_gently)(session)
  end
end

function M.toggle()
  (session and M.stop or M.start)()
end

local group = vim.api.nvim_create_augroup("vimimi", { clear = true })

local function on(event, callback)
  vim.api.nvim_create_autocmd(event, {
    group = group,
    callback = function(ev)
      if session then
        callback(session, ev)
      end
    end,
  })
end

-- `saved` is only set until the current command ends
on("BufWritePost", function(s, ev)
  if ev.buf == s.buf then
    s.saved = true
    vim.schedule(function()
      s.saved = false
    end)
  end
end)

-- Closing the last window of the buffer
on("QuitPre", function(s)
  if vim.api.nvim_get_current_buf() == s.buf and #vim.fn.win_findbuf(s.buf) == 1 then
    stop_and_wait(s)
  end
end)

on("ExitPre", stop_and_wait)

-- `:bdelete` and the like. The text cannot go to the buffer any more.
on("BufUnload", function(s, ev)
  if ev.buf == s.buf then
    s.buffer_gone = true
    stop_gently(s)
  end
end)

-- Do not leave the recognizer holding the microphone after Neovim exits.
on("VimLeavePre", function(s)
  local killer = stop_now(s)
  if killer then
    killer:wait(2000)
  end
end)

vim.api.nvim_set_hl(0, "VimimiMarker", { link = "DiagnosticError", default = true })
vim.api.nvim_set_hl(0, "VimimiWaiting", { link = "DiagnosticWarn", default = true })
vim.api.nvim_set_hl(0, "VimimiInterim", { link = "Comment", default = true })

return M
