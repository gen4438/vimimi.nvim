-- Headless test suite for vimimi.nvim. Uses a fake recognizer, never the microphone.
-- Run with: nvim --headless -u NONE -i NONE --cmd "set rtp+=." -l tests/run_tests.lua
local backends = require("vimimi.backends")
local vimimi = require("vimimi")
vim.cmd("runtime plugin/vimimi.lua")

local passed, failed = 0, 0
local notes = {}
vim.notify = function(msg)
  notes[#notes + 1] = msg
end

local function eq(actual, expected)
  if not vim.deep_equal(actual, expected) then
    error("expected " .. vim.inspect(expected) .. "\n  actual " .. vim.inspect(actual), 2)
  end
end

local function test(name, fn)
  local ok, err = pcall(fn)
  -- A failed test must not leave its session to the next one
  vimimi.stop()
  vim.wait(8000, function() return not vimimi.is_running() end, 10)
  passed, failed = passed + (ok and 1 or 0), failed + (ok and 0 or 1)
  io.write((ok and "  PASS: " or "  FAIL: ") .. name .. (ok and "" or "\n  " .. err) .. "\n")
end

local function feed_all(parser, data, size)
  local out, interim = "", ""
  for i = 1, #data, size do
    local final
    final, interim = parser.feed(data:sub(i, i + size - 1))
    out = out .. final
  end
  return out, interim
end

local CLEAR = "\27[2K\r"
local DRAW = CLEAR .. (" "):rep(100) .. CLEAR

test("yap: text split inside multibyte characters", function()
  for size = 1, 7 do
    eq({ feed_all(backends.yap.parser(), "音声です。𠮷野家。\n", size) }, { "音声です。𠮷野家。", "" })
  end
end)

test("whisper: redraws are interim, newline finalizes", function()
  for _, newline in ipairs({ "\n", "\r\n" }) do
    local data = "[Start speaking]" .. newline .. DRAW .. "音声" .. DRAW .. "音声入力です。" .. newline .. DRAW .. "次の"
    for _, size in ipairs({ 1, 2, 3, 5, 64, 4096 }) do
      eq({ feed_all(backends.whisper.parser(), data, size) }, { "音声入力です。", "次の" })
    end
  end
end)

test("whisper: silence labels are dropped", function()
  local p = backends.whisper.parser()
  eq({ p.feed(DRAW .. " [BLANK_AUDIO]\n" .. DRAW .. "(音楽)\n" .. DRAW .. "はい(笑)\n") }, { "はい(笑)", "" })
end)

local fake_file
local function go(n)
  vim.fn.writefile({}, fake_file .. "." .. n)
end

-- A fake recognizer driven by a Neovim child, so that it runs on Windows too
local function use_fake(script)
  local file = vim.fn.tempname() .. ".lua"
  fake_file = file
  vim.fn.writefile(vim.split(script, "\n"), file)
  backends.fake = {
    build = function()
      return { vim.v.progpath, "--headless", "-u", "NONE", "-l", file }
    end,
    parser = backends.whisper.parser,
  }
  vimimi.config.fake = nil -- setup() merges with the options of the last test
  vimimi.setup({ backend = "fake", fake = {} })
end

local PRELUDE = [[
local function out(s) io.stdout:write(s) io.stdout:flush() end
local D = "\27[2K\r"
local function sleep(ms) vim.wait(ms) end
-- Wait until the test calls go(n)
local function step(n)
  local file = arg[0] .. "." .. n
  vim.wait(20000, function() return vim.uv.fs_stat(file) ~= nil end, 10)
end
if vim.fn.has("win32") == 0 then
  vim.uv.new_signal():start("sigint", function() os.exit(0) end)
end
]]

local function wait(fn)
  if not vim.wait(8000, fn, 10) then
    error("timed out; buffer: " .. vim.inspect(vim.api.nvim_buf_get_lines(0, 0, -1, false)), 2)
  end
end

local function line(n)
  return vim.api.nvim_buf_get_lines(0, n - 1, n, false)[1]
end

local function reset(lines, cursor)
  vim.cmd("enew!")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  vim.api.nvim_win_set_cursor(0, cursor)
end

test("edits elsewhere do not disturb the insertion point or the cursor", function()
  use_fake(PRELUDE .. [[
step(1) out(D .. "一つ目。\n") step(2) out(D .. "二つ目。\n") step(3) out(D .. "途中") sleep(20000)
]])
  reset({ "見出し", "本文:" }, { 2, 6 })
  vimimi.start()
  vim.api.nvim_win_set_cursor(0, { 1, 3 })
  go(1)
  wait(function() return line(2) == "本文:一つ目。" end)
  eq(vim.api.nvim_win_get_cursor(0), { 1, 3 })
  -- Fix recognized text and add a line above while dictation continues
  vim.api.nvim_buf_set_text(0, 1, 7, 1, 13, { "1つ" })
  vim.api.nvim_buf_set_lines(0, 0, 0, false, { "追加" })
  go(2)
  wait(function() return line(3) == "本文:1つ目。二つ目。" end)
  eq(vim.api.nvim_win_get_cursor(0), { 2, 3 })
  -- Interim text is shown but is not in the buffer until it stops
  local ns = vim.api.nvim_get_namespaces().vimimi
  go(3)
  wait(function()
    local m = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })[1]
    return m[4].virt_text[1][1] == "途中"
  end)
  vimimi.stop()
  wait(function() return not vimimi.is_running() end)
  eq(line(3), "本文:1つ目。二つ目。途中")
  eq(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, {}), {})
