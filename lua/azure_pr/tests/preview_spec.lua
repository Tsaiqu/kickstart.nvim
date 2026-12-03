---@diagnostic disable: duplicate-set-field, need-check-nil
local PR = { id = 101, source_branch = 'feature/retry', target_branch = 'main' }
local REVS = { left = 'leftsha', right = 'rightsha', base = 'basesha' }

local function repo_dir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. '/src', 'p')
  vim.fn.writefile({ 'a', 'b', 'c' }, dir .. '/src/a.lua')
  return dir
end

local function stub_actions(o)
  o = o or {}
  local calls = { git = {}, revs = {} }
  package.loaded['azure_pr.actions'] = {
    _git = function(args, opts, cb)
      table.insert(calls.git, { args = args, cwd = opts and opts.cwd })
      if args[1] == 'rev-parse' then
        return cb(0, (o.head or 'main') .. '\n')
      end
      if args[1] == 'show' then
        local content = o.show and o.show[args[2]]
        if content then
          return cb(0, content)
        end
        return cb(128, nil)
      end
      cb(1, nil)
    end,
    resolve_pr_revs = function(pr, cwd, cb, opts)
      table.insert(calls.revs, { pr = pr, cwd = cwd, opts = opts })
      if o.revs_err then
        return cb(o.revs_err)
      end
      cb(nil, REVS)
    end,
  }
  return calls
end

local function source(thread, cwd)
  local got
  require('azure_pr.ui.preview').source(PR, thread, cwd, function(src)
    got = src
  end)
  truthy(wait_for(function()
    return got ~= nil
  end))
  return got
end

describe('preview.source', function()
  it('source: worktree on the PR branch', function()
    reset_modules()
    local dir = repo_dir()
    stub_actions { head = 'feature/retry' }
    eq({ kind = 'file', path = dir .. '/src/a.lua' }, source({ file_path = '/src/a.lua', line = 2, side = 'right' }, dir))
  end)

  it('source: git right side on another branch', function()
    reset_modules()
    local dir = repo_dir()
    local calls = stub_actions { head = 'main' }
    eq({ kind = 'git', rev = 'rightsha', path = 'src/a.lua', side = 'right' }, source({ file_path = '/src/a.lua', line = 2, side = 'right' }, dir))
    eq({ fetch = false, check_repo = true }, calls.revs[1].opts)
  end)

  it('source: git right side when the file is missing on disk', function()
    reset_modules()
    local dir = repo_dir()
    stub_actions { head = 'feature/retry' }
    eq({ kind = 'git', rev = 'rightsha', path = 'src/new.lua', side = 'right' }, source({ file_path = '/src/new.lua', line = 1, side = 'right' }, dir))
  end)

  it('source: base side always from git', function()
    reset_modules()
    local dir = repo_dir()
    stub_actions { head = 'feature/retry' }
    eq({ kind = 'git', rev = 'basesha', path = 'src/a.lua', side = 'left' }, source({ file_path = '/src/a.lua', line = 2, side = 'left' }, dir))
  end)

  it('source: unavailable when revs fail', function()
    reset_modules()
    local dir = repo_dir()
    stub_actions { head = 'main', revs_err = 'not a clone' }
    eq({ kind = 'unavailable', msg = 'code unavailable - run git fetch' }, source({ file_path = '/src/a.lua', line = 2, side = 'right' }, dir))
  end)
end)

local ORIG_CWD = vim.fn.getcwd()

local function fresh(o)
  reset_modules()
  vim.cmd 'silent! only'
  vim.cmd 'enew!'
  vim.bo.filetype = 'azure_pr_detail'
  local dir = repo_dir()
  vim.cmd.cd(dir)
  local calls = stub_actions(vim.tbl_extend('force', { head = 'main', show = { ['rightsha:src/a.lua'] = 'l1\nl2\nl3\nl4\nl5\n', ['rightsha:src/b.lua'] = 'b1\nb2\n', ['rightsha:src/x.tsx'] = 'tsx\n', ['rightsha:src/x.ts'] = 'ts\n' } }, o or {}))
  require('azure_pr.config').setup { icons = false }
  require('azure_pr.ui.highlights').setup()
  return require 'azure_pr.ui.preview', dir, calls
