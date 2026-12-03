---@diagnostic disable: duplicate-set-field, need-check-nil, param-type-mismatch, assign-type-mismatch, redundant-parameter, cast-local-type, missing-parameter
-- Headless tests for ui/detail.lua with mocked api and actions.
local F = require 'azure_pr.tests.fixtures'

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
end

local function silence_notify()
  local orig = vim.notify
  local msgs = {}
  vim.notify = function(msg, level)
    table.insert(msgs, { msg = msg, level = level })
  end
  return msgs, function()
    vim.notify = orig
  end
end

--- Fake api: every call is recorded; responses come from `resp[name]` (value or function returning err, data).
local function fake_api(resp)
  local A = { calls = {}, resp = resp or {} }
  local function reply(name, cb, ...)
    table.insert(A.calls, { name = name, args = { ... } })
    local r = A.resp[name]
    local err, data
    if type(r) == 'function' then
      err, data = r(...)
    elseif type(r) == 'table' and r.err then
      err = r.err
    else
      data = vim.deepcopy(r)
    end
    vim.schedule(function()
      cb(err, data)
    end)
  end
  function A.get_pull_request(repo_id, pr_id, cb)
    reply('get_pull_request', cb, repo_id, pr_id)
  end
  function A.get_pull_request_by_id(pr_id, cb)
    reply('get_pull_request_by_id', cb, pr_id)
  end
  function A.list_threads(repo_id, pr_id, cb)
    reply('list_threads', cb, repo_id, pr_id)
  end
  function A.list_statuses(repo_id, pr_id, cb)
    reply('list_statuses', cb, repo_id, pr_id)
  end
  function A.list_policy_evaluations(project_id, pr_id, cb)
    reply('list_policy_evaluations', cb, project_id, pr_id)
  end
  function A.get_current_user(cb)
    reply('get_current_user', cb)
  end
  function A.list_build_definitions(repo_id, cb)
    reply('list_build_definitions', cb, repo_id)
  end
  function A.web_url(pr)
    return 'https://dev.azure.com/myorg/MyProject/_git/' .. (pr.repository and pr.repository.name or 'x') .. '/pullrequest/' .. tostring(pr.id)
  end
  function A.count(name)
    local n = 0
    for _, c in ipairs(A.calls) do
      if c.name == name then
        n = n + 1
      end
    end
    return n
  end
  function A.find(name)
    for _, c in ipairs(A.calls) do
      if c.name == name then
        return c
      end
    end
  end
  return A
end

local function fake_actions()
  local calls = {}
  local act = { calls = calls }
  for _, name in ipairs { 'comment', 'reply', 'edit_comment', 'delete_comment', 'set_thread_status', 'vote', 'open_in_browser', 'yank_url', 'requeue_check', 'run_pipeline', 'open_check' } do
    act[name] = function(...)
      table.insert(calls, { name = name, args = { ... } })
    end
  end
  function act.last(name)
    for i = #calls, 1, -1 do
      if calls[i].name == name then
        return calls[i]
      end
    end
  end
  return act
end

local function default_resp()
  return {
    get_pull_request = F.pr { reviewers = { F.reviewer(F.ME, 0, { isRequired = true }), F.reviewer(F.ANNA, 10) } },
    get_pull_request_by_id = F.pr(),
    list_threads = F.threads(),
    list_statuses = { { state = 'succeeded', context = { genre = 'ci', name = 'build' }, description = 'Build ok' } },
    list_policy_evaluations = { { status = 'approved', configuration = { isBlocking = true, type = { displayName = 'Minimum reviewers' } } } },
    get_current_user = { id = F.ME.id, name = F.ME.displayName, unique_name = F.ME.uniqueName },
  }
end

local function cleanup()
  vim.cmd 'silent! only'
  pcall(vim.cmd, 'silent! tabonly')
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  vim.cmd 'enew!'
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):match '^azure%-pr://' then
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
end

--- Fresh modules with mocked api/actions. Returns detail, api mock, actions mock, notify msgs, restore.
local function setup(resp, cfg)
  cleanup()
  reset_modules()
  local A = fake_api(resp or default_resp())
  local act = fake_actions()
  package.loaded['azure_pr.api'] = A
  package.loaded['azure_pr.actions'] = act
  -- deterministic default: snippets never resolve (tests needing them re-stub azure_pr.snippet)
  package.loaded['azure_pr.snippet'] = { get = function() end, clear_cache = function() end }
  require('azure_pr.config').setup(vim.tbl_deep_extend('force', { icons = false, detail = { file_preview = false } }, cfg or {}))
  require('azure_pr.ui.highlights').setup()
  local msgs, restore = silence_notify()
  return require 'azure_pr.ui.detail', A, act, msgs, restore
end

local function normalized_pr()
  return require('azure_pr.models').normalize_pr(F.pr())
end

local function lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function find_line(buf, pred)
  local st = require('azure_pr.ui.detail').get_state(buf)
  for l = 1, vim.api.nvim_buf_line_count(buf) do
    if pred(st.items[l], l) then
      return l
    end
  end