end)

test("typing in insert mode right at the insertion point", function()
  -- A separate UI-less Neovim, because a script cannot stay in insert mode
  local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true })
  local function lua(code) return vim.rpcrequest(child, "nvim_exec_lua", code, {}) end
  lua([[
    local ns = vim.api.nvim_create_namespace("t")
    _G.id = vim.api.nvim_buf_set_extmark(0, ns, 0, 0, { right_gravity = true })
    function _G.say(text)
      local p = vim.api.nvim_buf_get_extmark_by_id(0, ns, id, {})
      vim.api.nvim_buf_set_text(0, p[1], p[2], p[1], p[2], { text })
    end
  ]])
  vim.rpcrequest(child, "nvim_input", "iab")
  lua([[say("声。")]])
  vim.rpcrequest(child, "nvim_input", "cd")
  lua([[say("次。")]])
  local text = lua("return vim.api.nvim_get_current_line()")
  vim.fn.jobstop(child)
  -- Either side of the recognized text is fine, as long as nothing is split or lost
  assert(text == "abcd声。次。" or text == "ab声。cd次。", text)
end)

test("append moves the insertion point", function()
  use_fake(PRELUDE .. [[step(1) out(D .. "声\n") sleep(20000)]])
  reset({ "あ", "い" }, { 1, 0 })
  vim.cmd("Vimimi start")
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd("Vimimi append")
  go(1)
  wait(function() return line(2) == "い声" end)
  eq(line(1), "あ")
  vimimi.stop()
  wait(function() return not vimimi.is_running() end)
end)

test("bottom and line_end start there, or move the insertion point", function()
  use_fake(PRELUDE .. [[step(1) out(D .. "声1\n") step(2) out(D .. "声2\n") sleep(20000)]])
  reset({ "一行目", "二行目", "最終行" }, { 1, 0 })
  vim.cmd("Vimimi bottom")
  go(1)
  wait(function() return line(3) == "最終行声1" end)
  vim.cmd("Vimimi line_end")
  go(2)
  wait(function() return line(1) == "一行目声2" end)
  eq(vim.api.nvim_win_get_cursor(0), { 1, 0 })
end)