end

local function thread(path, line, end_line, side)
  return { id = path .. line, file_path = '/' .. path, line = line, end_line = end_line or line, side = side or 'right', comments = {} }
end

local function shown(p, win, name)
  local pwin
  truthy(wait_for(function()
    pwin = p.win(win)
    return pwin and vim.api.nvim_win_is_valid(pwin) and vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(pwin)):find(name, 1, true) ~= nil
  end), 'preview shows ' .. name)
  return pwin, vim.api.nvim_win_get_buf(pwin)
end

describe('preview.show / close', function()
  it('show uses the global window options, not the detail ones', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    vim.wo[win][0].signcolumn = 'no'
    vim.wo[win][0].wrap = true
    p.show(win, PR, thread('src/a.lua', 2), {})
    local pwin = shown(p, win, 'src/a.lua')
    eq(vim.go.signcolumn, vim.wo[pwin].signcolumn)
    eq(vim.go.wrap, vim.wo[pwin].wrap)
    eq(vim.go.number, vim.wo[pwin].number)
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show opens a left split and keeps focus', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    local width = vim.api.nvim_win_get_width(win)
    p.show(win, PR, thread('src/a.lua', 2), {})
    local pwin = shown(p, win, 'azure-pr://file/rightsha/src/a.lua')
    eq(win, vim.api.nvim_get_current_win())
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    truthy(vim.api.nvim_win_get_position(pwin)[2] < vim.api.nvim_win_get_position(win)[2], 'preview on the left')
    truthy(vim.api.nvim_win_get_width(win) >= math.floor(width / 2) - 1, 'detail keeps half the width')
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show git version is read-only with filetype and range highlight', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2, 4), {})
    local pwin, pbuf = shown(p, win, 'azure-pr://file/rightsha/src/a.lua')
    eq({ 'l1', 'l2', 'l3', 'l4', 'l5' }, vim.api.nvim_buf_get_lines(pbuf, 0, -1, false))
    falsy(vim.bo[pbuf].modifiable)
    eq('nofile', vim.bo[pbuf].buftype)
    eq('lua', vim.bo[pbuf].filetype)
    eq(2, vim.api.nvim_win_get_cursor(pwin)[1])
    local ns = vim.api.nvim_create_namespace 'azure_pr_preview'
    local marks = vim.api.nvim_buf_get_extmarks(pbuf, ns, 0, -1, { details = true })
    eq({ 1, 2, 3 }, vim.tbl_map(function(m)
      return m[2]
    end, marks))
    eq('AzurePRCodeFocus', marks[1][4].line_hl_group)
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show worktree file sets b:azure_pr_id', function()
    local p, dir = fresh { head = 'feature/retry' }
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2), {})
    local _, pbuf = shown(p, win, dir .. '/src/a.lua')
    eq(101, vim.b[pbuf].azure_pr_id)
    eq(PR, require('azure_pr.state').review_pr)
    eq(win, vim.api.nvim_get_current_win())
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show unavailable shows the message', function()
    local p = fresh { revs_err = 'no clone' }
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2), {})
    truthy(wait_for(function()
      local pwin = p.win(win)
      return pwin and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(pwin), 0, -1, false)[1] == 'code unavailable - run git fetch'
    end))
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show past EOF clamps the cursor', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 99), {})
    local pwin = shown(p, win, 'src/a.lua')
    eq(5, vim.api.nvim_win_get_cursor(pwin)[1])
    vim.cmd.cd(ORIG_CWD)
  end)

  it('close removes the preview window', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2), {})
    local pwin = shown(p, win, 'src/a.lua')
    p.close(win)
    falsy(vim.api.nvim_win_is_valid(pwin))
    eq(nil, p.win(win))
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
    vim.cmd.cd(ORIG_CWD)
  end)

  it('show recreates a closed preview window', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2), {})
    local pwin = shown(p, win, 'src/a.lua')
    vim.api.nvim_win_close(pwin, true)
    p.show(win, PR, thread('src/b.lua', 1), {})
    shown(p, win, 'src/b.lua')
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    eq(win, vim.api.nvim_get_current_win())
    vim.cmd.cd(ORIG_CWD)
  end)

  it('stale response is ignored', function()
    local p = fresh()
    local real = package.loaded['azure_pr.actions']._git
    package.loaded['azure_pr.actions']._git = function(args, opts, cb)
      if args[2] == 'rightsha:src/a.lua' then
        return vim.defer_fn(function()
          real(args, opts, cb)
        end, 100)
      end
      real(args, opts, cb)
    end
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/a.lua', 2), {})
    p.show(win, PR, thread('src/b.lua', 1), {})
    shown(p, win, 'src/b.lua')
    vim.wait(200)
    contains(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(p.win(win))), 'src/b.lua')
    vim.cmd.cd(ORIG_CWD)
  end)

  it('similar file names get their own buffers', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    p.show(win, PR, thread('src/x.tsx', 1), {})
    shown(p, win, 'src/x.tsx')
    p.show(win, PR, thread('src/x.ts', 1), {})
    local _, pbuf
    truthy(wait_for(function()
      pbuf = vim.api.nvim_win_get_buf(p.win(win))
      return vim.api.nvim_buf_get_name(pbuf):sub(-9) == '/src/x.ts'
    end), 'x.ts shown')
    eq({ 'ts' }, vim.api.nvim_buf_get_lines(pbuf, 0, -1, false))
    vim.cmd.cd(ORIG_CWD)
  end)

  it('range highlight is removed from a file when it is left or closed', function()
    local p, dir = fresh { head = 'feature/retry' }
    vim.fn.writefile({ 'b1', 'b2' }, dir .. '/src/b.lua')
    local win = vim.api.nvim_get_current_win()
    local ns = vim.api.nvim_create_namespace 'azure_pr_preview'
    p.show(win, PR, thread('src/a.lua', 2), {})
    local _, abuf = shown(p, win, dir .. '/src/a.lua')
    eq(1, #vim.api.nvim_buf_get_extmarks(abuf, ns, 0, -1, {}))
    p.show(win, PR, thread('src/b.lua', 1), {})
    local _, bbuf = shown(p, win, dir .. '/src/b.lua')
    eq(0, #vim.api.nvim_buf_get_extmarks(abuf, ns, 0, -1, {}))
    p.close(win)
    eq(0, #vim.api.nvim_buf_get_extmarks(bbuf, ns, 0, -1, {}))
    vim.cmd.cd(ORIG_CWD)
  end)

  it('preview closes when its detail window shows something else or is closed', function()
    local p = fresh()
    local win = vim.api.nvim_get_current_win()
    vim.bo.filetype = 'azure_pr_detail'
    p.show(win, PR, thread('src/a.lua', 2), {})
    local pwin = shown(p, win, 'src/a.lua')
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, false))
    truthy(wait_for(function()
      return not vim.api.nvim_win_is_valid(pwin)
    end), 'closed after the detail buffer left its window')
    eq(nil, p.win(win))
    vim.cmd 'vsplit'
    local dwin = vim.api.nvim_get_current_win()
    vim.bo.filetype = 'azure_pr_detail'
    p.show(dwin, PR, thread('src/a.lua', 2), {})
    local pwin2 = shown(p, dwin, 'src/a.lua')
    vim.api.nvim_win_close(dwin, true)
    truthy(wait_for(function()
      return not vim.api.nvim_win_is_valid(pwin2)
    end), 'closed with the detail window')
    vim.cmd.cd(ORIG_CWD)
  end)
end)