end

local function comment_line(buf, thread_id, comment_id)
  return find_line(buf, function(it)
    return it and it.kind == 'comment' and it.thread.id == thread_id and it.comment.id == comment_id
  end)
end

local function thread_line(buf, thread_id)
  return find_line(buf, function(it)
    return it and it.kind == 'thread' and it.thread.id == thread_id
  end)
end

local function loaded(detail, buf)
  return wait_for(function()
    local st = detail.get_state(buf)
    return st and not st.loading and st.threads and #st.threads > 0
  end, 2000)
end

describe('ui.detail', function()
  it('opens a buffer with name, options and loads everything in parallel', function()
    local detail, A, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    eq(buf, vim.api.nvim_get_current_buf())
    eq('azure-pr://pr/101', vim.api.nvim_buf_get_name(buf))
    eq('azure_pr_detail', vim.bo[buf].filetype)
    eq('nofile', vim.bo[buf].buftype)
    falsy(vim.bo[buf].modifiable)
    falsy(vim.bo[buf].swapfile)
    -- the known PR is shown immediately, before any response
    contains(lines(buf)[1], '!101')
    -- all requests started before the first one completes
    eq(1, A.count 'get_pull_request')
    eq(1, A.count 'list_threads')
    eq(1, A.count 'list_statuses')
    eq(1, A.count 'list_policy_evaluations')
    eq(1, A.count 'get_current_user')
    eq({ F.REPO_API.id, 101 }, A.find('get_pull_request').args)
    eq({ F.REPO_API.project.id, 101 }, A.find('list_policy_evaluations').args)
    truthy(loaded(detail, buf))
    local text = table.concat(lines(buf), '\n')
    contains(text, 'Please add a test')
    contains(text, 'for the timeout path')
    contains(text, 'Checks (2/2)')
    contains(text, 'ci/build')
    contains(text, 'Minimum reviewers')
    contains(text, 'Merge readiness')
    contains(text, 'Anna Nowak')
    contains(text, '(you)')
    eq(F.ME.id, detail.get_state(buf).user_id)
    eq('https://dev.azure.com/myorg/MyProject/_git/api-service/pullrequest/101', detail.get_state(buf).pr.url)
    -- system + deleted threads are dropped
    eq(3, #detail.get_state(buf).threads)
    restore()
  end)

  it('applies extmark highlights', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local ns = require('azure_pr.ui.highlights').ns
    local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    truthy(#marks > 10, 'many highlight extmarks')
    local groups = {}
    for _, m in ipairs(marks) do
      groups[m[4].hl_group] = true
    end
    truthy(groups.AzurePRId)
    truthy(groups.AzurePRThreadActive)
    truthy(groups.AzurePRCommentAuthor)
    restore()
  end)

  it('tolerates failing statuses / policy evaluations', function()
    local resp = default_resp()
    resp.list_statuses = { err = 'HTTP 404' }
    resp.list_policy_evaluations = { err = 'HTTP 403: no permission' }
    local detail, _, _, msgs, restore = setup(resp)
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local text = table.concat(lines(buf), '\n')
    falsy(text:find('Checks', 1, true), 'no checks section')
    contains(text, 'Please add a test')
    eq(0, #msgs, 'no notifications for tolerated failures')
    eq('HTTP 404', detail.get_state(buf).check_errors.statuses)
    restore()
  end)

  it('opens from { id } only via the project-level lookup', function()
    local detail, A, _, _, restore = setup()
    local buf = detail.open { id = 101 }
    contains(lines(buf)[1], 'Loading PR !101')
    truthy(loaded(detail, buf))
    eq(1, A.count 'get_pull_request_by_id')
    eq(0, A.count 'get_pull_request', 'PR already known from the by-id lookup')
    eq({ F.REPO_API.id, 101 }, A.find('list_threads').args)
    eq(1, A.count 'list_policy_evaluations')
    contains(lines(buf)[1], 'Add retry policy')
    restore()
  end)

  it('shows an error when the PR cannot be loaded', function()
    local resp = default_resp()
    resp.get_pull_request = { err = 'HTTP 404: not found' }
    local detail, _, _, msgs, restore = setup(resp)
    local buf = detail.open { repository_id = 'r1', id = 555 }
    truthy(wait_for(function()
      return detail.get_state(buf).error ~= nil
    end))
    contains(lines(buf)[1], 'Failed to load PR !555')
    contains(table.concat(lines(buf), '\n'), 'HTTP 404: not found')
    eq(vim.log.levels.ERROR, msgs[#msgs].level)
    -- retry (R): the buffer shows that it is retrying, not the stale error screen
    feed 'R'
    contains(lines(buf)[1], 'Retrying PR !555')
    contains(table.concat(lines(buf), '\n'), 'Last error: HTTP 404')
    truthy(wait_for(function()
      return not detail.get_state(buf).loading
    end))
    contains(lines(buf)[1], 'Failed to load PR !555')
    restore()
  end)

  it(':e in the detail buffer keeps the view working', function()
    local detail, A, _, _, restore = setup()
    local buf = detail.open(normalized_pr(), { split = 'current' })
    truthy(loaded(detail, buf))
    local before = A.count 'get_pull_request'
    vim.cmd 'edit'
    vim.wait(20)
    eq(buf, vim.api.nvim_get_current_buf())
    truthy(vim.api.nvim_buf_is_valid(buf))
    truthy(detail.get_state(buf), 'state kept')
    eq(buf, select(2, detail.find_pr(detail.get_state(buf).pr.id)))
    truthy(wait_for(function()
      return A.count 'get_pull_request' > before and not detail.get_state(buf).loading
    end))
    truthy(vim.api.nvim_buf_line_count(buf) > 5, 're-rendered')
    feed 'R'
    truthy(
      wait_for(function()
        return A.count 'get_pull_request' > before + 1
      end),
      'R still works'
    )
    restore()
  end)

  it('reuses the buffer when the same PR is opened again', function()
    local detail, A, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.cmd 'enew'
    local buf2 = detail.open(normalized_pr())
    eq(buf, buf2)
    eq(buf, vim.api.nvim_get_current_buf())
    truthy(wait_for(function()
      return A.count 'get_pull_request' == 2 and not detail.get_state(buf).loading
    end))
    restore()
  end)

  it('replaces the PR list in its window; q goes back to it', function()
    local detail, _, _, _, restore = setup()
    local list_win = vim.api.nvim_get_current_win()
    local list_buf = vim.api.nvim_get_current_buf()
    vim.bo.filetype = 'azure_pr_list'
    local buf = detail.open(normalized_pr())
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
    eq(list_win, vim.api.nvim_get_current_win())
    eq(buf, vim.api.nvim_get_current_buf())
    feed 'q'
    eq(list_buf, vim.api.nvim_get_current_buf())
    truthy(vim.api.nvim_buf_is_valid(buf), 'detail buffer kept')
    restore()
  end)

  it('<BS> shows the PR list again', function()
    local detail, _, _, _, restore = setup()
    local resumed = 0
    package.loaded['azure_pr.ui.list'] = {
      resume = function()
        resumed = resumed + 1
      end,
    }
    detail.open(normalized_pr())
    feed '<BS>'
    eq(1, resumed)
    package.loaded['azure_pr.ui.list'] = nil
    restore()
  end)

  it('opens in a vertical split with split = vsplit, reusing the detail window', function()
    local detail, _, _, _, restore = setup()
    local list_win = vim.api.nvim_get_current_win()
    vim.bo.filetype = 'azure_pr_list'
    local buf = detail.open(normalized_pr(), { split = 'vsplit' })
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    truthy(vim.api.nvim_get_current_win() ~= list_win)
    eq(buf, vim.api.nvim_get_current_buf())
    vim.api.nvim_set_current_win(list_win)
    local other = require('azure_pr.models').normalize_pr(F.pr { pullRequestId = 202, title = 'Other' })
    local buf2 = detail.open(other, { split = 'vsplit' })
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    eq(buf2, vim.api.nvim_get_current_buf())
    truthy(loaded(detail, buf2))
    restore()
  end)

  it('defines all configured buffer-local keymaps', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    local maps = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
      maps[m.lhs] = true
    end
    -- no <Tab> (global bufferline mapping), no v / y (visual mode and yank stay usable)
    falsy(maps['<Tab>'] or maps['v'] or maps['y'], 'Tab/v/y not shadowed')
    for _, lhs in ipairs { 'c', 'r', 'e', 'd', 's', 't', 'za', '<CR>', 'A', 'o', 'gy', 'R', 'q', '?', '[t', ']t' } do
      truthy(maps[lhs] or maps[vim.api.nvim_replace_termcodes(lhs, true, false, true)], 'keymap ' .. lhs)
    end
    restore()
  end)

  it('respects disabled / remapped keys', function()
    local detail, _, _, _, restore = setup()
    require('azure_pr.config').setup { icons = false, detail = { file_preview = false }, keymaps = { detail = { vote = false, refresh = 'gr' } } }
    local buf = detail.open(normalized_pr())
    local maps = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, 'n')) do
      maps[m.lhs] = true
    end
    falsy(maps.v)
    falsy(maps.R)
    truthy(maps.gr)
    restore()
  end)

  it('maps cursor lines to items and replies with the comment under cursor', function()
    local detail, A, act, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local l = comment_line(buf, 11, 2)
    truthy(l)
    vim.api.nvim_win_set_cursor(0, { l, 0 })
    local item = detail.item_at(buf)
    eq('comment', item.kind)
    eq(2, item.comment.id)
    feed 'r'
    local call = act.last 'reply'
    truthy(call, 'actions.reply called')
    eq(101, call.args[1].id)
    eq(11, call.args[2].id)
    eq(2, call.args[3].id)
    -- on the thread header the parent is the first comment
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, 11), 0 })
    feed 'r'
    eq(1, act.last('reply').args[3].id)
    -- the callback refreshes on success only
    local before = A.count 'get_pull_request'
    act.last('reply').args[4] 'boom'
    eq(before, A.count 'get_pull_request')
    act.last('reply').args[4](nil, {})
    eq(before + 1, A.count 'get_pull_request')
    truthy(wait_for(function()
      return not detail.get_state(buf).loading
    end))
    restore()
  end)

  it('reply / status need a thread under cursor', function()
    local detail, _, act, msgs, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    feed 'r'
    feed 's'
    eq(nil, act.last 'reply')
    eq(nil, act.last 'set_thread_status')
    eq(2, #msgs)
    vim.api.nvim_win_set_cursor(0, { comment_line(buf, 12, 1), 0 })
    feed 's'
    eq(12, act.last('set_thread_status').args[2].id)
    restore()
  end)

  it('edits / deletes only own comments', function()
    local detail, _, act, msgs, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.api.nvim_win_set_cursor(0, { comment_line(buf, 11, 1), 0 }) -- Jan's comment
    feed 'e'
    feed 'd'
    eq(nil, act.last 'edit_comment')
    eq(nil, act.last 'delete_comment')
    contains(msgs[#msgs].msg, 'your own comments')
    vim.api.nvim_win_set_cursor(0, { comment_line(buf, 11, 2) + 1, 0 }) -- body line of my comment
    feed 'e'
    eq(2, act.last('edit_comment').args[3].id)
    feed 'd'
    eq(2, act.last('delete_comment').args[3].id)
    eq(11, act.last('delete_comment').args[2].id)
    restore()
  end)

  it('general comment, vote, browser, yank delegate to actions', function()
    local detail, _, act, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    feed 'c'
    feed 'A'
    feed 'o'
    feed 'gy'
    for _, name in ipairs { 'comment', 'vote', 'open_in_browser', 'yank_url' } do
      truthy(act.last(name), name)
      eq(101, act.last(name).args[1].id)
    end
    restore()
  end)

  it('folds threads and toggles resolved threads keeping the cursor', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local n_before = vim.api.nvim_buf_line_count(buf)
    vim.api.nvim_win_set_cursor(0, { comment_line(buf, 11, 2), 0 })
    feed 'za'
    truthy(detail.get_state(buf).folded[11])
    eq(nil, comment_line(buf, 11, 2))
    eq(thread_line(buf, 11), vim.api.nvim_win_get_cursor(0)[1])
    truthy(vim.api.nvim_buf_line_count(buf) < n_before)
    feed 'za'
    falsy(detail.get_state(buf).folded[11])
    truthy(comment_line(buf, 11, 2))
    -- hide resolved: threads 12 (fixed) and 15 (wontFix) disappear, cursor stays on 11
    feed 't'
    falsy(detail.get_state(buf).show_resolved)
    eq(nil, thread_line(buf, 12))
    eq(nil, thread_line(buf, 15))
    eq(thread_line(buf, 11), vim.api.nvim_win_get_cursor(0)[1])
    contains(table.concat(lines(buf), '\n'), '2 resolved hidden')
    feed 't'
    truthy(thread_line(buf, 12))
    restore()
  end)

  it('jumps between threads with ]t / [t', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    -- newest activity first: #15, #11, #12
    feed ']t'
    eq(thread_line(buf, 15), vim.api.nvim_win_get_cursor(0)[1])
    feed ']t'
    eq(thread_line(buf, 11), vim.api.nvim_win_get_cursor(0)[1])
    feed ']t'
    eq(thread_line(buf, 12), vim.api.nvim_win_get_cursor(0)[1])
    feed ']t' -- no next: stays
    eq(thread_line(buf, 12), vim.api.nvim_win_get_cursor(0)[1])
    feed '[t'
    eq(thread_line(buf, 11), vim.api.nvim_win_get_cursor(0)[1])
    restore()
  end)

  it(']t / [t scroll so the whole thread frame (down to its bottom border) is visible', function()
    local detail, _, _, _, restore = setup()
    local global_so = vim.o.scrolloff
    vim.o.scrolloff = 6 -- like the user config
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.cmd 'silent! only'
    eq(0, vim.wo.scrolloff, 'detail window has no scrolloff margin')
    vim.api.nvim_win_set_height(0, 14) -- frames start below the fold; #11 (10 lines) only fits without scrolloff
    local function bottom_of(top)
      local st = detail._states[buf]
      local l = top
      while st.items[l + 1] and st.items[l + 1].thread == st.items[top].thread do
        l = l + 1
      end
      return l
    end
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd 'normal! zt'
    for _, id in ipairs { 15, 11, 12 } do
      feed ']t'
      local top = thread_line(buf, id)
      eq(top, vim.api.nvim_win_get_cursor(0)[1])
      local bottom = bottom_of(top)
      truthy(bottom > top, 'frame spans several lines')
      truthy(vim.fn.line 'w0' <= top, 'top border visible for #' .. id)
      truthy(vim.fn.line 'w$' >= bottom, 'bottom border visible for #' .. id .. ' (w$=' .. vim.fn.line 'w$' .. ', bottom=' .. bottom .. ')')
    end
    feed '[t'
    local top = thread_line(buf, 11)
    truthy(vim.fn.line 'w0' <= top and vim.fn.line 'w$' >= bottom_of(top), 'whole #11 visible after [t')
    -- a frame taller than the window: its top border goes to the window top
    vim.cmd 'split'
    vim.api.nvim_win_set_height(0, 6)
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.cmd 'normal! zt'
    feed ']t'
    feed ']t'
    eq(top, vim.api.nvim_win_get_cursor(0)[1])
    truthy(bottom_of(top) - top + 1 > 6, '#11 taller than the window')
    eq(top, vim.fn.line 'w0')
    vim.o.scrolloff = global_so
    restore()
  end)

  it(']t keeps the whole first thread visible when wrapped lines (description) sit above it', function()
    -- long description lines right above the comments wrap in the detail window (wrap is on):
    -- each takes several screen rows, so buffer lines != screen rows
    local long = string.rep('word ', 60)
    local description = table.concat({ long, long, long, long, long, long }, '\n')
    local resp = default_resp()
    resp.get_pull_request.description = description
    resp.get_pull_request_by_id.description = description
    local detail, _, _, _, restore = setup(resp)
    local pr = normalized_pr()
    pr.description = description
    local buf = detail.open(pr)
    truthy(loaded(detail, buf))
    vim.cmd 'silent! only'
    -- like the screenshot: the first thread's top border near the last screen row, its body below,
    -- wrapped description lines above it (buffer lines != screen rows); every window height
    local top = thread_line(buf, 15)
    local st = detail._states[buf]
    local bottom = top
    while st.items[bottom + 1] and st.items[bottom + 1].thread == st.items[top].thread do
      bottom = bottom + 1
    end
    vim.cmd 'split'
    for height = bottom - top + 1, 20 do
      vim.api.nvim_win_set_height(0, height)
      local first = top
      while first > 1 and vim.api.nvim_win_text_height(0, { start_row = first - 2, end_row = top - 1 }).all <= height do
        first = first - 1
      end
      vim.fn.winrestview { topline = first, lnum = first, col = 0 }
      vim.cmd 'redraw'
      feed ']t'
      eq(top, vim.api.nvim_win_get_cursor(0)[1])
      vim.cmd 'redraw'
      local where = ' (height ' .. height .. ', w0=' .. vim.fn.line 'w0' .. ', w$=' .. vim.fn.line 'w$' .. ', top=' .. top .. ', bottom=' .. bottom .. ')'
      truthy(vim.fn.line 'w0' <= top, 'top border visible' .. where)
      truthy(vim.fn.line 'w$' >= bottom, 'bottom border visible' .. where)
    end
    restore()
  end)

  it('refresh keeps the cursor on the same comment when lines shift', function()
    local resp = default_resp()
    local detail, A, _, _, restore = setup(resp)
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local l = comment_line(buf, 11, 1)
    vim.api.nvim_win_set_cursor(0, { l + 1, 0 }) -- second body line of Jan's comment
    -- a new thread (newest, so shown first) and a longer description push everything down
    local threads = F.threads()
    table.insert(threads, {
      id = 20,
      publishedDate = '2024-03-20T00:00:00Z',
      status = 'active',
      comments = { F.comment(1, F.ANNA, 'first!\nsecond line\nthird line', { publishedDate = '2024-03-20T00:00:00Z' }) },
    })
    A.resp.list_threads = threads
    A.resp.get_pull_request = F.pr { description = 'one\ntwo\nthree\nfour\nfive' }
    feed 'R'
    truthy(wait_for(function()
      return A.count 'list_threads' == 2 and not detail.get_state(buf).loading
    end))
    truthy(thread_line(buf, 20))
    local nl = comment_line(buf, 11, 1)
    truthy(nl > l, 'lines shifted')
    eq(nl + 1, vim.api.nvim_win_get_cursor(0)[1])
    restore()
  end)

  it('ignores stale responses from an older load', function()
    local resp = default_resp()
    local detail, A, _, _, restore = setup(resp)
    local buf = detail.open(normalized_pr())
    -- second load starts before the first finishes; only its data must win
    A.resp.get_pull_request = F.pr { title = 'Newest title' }
    detail.refresh(buf)
    truthy(wait_for(function()
      return A.count 'get_pull_request' == 2 and not detail.get_state(buf).loading and #detail.get_state(buf).threads > 0
    end))
    vim.wait(50)
    contains(lines(buf)[1], 'Newest title')
    restore()
  end)

  it('<CR> on a general thread header folds it', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, 12), 0 })
    feed '<CR>'
    truthy(detail.get_state(buf).folded[12])
    restore()
  end)

  it('checks: pipeline names, Q re-queues, gQ runs a pipeline, <CR> opens the build', function()
    local resp = default_resp()
    local BUILD = { id = '0609b952-1397-4640-95ec-e00a01b2c241', displayName = 'Build' }
    resp.list_policy_evaluations = {
      { evaluationId = 'ev-1', status = 'rejected', context = { buildId = 5 }, configuration = { isBlocking = true, type = BUILD, settings = { buildDefinitionId = 7 } } },
    }
    resp.list_build_definitions = { { id = 7, name = 'TEST AND BUILD' } }
    local detail, A, act, _, restore = setup(resp)
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    truthy(wait_for(function()
      return table.concat(lines(buf), '\n'):find('TEST AND BUILD', 1, true) ~= nil
    end, 2000), 'pipeline name resolved')
    eq(1, A.count 'list_build_definitions')
    eq({ F.REPO_API.id }, A.find('list_build_definitions').args)
    local l = find_line(buf, function(it)
      return it and it.kind == 'check'
    end)
    contains(lines(buf)[l], 'Build failed')
    contains(lines(buf)[l], 'Q re-queue')

    vim.api.nvim_win_set_cursor(0, { l, 0 })
    feed 'Q'
    local call = act.last 'requeue_check'
    eq(101, call.args[1].id)
    eq('ev-1', call.args[2].evaluation_id)
    eq(nil, call.args[3], 'no picker list with a check under the cursor')
    feed '<CR>'
    eq('ev-1', act.last('open_check').args[1].evaluation_id)

    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    feed 'Q'
    call = act.last 'requeue_check'
    eq(nil, call.args[2])
    eq('ev-1', call.args[3][1].evaluation_id, 'picker gets the PR checks')
    feed 'gQ'
    eq(101, act.last('run_pipeline').args[1].id)

    -- a refresh does not look the pipeline names up again
    feed 'R'
    wait_for(function()
      return A.count 'list_policy_evaluations' == 2 and not detail.get_state(buf).loading
    end)
    eq(1, A.count 'list_build_definitions')
    restore()
  end)

  it('shows a help float and closes the view', function()
    local detail, _, _, _, restore = setup()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    feed '?'
    local win = vim.api.nvim_get_current_win()
    eq('editor', vim.api.nvim_win_get_config(win).relative)
    local help = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    contains(help, 'Reply to thread')
    contains(help, '[t')
    feed 'q'
    falsy(vim.api.nvim_win_is_valid(win))
    eq(buf, vim.api.nvim_get_current_buf())
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if b ~= buf and vim.bo[b].filetype ~= 'azure_pr_detail' then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    -- with a split: q closes only the detail window
    vim.cmd 'vsplit'
    eq(2, #vim.api.nvim_tabpage_list_wins(0))
    feed 'q'
    eq(1, #vim.api.nvim_tabpage_list_wins(0))
    -- last window: the buffer is dropped
    feed 'q'
    falsy(vim.api.nvim_buf_is_valid(buf))
    eq(nil, detail.get_state(buf))
    restore()
  end)
end)

cleanup()

describe('ui.detail (review fixes)', function()
  it(':bdelete of the detail buffer does not leave a broken view on reopen', function()
    local detail, _, _, _, restore = setup()
    vim.cmd 'vsplit'
    local buf = detail.open(normalized_pr(), { split = 'current' })
    truthy(loaded(detail, buf))
    vim.cmd('bdelete ' .. buf)
    eq(nil, detail.get_state(buf), 'state dropped on unload')
    local buf2 = detail.open(normalized_pr(), { split = 'current' })
    truthy(loaded(detail, buf2))
    eq('nofile', vim.bo[buf2].buftype)
    eq('azure_pr_detail', vim.bo[buf2].filetype)
    truthy(vim.fn.maparg('c', 'n', false, true).buffer == 1, 'keymaps present')
    wait_for(function()
      return not vim.api.nvim_buf_is_valid(buf) or buf == buf2
    end, 500)
    restore()
  end)

  it('shows loading and error states for threads instead of "No comments yet"', function()
    local resp = default_resp()
    resp.list_threads = { err = 'HTTP 500' }
    local detail, _, _, _, restore = setup(resp)
    local buf = detail.open(normalized_pr(), { split = 'current' })
    local text = table.concat(lines(buf), '\n')
    contains(text, 'Loading comments')
    wait_for(function()
      local st = detail.get_state(buf)
      return st and not st.loading
    end, 2000)
    text = table.concat(lines(buf), '\n')
    contains(text, 'Failed to load threads: HTTP 500')
    falsy(text:find('No comments yet', 1, true))
    restore()
  end)

  describe('snippets, width and store', function()
    local function with_snippet(get)
      local snip = { calls = {}, clear_cache = function() end }
      snip.get = function(pr, t, cwd, cb)
        table.insert(snip.calls, { pr = pr, thread = t, cwd = cwd })
        get(t, cb)
      end
      package.loaded['azure_pr.snippet'] = snip
      return snip
    end

    it('shows Loading code, then fetched code lines, rendering once for many threads', function()
      local detail, _, _, _, restore = setup()
      local pending = {}
      local snip = with_snippet(function(t, cb)
        pending[#pending + 1] = { t = t, cb = cb }
      end)
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      truthy(#pending > 0)
      eq(vim.fn.getcwd(), snip.calls[1].cwd)
      contains(table.concat(lines(buf), '\n'), 'Loading code…')
      local renders = 0
      local orig = require('azure_pr.ui.render').pr_detail
      require('azure_pr.ui.render').pr_detail = function(...)
        renders = renders + 1
        return orig(...)
      end
      for _, p in ipairs(pending) do
        p.cb({ { kind = ' ', new = 42, old = 42, text = 'local snippet_marker = 1', focus = true } })
      end
      wait_for(function()
        return table.concat(lines(buf), '\n'):find('snippet_marker', 1, true) ~= nil
      end, 1000)
      contains(table.concat(lines(buf), '\n'), 'local snippet_marker = 1')
      falsy(table.concat(lines(buf), '\n'):find('Loading code', 1, true))
      eq(1, renders)
      require('azure_pr.ui.render').pr_detail = orig
      restore()
    end)

    it('renders snippets that arrive in separate ticks', function()
      local detail, _, _, _, restore = setup()
      local pending = {}
      with_snippet(function(t, cb)
        pending[#pending + 1] = { t = t, cb = cb }
      end)
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      truthy(#pending >= 2, 'fixture has at least two file threads')
      local function text()
        return table.concat(lines(buf), '\n')
      end
      pending[1].cb { { kind = ' ', new = 1, old = 1, text = 'first_snip', focus = true } }
      wait_for(function()
        return text():find('first_snip', 1, true) ~= nil
      end, 1000)
      contains(text(), 'Loading code…')
      pending[2].cb { { kind = ' ', new = 1, old = 1, text = 'second_snip', focus = true } }
      wait_for(function()
        return text():find('second_snip', 1, true) ~= nil
      end, 1000)
      contains(text(), 'first_snip')
      contains(text(), 'second_snip')
      restore()
    end)

    it('shows (code unavailable) when the snippet fails', function()
      local detail, _, _, _, restore = setup()
      with_snippet(function(_, cb)
        cb(nil, 'code unavailable')
      end)
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      wait_for(function()
        return table.concat(lines(buf), '\n'):find('(code unavailable)', 1, true) ~= nil
      end, 1000)
      contains(table.concat(lines(buf), '\n'), '(code unavailable)')
      restore()
    end)

    it('does not refetch snippets on refresh when source_commit is unchanged', function()
      local detail, _, _, _, restore = setup()
      local snip = with_snippet(function(_, cb)
        cb { { kind = ' ', new = 1, old = 1, text = 'x', focus = true } }
      end)
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      local n = #snip.calls
      truthy(n > 0)
      local done = false
      detail.refresh(buf, function()
        done = true
      end)
      wait_for(function()
        return done
      end, 2000)
      eq(n, #snip.calls)
      detail.get_state(buf).snippets_commit = 'older-commit' -- as if the PR head moved since
      done = false
      detail.refresh(buf, function()
        done = true
      end)
      wait_for(function()
        return done
      end, 2000)
      truthy(#snip.calls > n)
      restore()
    end)

    it('stores unfiltered threads in threads_store', function()
      local detail, _, _, _, restore = setup()
      with_snippet(function() end)
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      local e = require('azure_pr.threads_store').get(101)
      truthy(e)
      truthy(#e.threads > 0)
      for _, t in ipairs(e.threads) do
        falsy(t.is_system)
      end
      restore()
    end)

    it('re-renders frames with the new width on WinResized', function()
      local detail, _, _, _, restore = setup()
      with_snippet(function() end)
      vim.cmd 'silent! only'
      vim.cmd 'vsplit'
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      local win = vim.fn.bufwinid(buf)
      local function frame_width()
        for _, l in ipairs(lines(buf)) do
          if l:match '^%+%-.*%-%+$' then
            return vim.fn.strdisplaywidth(l)
          end
        end
      end
      vim.api.nvim_win_set_width(win, 50)
      vim.cmd 'doautocmd WinResized'
      local w1 = frame_width()
      vim.api.nvim_win_set_width(win, 70)
      vim.cmd 'doautocmd WinResized'
      local w2 = frame_width()
      eq(50, w1)
      eq(70, w2)
      truthy(w1 and w2 and w2 > w1, 'frame widens: ' .. tostring(w1) .. ' -> ' .. tostring(w2))
      restore()
    end)

    it('re-renders and restores window options when shown in another window (e.g. a picker jump)', function()
      local function frame_width_of(b)
        for _, l in ipairs(lines(b)) do
          if l:match '^%+%-.*%-%+$' then
            return vim.fn.strdisplaywidth(l)
          end
        end
      end
      local detail, _, _, _, restore = setup()
      with_snippet(function() end)
      vim.cmd 'silent! only'
      vim.cmd 'vsplit'
      local buf = detail.open(normalized_pr(), { split = 'current' })
      truthy(loaded(detail, buf))
      local wide = vim.fn.bufwinid(buf)
      vim.api.nvim_win_set_width(wide, 30) -- frames: minimum width 40
      vim.cmd 'doautocmd WinResized'
      -- another, wider window with line numbers (like a plain file window) jumps to the buffer
      local other = vim.fn.win_getid(vim.fn.winnr 'l')
      vim.api.nvim_set_current_win(other)
      vim.wo[other].number = true
      vim.cmd('enew')
      vim.cmd('buffer ' .. buf)
      local narrow = frame_width_of(buf)
      eq(vim.api.nvim_win_get_width(other), narrow, 'frames follow the new window on BufWinEnter')
      vim.api.nvim_win_close(wide, true)
      vim.cmd 'doautocmd WinResized'
      local function frame_width()
        for _, l in ipairs(lines(buf)) do
          if l:match '^%+%-.*%-%+$' then
            return vim.fn.strdisplaywidth(l)
          end
        end
      end
      falsy(vim.wo[other].number, 'detail window options applied')
      eq(vim.api.nvim_win_get_width(other), frame_width())
      restore()
    end)
  end)
end)

cleanup()

describe('ui.detail file preview', function()
  local function with_preview()
    local detail, A, act, msgs, restore = setup(nil, { detail = { file_preview = true } })
    local calls = { show = {}, close = {} }
    package.loaded['azure_pr.ui.preview'] = {
      show = function(win, pr, thread, threads)
        table.insert(calls.show, { win = win, pr = pr, thread = thread, threads = threads })
      end,
      close = function(win)
        table.insert(calls.close, win)
      end,
      win = function() end,
    }
    local function done()
      package.loaded['azure_pr.ui.preview'] = nil
      restore()
    end
    return detail, calls, done, A, act, msgs
  end

  it('preview shows the first file thread after load', function()
    local detail, calls, done = with_preview()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    truthy(wait_for(function()
      return #calls.show > 0
    end))
    eq(vim.api.nvim_get_current_win(), calls.show[1].win)
    truthy(calls.show[1].thread.file_path and calls.show[1].thread.file_path ~= '')
    eq(detail.get_state(buf).threads, calls.show[1].threads)
    done()
  end)

  it('preview follows the thread under the cursor after the debounce', function()
    local detail, calls, done = with_preview()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    wait_for(function()
      return #calls.show > 0
    end)
    local first = calls.show[#calls.show].thread.id
    local other = first == 11 and 15 or 11
    local n = #calls.show
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, other), 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = buf })
    eq(n, #calls.show, 'debounced')
    truthy(wait_for(function()
      return #calls.show > n
    end, 1000))
    eq(other, calls.show[#calls.show].thread.id)
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = buf })
    vim.wait(300)
    eq(n + 1, #calls.show, 'same thread: no reload')
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, 12), 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = buf })
    vim.wait(300)
    eq(n + 1, #calls.show, 'general thread keeps the last file')
    done()
  end)

  it('<CR> on a file thread updates the preview without moving focus', function()
    local detail, calls, done = with_preview()
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local dwin = vim.api.nvim_get_current_win()
    local wins = #vim.api.nvim_tabpage_list_wins(0)
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, 15), 0 })
    local n = #calls.show
    feed '<CR>'
    eq(n + 1, #calls.show)
    eq(15, calls.show[#calls.show].thread.id)
    eq(dwin, vim.api.nvim_get_current_win())
    eq(wins, #vim.api.nvim_tabpage_list_wins(0))
    done()
  end)

  it('<BS> and q close the preview', function()
    local detail, calls, done = with_preview()
    package.loaded['azure_pr.ui.list'] = { resume = function() end }
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    local dwin = vim.api.nvim_get_current_win()
    feed '<BS>'
    eq({ dwin }, calls.close)
    package.loaded['azure_pr.ui.list'] = nil
    vim.api.nvim_win_set_buf(dwin, buf)
    feed 'q'
    eq({ dwin, dwin }, calls.close)
    done()
  end)

  it('reopening a PR after <BS> shows its preview again', function()
    local detail, calls, done = with_preview()
    package.loaded['azure_pr.ui.list'] = { resume = function() end }
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    wait_for(function()
      return #calls.show > 0
    end)
    feed '<BS>'
    vim.cmd 'enew'
    local n = #calls.show
    detail.open(normalized_pr())
    truthy(wait_for(function()
      return #calls.show > n
    end, 1000), 'preview shown again')
    package.loaded['azure_pr.ui.list'] = nil
    done()
  end)

  it('file_preview = false disables only the automatic preview', function()
    local detail, _, _, _, restore = setup()
    local calls = 0
    package.loaded['azure_pr.ui.preview'] = {
      show = function()
        calls = calls + 1
      end,
      close = function() end,
      win = function() end,
    }
    local buf = detail.open(normalized_pr())
    truthy(loaded(detail, buf))
    vim.api.nvim_win_set_cursor(0, { thread_line(buf, 15), 0 })
    vim.api.nvim_exec_autocmds('CursorMoved', { buffer = buf })
    vim.wait(300)
    eq(0, calls, 'no automatic preview')
    feed '<CR>'
    eq(1, calls, '<CR> still shows the file')
    package.loaded['azure_pr.ui.preview'] = nil
    restore()
  end)
end)

cleanup()
