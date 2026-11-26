if vim.fn.executable 'inotifywait' ~= 1 then
  return {}
end

local uv = vim.uv or vim.loop

local exclude = [[/(\.git|node_modules|\.venv|__pycache__|\.mypy_cache|\.pytest_cache)(/|$)]]
local debounce_ms = 300
local sources = { 'filesystem', 'buffers', 'git_status' }

local job
local git_handle
local watched_root
local timer = assert(uv.new_timer())

local function refresh()
  if vim.bo.filetype == 'neo-tree-popup' then
    timer:start(debounce_ms, 0, vim.schedule_wrap(refresh))
    return
  end
  local manager = require 'neo-tree.sources.manager'
  for _, source in ipairs(sources) do
    manager.refresh(source)
  end
end

local function schedule_refresh()
  timer:stop()
  timer:start(debounce_ms, 0, vim.schedule_wrap(refresh))
end

local function on_tree_change(err, data)
  if err or not data then
    return
  end
  schedule_refresh()
end

local function on_git_change(err, filename)
  if err or (filename and filename:match '%.lock$') then
    return
  end
  schedule_refresh()
end

local function find_git_dir(repo)
  local dot_git = repo .. '/.git'
  local stat = uv.fs_stat(dot_git)
  if not stat then
    return nil
  end
  if stat.type == 'directory' then
    return dot_git
  end
  local line = vim.fn.readfile(dot_git, '', 1)[1] or ''
  local dir = line:match '^gitdir:%s*(.-)%s*$'
  if not dir then
    return nil
  end
  if not dir:match '^/' then
    dir = repo .. '/' .. dir
  end
  return uv.fs_realpath(dir)
end

local function stop()
  if job then
    job:kill(15)
    job = nil
  end
  if git_handle then
    git_handle:stop()
    git_handle:close()
    git_handle = nil
  end
  watched_root = nil
end

local function start(root, repo)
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
  }, { stdout = on_tree_change }, function()
    vim.schedule(function()
      if job == current then
        stop()
      end
    end)
  end)
  if not ok then
    return
  end
  current = obj
  job = obj
  watched_root = root

  local git_dir = find_git_dir(repo)
  if git_dir then
    git_handle = uv.new_fs_event()
    if git_handle then
      git_handle:start(git_dir, {}, on_git_change)
    end
  end
end

local function sync()
  local state = require('neo-tree.sources.manager').get_state 'filesystem'
  local root = state.path
  local repo = root and require('neo-tree.ui.renderer').window_exists(state) and vim.fs.root(root, '.git') or nil
  if not repo then
    root = nil
  end
  if root == watched_root then
    return
  end
  if root then
    start(root, repo)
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