test("each position matches its Vim command", function()
  local expected = {
    insert = { "最初", "  あ声いう", "最後" },
    append = { "最初", "  あい声う", "最後" },
    line_start = { "最初", "  声あいう", "最後" },
    line_end = { "最初", "  あいう声", "最後" },
    line_below = { "最初", "  あいう", "  声", "最後" },
    line_above = { "最初", "  声", "  あいう", "最後" },
    top = { "声最初", "  あいう", "最後" },
    bottom = { "最初", "  あいう", "最後声" },
  }
  for where, lines in pairs(expected) do
    use_fake(PRELUDE .. [[out(D .. "声\n") sleep(20000)]])
    reset({ "最初", "  あいう", "最後" }, { 2, 5 })
    vim.cmd("Vimimi " .. where)
    wait(function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false)):find("声") ~= nil end)
    eq(vim.api.nvim_buf_get_lines(0, 0, -1, false), lines)
    -- The cursor stays on the same character
    local row, col = unpack(vim.api.nvim_win_get_cursor(0))
    eq(line(row):sub(col + 1, col + 3), "い")
    vimimi.stop()
    wait(function() return not vimimi.is_running() end)
  end
end)

test("words are separated by a space only where the script needs it", function()
  for _, case in ipairs({
    -- text before, recognized text, result
    { "parser.", "Today I", "parser. Today I" },
    { "parser.", " Today I", "parser. Today I" },
    { "Today: ", " I will", "Today: I will" },
    { "", " Today", "Today" },
    { "très", "élevé", "très élevé" },
    { "오늘은", "회의", "오늘은 회의" },
    { "(", "note", "(note" },
    { "直しました。", "次は", "直しました。次は" },
    { "直しました。", "Vimで", "直しました。Vimで" },
    { "Vim", "で直す", "Vimで直す" },
  }) do
    use_fake(PRELUDE .. ("out(D .. %q .. '\\n') sleep(20000)"):format(case[2]))
    reset({ case[1] }, { 1, 0 })
    vimimi.start()
    wait(function() return line(1) ~= case[1] end)
    eq(line(1), case[3])
    vimimi.stop()
    wait(function() return not vimimi.is_running() end)
  end
end)

test("whisper gets a language code without a region", function()
  local config = { bin = vim.v.progpath, model = vim.v.progpath, step_ms = 1, length_ms = 1, extra_args = {} }
  for language, code in pairs({ ["ja-JP"] = "ja", ["en-US"] = "en", en = "en", ["nb-NO"] = "no", auto = "auto" }) do
    eq(backends.whisper.build(config, language)[5], code)
  end
end)

test("whisper processes only the window, and extra_args come last", function()
  local config = { bin = vim.v.progpath, model = vim.v.progpath, step_ms = 4000, length_ms = 12000, extra_args = { "--audio-ctx", "0" } }
  local cmd = table.concat(backends.whisper.build(config, "ja-JP"), " ")
  assert(cmd:find("--audio-ctx 676 --max-tokens 128 --audio-ctx 0", 1, true), cmd)
  config.length_ms = 60000
  cmd = table.concat(backends.whisper.build(config, "ja-JP"), " ")
  assert(cmd:find("--audio-ctx 1500 ", 1, true), cmd)
end)

-- The fake redraws every 300 ms
local function slow_warnings(step_ms)
  use_fake(PRELUDE .. [[
local B = D .. (" "):rep(100) .. D
for i = 1, 7 do out(B .. i) sleep(300) end
out(B .. "end") sleep(20000)
]])
  vimimi.setup({ fake = { step_ms = step_ms } })
  reset({ "" }, { 1, 0 })
  notes = {}
  vimimi.start()
  local ns = vim.api.nvim_get_namespaces().vimimi
  wait(function()
    local m = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })[1]
    return m and m[4].virt_text[1][1] == "end"
  end)
  vimimi.stop()
  vimimi.stop()
  return #vim.tbl_filter(function(n) return n:find("too slow", 1, true) end, notes)
end

test("slow recognition is reported once", function()
  eq(slow_warnings(100), 1)
end)

test("recognition that keeps up is not reported", function()
  eq(slow_warnings(1000), 0)
end)

-- Prints the last words only after it is asked to stop. A shell script, because Neovim
-- itself reacts to SIGINT.
local LAST_WORDS = [[
trap 'sleep 0.3; printf "\033[2K\r最後。\n"; exit 0' INT
printf "\033[2K\r初め。\n"
while :; do sleep 0.05; done
]]

