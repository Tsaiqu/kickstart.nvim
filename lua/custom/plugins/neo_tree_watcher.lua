if vim.fn.executable 'inotifywait' ~= 1 then
  return {}
end

local uv = vim.uv or vim.loop

local exclude = [[/(\.git|node_modules|\.venv|__pycache__|\.mypy_cache|\.pytest_cache)(/|$)]]
local debounce_ms = 300

local job
local watched_root
local timer = assert(uv.new_timer())

local function refresh()
  if vim.bo.filetype == 'neo-tree-popup' then
    timer:start(debounce_ms, 0, vim.schedule_wrap(refresh))
    return
  end
  require('neo-tree.sources.manager').refresh 'filesystem'
end

local function on_change(err, data)
  if err or not data then
    return
  end
  timer:stop()
  timer:start(debounce_ms, 0, vim.schedule_wrap(refresh))
end

local function stop()
  if job then
    job:kill(15)
    job = nil
  end
  watched_root = nil
end

local function start(root)
  stop()
  local current
  local ok, obj = pcall(vim.system, {
    'inotifywait',
    '-q',
    '-m',
    '-r',
    '-e',
    'close_write,create,delete,move',
    '--exclude',
    exclude,
    root,
  }, { stdout = on_change }, function()
    vim.schedule(function()
      if job == current then
        job = nil
        watched_root = nil
      end
    end)
  end)
  if not ok then
    return
  end
  current = obj
  job = obj
  watched_root = root
end

local function tree_root()
  local state = require('neo-tree.sources.manager').get_state 'filesystem'
  if not state.path or not require('neo-tree.ui.renderer').window_exists(state) then
    return nil
  end
  if not vim.fs.root(state.path, '.git') then
    return nil
  end
  return state.path
end

local function sync()
  local root = tree_root()
  if root == watched_root then
    return
  end
  if root then
    start(root)
  else
    stop()
  end
end

local group = vim.api.nvim_create_augroup('custom-neo-tree-watcher', { clear = true })

vim.api.nvim_create_autocmd('User', {
  group = group,
  pattern = 'VeryLazy',
  once = true,
  callback = function()
    local events = require 'neo-tree.events'
    events.subscribe { event = events.AFTER_RENDER, handler = sync }
    events.subscribe { event = events.NEO_TREE_WINDOW_AFTER_CLOSE, handler = sync }
    sync()
  end,
})

vim.api.nvim_create_autocmd('VimLeavePre', {
  group = group,
  callback = function()
    stop()
    timer:stop()
    timer:close()
  end,
})

return {}
