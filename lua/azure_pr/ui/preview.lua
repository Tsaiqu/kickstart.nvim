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

local ns = vim.api.nvim_create_namespace 'azure_pr_preview'
local wins = {}
local seq = 0

local function valid_win(w)
  return w and vim.api.nvim_win_is_valid(w) and w or nil
end

local function find_buf(name)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == name then
      return b
    end
  end
end

local function clear_hl(st)
  if st and st.hl_buf and vim.api.nvim_buf_is_valid(st.hl_buf) then
    vim.api.nvim_buf_clear_namespace(st.hl_buf, ns, 0, -1)
  end
  if st then
    st.hl_buf = nil
  end
end

function M.win(detail_win)
  local st = wins[detail_win]
  return st and valid_win(st.win) or nil
end

local function ensure_win(detail_win, buf)
  local w = M.win(detail_win)
  if w then
    vim.api.nvim_win_set_buf(w, buf)
    return w
  end
  local width = math.floor(vim.api.nvim_win_get_width(detail_win) / 2)
  w = vim.api.nvim_open_win(buf, false, { split = 'left', win = detail_win, width = width })
  wins[detail_win] = wins[detail_win] or {}
  wins[detail_win].win = w
  return w
end

local function scratch(name, lines, filetype)
  local buf = find_buf(name)
  if buf and vim.api.nvim_buf_is_loaded(buf) then
    return buf
  end
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, name)
  end
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  if filetype then
    vim.bo[buf].filetype = filetype
  end
  return buf
end

local function split_lines(out)
  local lines = vim.split(out or '', '\n', { plain = true })
  if lines[#lines] == '' then
    table.remove(lines)
  end
  return lines
end

local function focus(detail_win, win, buf, thread)
  local st = wins[detail_win]
  clear_hl(st)
  if st then
    st.hl_buf = buf
  end
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  local last = vim.api.nvim_buf_line_count(buf)
  local first = math.max(1, math.min(thread.line or 1, last))
  local stop = math.max(first, math.min(thread.end_line or first, last))
  for l = first, stop do
    vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { line_hl_group = 'AzurePRCodeFocus' })
  end
  vim.api.nvim_win_set_cursor(win, { first, 0 })
  vim.api.nvim_win_call(win, function()
    vim.cmd 'normal! zz'
  end)
end

local function display(detail_win, pr, thread, threads, src)
  if not vim.api.nvim_win_is_valid(detail_win) then
    return
  end
  if src.kind == 'unavailable' then
    local buf = scratch('azure-pr://file/unavailable', { src.msg })
    clear_hl(wins[detail_win])
    ensure_win(detail_win, buf)
    return
  end
  if src.kind == 'file' then
    local buf = vim.fn.bufadd(src.path)
    vim.fn.bufload(buf)
    vim.bo[buf].buflisted = true
    vim.b[buf].azure_pr_id = pr.id
    require('azure_pr.state').review_pr = pr
    focus(detail_win, ensure_win(detail_win, buf), buf, thread)
    return
  end
  local name = 'azure-pr://file/' .. src.rev .. '/' .. src.path
  local function finish(buf)
    local win = ensure_win(detail_win, buf)
    pcall(require('azure_pr.ui.inline').place, buf, pr, threads, { side = src.side, path = src.path })
    focus(detail_win, win, buf, thread)
  end
  local existing = find_buf(name)
  if existing and vim.api.nvim_buf_is_loaded(existing) then
    return finish(existing)
  end
  local my = wins[detail_win] and wins[detail_win].seq
  actions()._git({ 'show', src.rev .. ':' .. src.path }, { cwd = src.cwd }, function(code, out)
    if not (wins[detail_win] and wins[detail_win].seq == my) or not vim.api.nvim_win_is_valid(detail_win) then
      return
    end
    if code ~= 0 then
      clear_hl(wins[detail_win])
      ensure_win(detail_win, scratch('azure-pr://file/unavailable', { UNAVAILABLE }))
      return
    end
    finish(scratch(name, split_lines(out), vim.filetype.match { filename = src.path }))
  end)
end

local function watch()
  if M._augroup then
    return
  end
  M._augroup = vim.api.nvim_create_augroup('AzurePRPreview', { clear = true })
  vim.api.nvim_create_autocmd({ 'BufWinEnter', 'WinClosed' }, {
    group = M._augroup,
    callback = function()
      vim.schedule(M.prune)
    end,
  })
end

function M.prune()
  for dw in pairs(wins) do
    if not vim.api.nvim_win_is_valid(dw) or vim.bo[vim.api.nvim_win_get_buf(dw)].filetype ~= 'azure_pr_detail' then
      M.close(dw)
    end
  end
end

function M.show(detail_win, pr, thread, threads)
  watch()
  seq = seq + 1
  local my = seq
  wins[detail_win] = wins[detail_win] or {}
  wins[detail_win].seq = my
  local cwd = vim.fn.getcwd()
  local ok, root = pcall(vim.fs.root, cwd, '.git')
  cwd = ok and root or cwd
  M.source(pr, thread, cwd, function(src)
    if wins[detail_win] and wins[detail_win].seq == my then
      src.cwd = cwd
      display(detail_win, pr, thread, threads or {}, src)
    end
  end)
end

function M.close(detail_win)
  local w = M.win(detail_win)
  clear_hl(wins[detail_win])
  wins[detail_win] = nil
  if w then
    pcall(vim.api.nvim_win_close, w, false)
  end
end

return M