if vim.fn.has("win32") == 0 then
  test("stop waits for the last words", function()
    use_fake(LAST_WORDS)
    backends.fake.build = function()
      return { "sh", fake_file }
    end
    reset({ "" }, { 1, 0 })
    vimimi.start()
    wait(function() return line(1) == "初め。" end)
    vimimi.stop()
    wait(function() return not vimimi.is_running() end)
    eq(line(1), "初め。最後。")
  end)
end

test("whisper is stopped only after two more redraws", function()
  use_fake(PRELUDE .. [[
local B = D .. (" "):rep(100) .. D
out(B .. "いち") step(1) out(B .. "いちに") step(2) out(B .. "いちにさん") sleep(20000)
]])
  backends.fake.stop_after_redraws = backends.whisper.stop_after_redraws
  reset({ "" }, { 1, 0 })
  vimimi.start()
  wait(function() return vimimi.state() == "listening" end)
  vimimi.stop()
  go(1)
  vim.wait(300)
  eq(vimimi.state(), "stopping")
  go(2)
  wait(function() return not vimimi.is_running() end)
  eq(line(1), "いちにさん")
end)

test("a second stop does not wait", function()
  use_fake([[io.stdout:write("\27[2K\r途中") io.stdout:flush() vim.uv.sleep(20000)]])
  reset({ "" }, { 1, 0 })
  vimimi.start()
  wait(function() return vimimi.state() == "listening" end)
  vimimi.stop()
  eq(vimimi.is_running(), true)
  vimimi.stop()
  eq({ vimimi.is_running(), line(1) }, { false, "途中" })
end)

test("it stops after a while without speech, and keeps the text", function()
  -- Speech for 1.5 s, then the same interim text redrawn, as whisper does in silence
  use_fake(PRELUDE .. [[
out(D .. "一つ目。\n")
for i = 1, 5 do sleep(300) out(D .. "途中" .. i) end
for _ = 1, 100 do sleep(300) out(D .. "途中5") end
]])
  vimimi.setup({ idle_timeout_ms = 1000 })
  local ok, err = pcall(function()
    reset({ "" }, { 1, 0 })
    notes = {}
    vimimi.start()
    wait(function() return line(1) == "一つ目。" end)
    vim.wait(1300)
    eq(vimimi.is_running(), true)
    wait(function() return not vimimi.is_running() end)
    eq(line(1), "一つ目。途中5")
    assert(vim.tbl_contains(notes, "No speech for 1 s"), vim.inspect(notes))
  end)
  vimimi.setup({ idle_timeout_ms = 60000 })
  assert(ok, err)
end)

test("idle_timeout_ms = 0 keeps listening", function()
  use_fake(PRELUDE .. [[out(D .. "声\n") sleep(20000)]])
  vimimi.setup({ idle_timeout_ms = 0 })
  reset({ "" }, { 1, 0 })
  vimimi.start()
  wait(function() return line(1) == "声" end)
  vim.wait(300)
  local running = vimimi.is_running()
  vimimi.setup({ idle_timeout_ms = 60000 })
  eq(running, true)
end)

