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
