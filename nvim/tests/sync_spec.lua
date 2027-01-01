-- nvim/tests/sync_spec.lua — run: nvim --headless -u NONE -l nvim/tests/sync_spec.lua
-- End to end: runs scripts/sync.lua in a child nvim whose XDG dirs are all
-- throwaway, against a local git repo standing in for a plugin.
local nvim_dir = vim.fn.fnamemodify(debug.getinfo(1).source:sub(2), ":p:h:h")
local tmp = vim.fn.tempname()
local cfg, origin = tmp .. "/config/nvim", tmp .. "/fake.nvim"
vim.fn.mkdir(cfg .. "/lua/plugins", "p")
vim.fn.mkdir(cfg .. "/scripts", "p")
vim.fn.mkdir(origin, "p")

local function sh(cmd, cwd)
  local r = vim.system(cmd, { cwd = cwd, text = true }):wait()
  assert(r.code == 0, table.concat(cmd, " ") .. " failed: " .. (r.stderr or ""))
  return vim.trim(r.stdout or "")
end
local function commit(msg)
  sh({ "git", "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", msg }, origin)
  return sh({ "git", "rev-parse", "HEAD" }, origin)
end
sh({ "git", "init", "-q", "-b", "main" }, origin)
local old = commit("old")

sh({ "cp", "-R", nvim_dir .. "/lua/pack", cfg .. "/lua/pack" })
sh({ "cp", nvim_dir .. "/scripts/sync.lua", cfg .. "/scripts/sync.lua" })
vim.fn.writefile({ ('return { src = "file://%s" }'):format(origin) }, cfg .. "/lua/plugins/fake.lua")

local pins_path = cfg .. "/pins.json"
local function pin(rev)
  vim.fn.writefile(
    { vim.json.encode({ plugins = { ["fake.nvim"] = { pin = { rev = rev }, observed = {} } } }) },
    pins_path
  )
end
local function sync()
  local r = vim
    .system({ vim.v.progpath, "--headless", "-u", "NONE", "-l", cfg .. "/scripts/sync.lua" }, {
      text = true,
      env = {
        XDG_CONFIG_HOME = tmp .. "/config",
        XDG_DATA_HOME = tmp .. "/data",
        XDG_STATE_HOME = tmp .. "/state",
        XDG_CACHE_HOME = tmp .. "/cache",
      },
    })
    :wait()
  return r.code, (r.stdout or "") .. (r.stderr or "")
end
local clone = tmp .. "/data/nvim/site/pack/core/opt/fake.nvim"
local function installed()
  return sh({ "git", "rev-parse", "HEAD" }, clone)
end

-- a plugin missing from disk is installed at its pin
pin(old)
local code, out = sync()
assert(code == 0, out)
assert(installed() == old, "missing plugin installed at the pin")

-- the pin advances elsewhere and arrives via git: the clone follows it, to the
-- pin and not the branch tip, and pins.json is left exactly as it was
local pinned = commit("pinned")
local tip = commit("tip")
pin(pinned)
local before = vim.fn.readblob(pins_path)
code, out = sync()
assert(code == 0, out)
assert(installed() == pinned, "stale clone moved to the pin")
assert(installed() ~= tip, "never advances past the pin")
assert(vim.fn.readblob(pins_path) == before, "pins.json untouched")

-- already in sync: no-op that works with the remote gone (no fetch)
sh({ "mv", origin, origin .. ".away" })
code, out = sync()
assert(code == 0 and out:match("match their pins"), "in-sync run is an offline no-op: " .. out)

-- a pin that cannot be reached fails loudly instead of reporting success
pin(tip:reverse())
code, out = sync()
assert(code ~= 0, "unreachable pin must exit non-zero: " .. out)
assert(installed() == pinned, "clone left where it was")

-- a spec with no pin is never installed from a branch tip
vim.fn.writefile({ vim.json.encode({ plugins = { other = {} } }) }, pins_path)
code, out = sync()
assert(code ~= 0 and out:match("Unpinned plugin"), "unpinned plugin is a hard error: " .. out)

vim.fn.delete(tmp, "rf")
print("sync_spec OK")