-- Quitting, in a separate Neovim
if vim.fn.has("win32") == 0 then
  local script = vim.fn.tempname() .. ".sh"
  vim.fn.writefile(vim.split(LAST_WORDS, "\n"), script)
  for _, case in ipairs({
    -- command, text in the file, Neovim has exited
    { "wq", "初め。最後。", true },
    { "x", "初め。最後。", true },
    { "wqa", "初め。最後。", true },
    { "q", "", false, "初め。最後。" }, -- E37: the last words are unsaved
    { "q!", "", true },
    { "cquit", "", true },
    { "write | bdelete", "初め。", false, "", "最後。" },
  }) do
    test(":" .. case[1] .. " keeps the last words", function()
      local file = vim.fn.tempname()
      vim.fn.writefile({}, file)
      local child = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-i", "NONE", "-n" }, { rpc = true })
      local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
      lua([[
        local root, script, file = ...
        vim.opt.rtp:prepend(root)
        vim.cmd("runtime plugin/vimimi.lua")
        require("vimimi.backends").fake = {
          build = function() return { "sh", script } end,
          parser = require("vimimi.backends").whisper.parser,
        }
        require("vimimi").setup({ backend = "fake", fake = {} })
        vim.cmd.edit(file)
        vim.cmd("Vimimi start")
      ]], vim.uv.cwd(), script, file)
      wait(function() return lua("return vim.api.nvim_get_current_line()") == "初め。" end)
      vim.rpcnotify(child, "nvim_command", case[1])
      local code = vim.fn.jobwait({ child }, 2500)[1]
      eq(code ~= -1, case[3])
      eq(table.concat(vim.fn.readfile(file)), case[2])
      if not case[3] then
        eq(lua("return vim.api.nvim_get_current_line()"), case[4])
        if case[5] then
          eq(lua("return vim.fn.getreg('\"')"), case[5])
        end
        eq(lua("return require('vimimi').is_running()"), false)
        vim.fn.jobstop(child)
      end
      eq(vim.trim(vim.fn.system({ "pgrep", "-f", script })), "")
    end)
  end
end

