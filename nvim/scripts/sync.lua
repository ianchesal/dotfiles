-- Move installed plugin clones to the revs committed in pins.json. Never
-- advances a pin and never writes pins.json -- that is update.lua's job, which
-- runs on one machine only. This is the other half: every other machine gets
-- new pins through git, but vim.pack.add({version=rev}) does not move a plugin
-- that is already installed, so without this its clones stay stale forever.
--
-- Run WITHOUT user config, for the same reason as update.lua (re-adds are
-- no-ops, so init.lua must not register the specs first):
--   nvim --headless -u NONE -l nvim/scripts/sync.lua
local config_dir = vim.fn.fnamemodify(debug.getinfo(1).source:sub(2), ":p:h:h")
-- Prepend: require() searches runtimepath, which holds ~/.config/nvim (the main
-- checkout), before package.path, so a worktree would load main's modules.
vim.opt.runtimepath:prepend(config_dir)
local gitops = require("pack.gitops")
local loader = require("pack.loader")

local pins = loader.read_pins(config_dir .. "/pins.json")
local pack_dir = vim.fn.stdpath("data") .. "/site/pack/core/opt/"

local function disk_rev(name)
  local dir = pack_dir .. name
  return vim.fn.isdirectory(dir) == 1 and gitops.checked_out_rev(dir) or nil
end

local add, stale = {}, {}
for _, spec in ipairs(loader.collect("plugins", config_dir)) do
  local want = loader.resolve_version(spec.name, pins)
  local have = disk_rev(spec.name)
  if have ~= want then
    print(("%-30s %s -> %s"):format(spec.name, have and have:sub(1, 8) or "(missing)", want:sub(1, 8)))
    table.insert(add, { src = spec.src, name = spec.name, version = want })
    if have then
      table.insert(stale, spec.name)
    end
  end
end

local failed = false
if #add == 0 then
  print("All plugins match their pins.")
else
  -- add() installs the missing ones; update() moves the stale ones. Errors are
  -- collected, not fatal: what counts is the rev on disk afterwards.
  local ok, err = pcall(function()
    vim.pack.add(add, { confirm = false, load = false })
    if #stale > 0 then
      vim.pack.update(stale, { force = true })
    end
  end)
  if not ok then
    io.stderr:write(("\nERROR: %s\n"):format(err))
  end
  for _, p in ipairs(add) do
    if disk_rev(p.name) ~= p.version then
      io.stderr:write(("\nERROR: %s is not at its pin %s\n"):format(p.name, p.version:sub(1, 8)))
      failed = true
    end
  end
end

-- Parsers must match the nvim-treesitter rev. Checked on every run, not only
-- when the plugin moved, so a compile that failed last time is retried; it is a
-- quick no-op when they are current.
if pins.plugins["nvim-treesitter"] and disk_rev("nvim-treesitter") then
  vim.cmd.packadd("nvim-treesitter")
  local ok, res = pcall(function()
    return require("nvim-treesitter").update():wait(300000)
  end)
  if not ok or res == false then
    io.stderr:write(("\nWARN: treesitter parser update incomplete: %s\n"):format(tostring(res)))
  end
end

if failed then
  os.exit(1)
end
