-- Update the Neovim plugins headlessly, exiting 1 if anything failed. Run by `maintain`:
--
--   GIT_TERMINAL_PROMPT=0 nvim --headless -c 'luafile scripts/nvim-pack-update.lua' -c 'qall!'
--
-- vim.pack.update() alone hides failures in two ways: nvim still exits 0 after an error in a
-- -c command, and a plugin whose fetch fails is only written to nvim-pack.log.

local function fail(message)
  io.stderr:write('\nvim.pack update failed: ' .. message .. '\n')
  vim.cmd('cquit 1')
end

if not vim.pack then
  return fail('vim.pack requires Neovim 0.12+')
end

-- Only what the config declares. With no names, update() also fetches every plugin ever
-- installed, so one whose repo was deleted keeps failing after its line is removed.
local names = {}
for _, plugin in ipairs(vim.pack.get(nil, { info = false })) do
  if plugin.active then
    names[#names + 1] = plugin.spec.name
  end
end
if #names == 0 then
  return fail('no active plugins, so init.lua probably did not load')
end

local log_path = vim.fn.stdpath('log') .. '/nvim-pack.log'
local function read_log()
  return vim.fn.filereadable(log_path) == 1 and vim.fn.readfile(log_path) or {}
end
local logged = #read_log()

local ok, err = pcall(vim.pack.update, names, { force = true })
if not ok then
  return fail(tostring(err))
end

-- This run's "# Error" section: "## name", then git's message.
local errors, in_errors = {}, false
for _, line in ipairs(vim.list_slice(read_log(), logged + 1)) do
  if line:find('^# ') then
    in_errors = line:find('^# Error') ~= nil
  elseif in_errors and line:find('%S') then
    errors[#errors + 1] = line:find('^## ') and '  ' .. line:sub(4) or '    ' .. vim.trim(line)
  end
end
if #errors > 0 then
  fail('\n' .. table.concat(errors, '\n'))
end