local function marker()
  local ns = vim.api.nvim_get_namespaces().vimimi
  local m = vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })[1]
  return m[4].virt_text[#m[4].virt_text][1]
end

test("the state is shown at the marker and in status()", function()
  use_fake(PRELUDE .. [[step(1) out("[Start speaking]\n") sleep(20000)]])
  reset({ "" }, { 1, 0 })
  eq({ vimimi.state(), vimimi.status() }, { nil, "" })
  vimimi.start()
  eq({ vimimi.state(), vimimi.status(), marker() }, { "starting", "● starting…", "● starting…" })
  go(1)
  wait(function() return vimimi.state() == "listening" end)
  eq(marker(), "● listening")
  vimimi.stop()
  eq({ vimimi.state(), marker() }, { "stopping", "● stopping…" })
  wait(function() return vimimi.state() == nil end)
  eq(line(1), "")
end)

if vim.fn.has("win32") == 0 then
  local TTY = [[
assert(vim.uv.guess_handle(2) == "tty", "stderr is not a terminal")
assert(vim.uv.guess_handle(1) ~= "tty", "stdout is a terminal")
]]

  test("readiness printed to a terminal on stderr is noticed", function()
    use_fake(PRELUDE .. TTY .. [[step(1) io.stderr:write("Dictating… Press Ctrl+C\n") step(2) out(D .. "声\n") sleep(20000)]])
    backends.fake.ready_on_tty = "Dictating"
    reset({ "" }, { 1, 0 })
    vimimi.start()
    eq(vimimi.state(), "starting")
    go(1)
    wait(function() return vimimi.state() == "listening" end)
    eq(line(1), "")
    go(2)
    wait(function() return line(1) == "声" end)
  end)

  test("errors printed to that terminal are reported", function()
    use_fake(TTY .. [[io.stderr:write("no permission\n") os.exit(1)]])
    backends.fake.ready_on_tty = "Dictating"
    reset({ "" }, { 1, 0 })
    vimimi.start()
    wait(function() return not vimimi.is_running() end)
    assert(vim.iter(notes):any(function(n) return n:find("no permission", 1, true) ~= nil end), vim.inspect(notes))
  end)
end

test("deleting the buffer stops the recognizer", function()
  use_fake(PRELUDE .. [[for _ = 1, 100 do sleep(100) out(D .. "声\n") end]])
  reset({ "" }, { 1, 0 })
  vimimi.start()
  vim.cmd("bwipeout!")
  wait(function() return not vimimi.is_running() end)
end)

test("a recognizer that ignores the stop request is killed", function()
  use_fake([[vim.uv.sleep(20000)]])
  reset({ "" }, { 1, 0 })
  vimimi.start()
  vimimi.stop()
  wait(function() return not vimimi.is_running() end)
end)

test("a recognizer that fails reports its error", function()
  use_fake([[io.stderr:write("no microphone\n") os.exit(1)]])
  reset({ "" }, { 1, 0 })
  vimimi.start()
  wait(function() return not vimimi.is_running() end)
  assert(vim.iter(notes):any(function(n) return n:find("no microphone", 1, true) ~= nil end), vim.inspect(notes))
end)

test("a missing program or model is explained", function()
  reset({ "" }, { 1, 0 })
  vimimi.setup({ backend = "whisper", whisper = { bin = "no-such-program" } })
  vimimi.start()
  assert(notes[#notes]:find("no-such-program not found", 1, true), notes[#notes])
  vimimi.setup({ whisper = { bin = vim.v.progpath, model = "no-such-model" } })
  vimimi.start()
  assert(notes[#notes]:find("model not found", 1, true), notes[#notes])
  eq(vimimi.is_running(), false)
end)

test("checkhealth runs", function()
  vimimi.setup({ backend = "whisper" })
  vim.cmd("checkhealth vimimi")
  -- The report appears later in newer versions of Neovim
  wait(function()
    local report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
    return report:find("vimimi.nvim " .. vimimi.version, 1, true) and report:find("Backend: whisper", 1, true)
  end)
  reset({ "" }, { 1, 0 }) -- the report is not modifiable
  vimimi.setup({ backend = "typo" })
  notes = {}
  vimimi.start()
  eq(notes[#notes], "Unknown backend: typo")
  notes = {}
  vimimi.install()
  eq(notes[#notes], "Unknown backend: typo")
end)

if vim.fn.has("mac") == 0 then
  test("default backend is whisper, and yap reports macOS requirement", function()
    eq(backends.default(), "whisper")
    vimimi.setup({ backend = "yap" })
    vim.cmd("checkhealth vimimi")
    wait(function()
      local report = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
      return report:find("yap only runs on macOS 26 or later", 1, true) ~= nil
    end)
    reset({ "" }, { 1, 0 })
    local install = require("vimimi.install")
    local logs, ok = {}, nil
    install.install({ backend = "yap", bin = "yap" }, function(msg)
      logs[#logs + 1] = msg
    end, function(result) ok = result end)
    wait(function() return ok ~= nil end)
    eq(ok, false)
    assert(logs[1]:find("yap only runs on macOS 26 or later", 1, true), logs[1])
  end)
end

test("whisper expands bin paths in build and install", function()
  local prev = vim.env.VIMIMI_TEST_BIN
  vim.env.VIMIMI_TEST_BIN = vim.v.progpath
  local ok_run, err = pcall(function()
    local config = { bin = "$VIMIMI_TEST_BIN", model = "$VIMIMI_TEST_BIN", step_ms = 1, length_ms = 1, extra_args = {} }
    local cmd = backends.whisper.build(config, "en-US")
    eq(vim.fs.normalize(cmd[1]), vim.fs.normalize(vim.v.progpath))
    local install = require("vimimi.install")
    install.dir = vim.fn.tempname()
    local logs, ok = {}, nil
    install.install({ backend = "whisper", bin = "$VIMIMI_TEST_BIN", model = vim.v.progpath, windows = false }, function(msg)
      logs[#logs + 1] = msg
    end, function(result) ok = result end)
    wait(function() return ok ~= nil end)
    eq(ok, true)
    eq(logs[1], "Ready (whisper)")
  end)
  vim.env.VIMIMI_TEST_BIN = prev
  assert(ok_run, err)
end)

test("install reports what is missing, and can be retried", function()
  local install = require("vimimi.install")
  install.dir = vim.fn.tempname()
  for _ = 1, 2 do
    local logs, ok = {}, nil
    install.install({ backend = "whisper", bin = "no-such-program", model = "", windows = false }, function(msg)
      logs[#logs + 1] = msg
    end, function(result) ok = result end)
    wait(function() return ok ~= nil end)
    eq(ok, false)
    assert(logs[1]:find("no-such-program not found", 1, true), logs[1])
  end
end)

io.write(("%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
