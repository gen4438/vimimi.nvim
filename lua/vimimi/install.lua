-- :Vimimi install. Fetches what a backend needs, without leaving Neovim.
local M = {}

M.dir = vim.fn.stdpath("data") .. "/vimimi"

-- Pinned downloads, checked against their SHA-256
local MODEL = {
  name = "ggml-small-q5_1.bin",
  label = "speech model (190 MB)",
  url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-small-q5_1.bin",
  sha256 = "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",
}
local WHISPER_WINDOWS = {
  name = "whisper-bin-x64.zip",
  label = "whisper.cpp (9 MB)",
  url = "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip",
  sha256 = "ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b",
}

local is_windows = vim.fn.has("win32") == 1
local running = false

function M.model_path()
  return M.dir .. "/" .. MODEL.name
end

-- Path of a program unpacked by the installer on Windows
function M.windows_bin(name)
  return M.dir .. "/whisper/Release/" .. name .. ".exe"
end

-- Windows ships curl and a tar that reads zip files. Use those even if PATH has others
-- (the GNU tar of Git for Windows cannot read zip files).
local function system_tool(name)
  if is_windows then
    local path = (vim.env.SystemRoot or "C:\\Windows") .. "\\System32\\" .. name .. ".exe"
    if vim.fn.executable(path) == 1 then
      return path
    end
  end
  return name
end

local function hash_cmd(file)
  if is_windows then
    return { system_tool("certutil"), "-hashfile", (file:gsub("/", "\\")), "SHA256" }
  elseif vim.fn.executable("sha256sum") == 1 then
    return { "sha256sum", file }
  end
  return { "shasum", "-a", "256", file }
end

-- Run inside a coroutine: start a command and return its result when it exits.
local function run(cmd)
  local co = coroutine.running()
  local ok, err = pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(function(result)
    coroutine.resume(co, result)
  end))
  if not ok then
    error(cmd[1] .. ": " .. tostring(err), 0)
  end
  local result = coroutine.yield()
  if result.code ~= 0 then
    local out = vim.trim((result.stderr or "") .. "\n" .. (result.stdout or ""))
    error(("%s failed (code %d)\n%s"):format(cmd[1], result.code, out:sub(-800)), 0)
  end
  return result.stdout
end

local function download(item, log)
  local file = M.dir .. "/" .. item.name
  local part = file .. ".part"
  log("Downloading " .. item.label .. "…")
  run({ system_tool("curl"), "-fsSL", "--retry", "2", "-o", part, item.url })
  -- certutil can put spaces between the bytes
  local digest = run(hash_cmd(part)):lower():gsub("%s", "")
  if not digest:find(item.sha256, 1, true) then
    vim.fn.delete(part)
    error("Checksum mismatch for " .. item.url, 0)
  end
  assert(vim.uv.fs_rename(part, file))
  return file
end

local function install_yap(_, log)
  if vim.fn.has("mac") == 0 then
    error("yap only runs on macOS 26 or later", 0)
  end
  if vim.fn.executable("yap") == 1 then
    return
  end
  if vim.fn.executable("brew") == 0 then
    error("Homebrew is needed to install yap: https://brew.sh", 0)
  end
  log("Running brew install yap…")
  run({ "brew", "install", "yap" })
end

local function install_whisper(opts, log)
  vim.fn.mkdir(M.dir, "p")
  if vim.fn.executable(vim.fn.expand(opts.bin)) == 0 and vim.fn.filereadable(M.windows_bin(opts.bin)) == 0 then
    if not opts.windows then
      error(opts.bin .. " not found. Install whisper.cpp with your package manager (Homebrew: whisper-cpp)", 0)
    end
    local zip = download(WHISPER_WINDOWS, log)
    local target = M.dir .. "/whisper"
    vim.fn.mkdir(target, "p")
    run({ system_tool("tar"), "-xf", zip, "-C", target })
    vim.fn.delete(zip)
  end
  if vim.fn.filereadable(M.model_path()) == 0 and opts.model == M.model_path() then
    download(MODEL, log)
  end
end

-- opts: { backend, bin, model, windows? }. log(msg, level) reports progress.
function M.install(opts, log, done)
  if running then
    log("Installation is already running", vim.log.levels.WARN)
    return
  end
  running = true
  opts = vim.tbl_extend("keep", opts, { windows = is_windows })
  coroutine.wrap(function()
    local ok, err = pcall(opts.backend == "yap" and install_yap or install_whisper, opts, log)
    running = false
    if ok then
      log("Ready (" .. opts.backend .. ")")
    else
      log("Installation failed: " .. err, vim.log.levels.ERROR)
    end
    if done then
      done(ok)
    end
  end)()
end

return M
