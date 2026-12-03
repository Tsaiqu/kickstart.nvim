local M = {}

local UNAVAILABLE = 'code unavailable - run git fetch'

local function actions()
  return require 'azure_pr.actions'
end

local function rel_path(thread)
  return ((thread and thread.file_path) or ''):gsub('^/+', '')
end

function M.source(pr, thread, cwd, cb)
  local rel = rel_path(thread)
  local left = thread.side == 'left'
  local function from_git()
    actions().resolve_pr_revs(pr, cwd, function(err, revs)
      local rev = revs and (left and revs.base or revs.right)
      if err or not rev then
        return cb { kind = 'unavailable', msg = UNAVAILABLE }
      end
      cb { kind = 'git', rev = rev, path = rel, side = left and 'left' or 'right' }
    end, { fetch = false, check_repo = true })
  end
  local abs = cwd .. '/' .. rel
  if left or not pr.source_branch or vim.fn.filereadable(abs) ~= 1 then
    return from_git()
  end
  actions()._git({ 'rev-parse', '--abbrev-ref', 'HEAD' }, { cwd = cwd }, function(code, out)
    if code == 0 and vim.trim(out or '') == pr.source_branch then
      return cb { kind = 'file', path = abs }
    end
    from_git()
  end)
end

return M
