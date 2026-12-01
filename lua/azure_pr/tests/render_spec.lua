---@diagnostic disable: duplicate-set-field, need-check-nil, param-type-mismatch, assign-type-mismatch, redundant-parameter, cast-local-type, missing-parameter
local render = require 'azure_pr.ui.render'
local hl = require 'azure_pr.ui.highlights'

local NOW = 1700000000
local DAY = 86400
local icons = hl.icons(false) -- ascii, deterministic

local function mkpr(id, o)
  o = o or {}
  return {
    id = id,
    title = o.title or ('PR number ' .. id),
    description = o.description,
    status = o.status or 'active',
    is_draft = o.is_draft or false,
    merge_status = o.merge_status,
    created_at = o.created_at or (NOW - 3 * DAY),
    author = o.author or { id = 'u1', name = 'Jan Kowalski', unique_name = 'jan@x.pl' },
    repository = o.repository or { id = 'r1', name = 'repo-a', project_id = 'p1', project_name = 'Proj' },
    source_branch = o.source_branch or 'feature/x',
    target_branch = o.target_branch or 'main',
    reviewers = o.reviewers or {},
    review_state = o.review_state or 'no_votes',
    labels = o.labels or {},
    url = o.url,
  }
end

local function comment(id, parent, author, content, ts, extra)
  local c = { id = id, parent_id = parent, author = { id = author, name = author }, content = content, published_at = ts or NOW - DAY, type = 'text' }
  for k, v in pairs(extra or {}) do
    c[k] = v
  end
  return c
end

local function check_result(res)
  truthy(type(res.lines) == 'table')
  for i, l in ipairs(res.lines) do
    falsy(l:find '[\r\n]', 'line ' .. i .. ' contains newline: ' .. vim.inspect(l))
  end
  for _, h in ipairs(res.highlights) do
    truthy(h[1] >= 0 and h[1] < #res.lines, 'hl line in range ' .. vim.inspect(h))
    local len = #res.lines[h[1] + 1]
    truthy(h[2] >= 0 and h[2] <= len, 'hl start in range ' .. vim.inspect(h))
    truthy(h[3] == -1 or (h[3] >= h[2] and h[3] <= len), 'hl end in range ' .. vim.inspect(h))
    truthy(type(h[4]) == 'string' and h[4]:match '^AzurePR', 'hl group ' .. vim.inspect(h))
  end
end

local function find_line(res, needle, from)
  for i = from or 1, #res.lines do
    if res.lines[i]:find(needle, 1, true) then
      return i
    end
  end
end

describe('highlights', function()
  it('defines groups with default links', function()
    hl.setup()
    local g = vim.api.nvim_get_hl(0, { name = 'AzurePRApproved' })
    eq('DiagnosticOk', g.link)
    -- user override survives setup (default = true)
    vim.api.nvim_set_hl(0, 'AzurePRId', { fg = '#ff0000' })
    hl.setup()
    eq(nil, vim.api.nvim_get_hl(0, { name = 'AzurePRId' }).link)
    truthy(vim.api.nvim_get_hl(0, { name = 'AzurePRId' }).fg)
  end)

  it('icons have all keys in both modes', function()
    local keys = {
      'approved',
      'rejected',
      'waiting',
      'no_vote',
      'draft',
      'completed',
      'abandoned',
      'thread_active',
      'thread_resolved',
      'comment',
      'file',
      'collapsed',
      'expanded',
      'user',
    }
    for _, mode in ipairs { true, false } do
      local ic = hl.icons(mode)
      for _, k in ipairs(keys) do
        truthy(type(ic[k]) == 'string' and #ic[k] > 0, 'icon ' .. k)
      end
    end
    eq('v', hl.icons(false).expanded)
  end)

  it('namespace exists', function()
    truthy(type(hl.ns) == 'number')
  end)
end)

describe('render.pr_list', function()
  local groups = {
    {
      key = 'repo-a',
      label = 'repo-a',
      items = {
        mkpr(101, { title = 'Short', review_state = 'approved' }),
        mkpr(7, { title = 'A much longer title with ąęś unicode', author = { id = 'u2', name = 'Zażółć' }, created_at = NOW - 5 * 3600 }),
      },
    },
    {
      key = 'repo-b',
      label = 'repo-b',
      items = { mkpr(55, { title = 'multi\nline title', is_draft = true, review_state = 'draft', source_branch = 'fix/y', target_branch = 'develop' }) },
    },
  }

  it('renders header, hint, groups and rows', function()
    local res = render.pr_list(groups, { status = 'active', group_by = 'repository', filters_desc = 'mine', total = 40, now = NOW, icons = icons })
    check_result(res)
    contains(res.lines[1], 'Azure DevOps PRs')
    contains(res.lines[1], '[active]')
    contains(res.lines[1], 'group: repository')
    contains(res.lines[1], 'filter: mine')
    contains(res.lines[1], '(3/40)')
    contains(res.lines[2], '? help')
    eq('', res.lines[3])
    local gl = find_line(res, 'repo-a (2)')
    truthy(gl)
    eq('v repo-a (2)', res.lines[gl])
    eq('group', res.items[gl].kind)
    eq('repo-a', res.items[gl].group_key)
    local row = find_line(res, '!101')
    eq('pr', res.items[row].kind)
    eq(101, res.items[row].pr.id)
    eq('repo-a', res.items[row].group_key)
    contains(res.lines[row], 'Jan Kowalski')
    contains(res.lines[row], 'feature/x -> main')
    contains(res.lines[row], '3d ago')
    contains(res.lines[find_line(res, '!7 ')], '5h ago')
    contains(res.lines[find_line(res, '!55')], 'multi line title')
  end)

  it('aligns columns by display width', function()
    local res = render.pr_list(groups, { now = NOW, icons = icons })
    local rows = {}
    for i = 1, #res.lines do
      if res.items[i] and res.items[i].kind == 'pr' then
        rows[#rows + 1] = res.lines[i]
      end
    end
    eq(3, #rows)
    local function col_of(line, needle)
      local s = line:find(needle, 1, true)
      return vim.fn.strdisplaywidth(line:sub(1, s - 1))
    end
    -- title column
    eq(col_of(rows[1], 'Short'), col_of(rows[2], 'A much'))
    -- author column (Zażółć has multibyte chars)
    eq(col_of(rows[1], 'Jan'), col_of(rows[2], 'Zażółć'))
    -- branch column
    eq(col_of(rows[1], 'feature/x'), col_of(rows[3], 'fix/y'))
    -- age column
    eq(col_of(rows[1], '3d ago'), col_of(rows[2], '5h ago'))
  end)

  it('truncates titles to fit width', function()
    local long = { { key = 'k', label = 'k', items = { mkpr(1, { title = string.rep('x', 200) }) } } }
    local res = render.pr_list(long, { now = NOW, icons = icons, width = 100 })
    check_result(res)
    local row = find_line(res, '!1')
    contains(res.lines[row], '…')
    truthy(vim.fn.strdisplaywidth(res.lines[row]) <= 100, 'row fits width: ' .. vim.fn.strdisplaywidth(res.lines[row]))
  end)

  it('collapsed groups hide rows', function()
    local res = render.pr_list(groups, { now = NOW, icons = icons, collapsed = { ['repo-a'] = true } })
    check_result(res)
    local gl = find_line(res, 'repo-a (2)')
    eq('> repo-a (2)', res.lines[gl])
    truthy(res.items[gl].collapsed)
    falsy(find_line(res, '!101'))
    truthy(find_line(res, '!55'))
  end)

  it('highlights id, author, state icon', function()
    local res = render.pr_list(groups, { now = NOW, icons = icons })
    local row = find_line(res, '!101')
    local found = {}
    for _, h in ipairs(res.highlights) do
      if h[1] == row - 1 then
        found[h[4]] = res.lines[row]:sub(h[2] + 1, h[3])
      end
    end
    eq('!101', found.AzurePRId:gsub('%s+$', ''))
    eq('+', found.AzurePRApproved)
    contains(found.AzurePRAuthor, 'Jan Kowalski')
  end)

  it('adds the comment column only when some PR has stats', function()
    local plain = render.pr_list({ { key = 'all', label = 'All', items = { mkpr(1) } } }, { icons = icons, now = NOW })
    falsy(table.concat(plain.lines, '\n'):find('resolved', 1, true))

    local a = mkpr(1)
    a.comment_stats = { comments = 12, threads = 10, resolved = 8 }
    local b = mkpr(2)
    b.comment_stats = { comments = 3, threads = 2, resolved = 2 }
    local c = mkpr(3)
    c.comment_stats = { comments = 0, threads = 0, resolved = 0 }
    local d = mkpr(4)
    d.stats_loading = true
    local res = render.pr_list({ { key = 'all', label = 'All', items = { a, b, c, d } } }, { icons = icons, now = NOW })
    local rows = {}
    for lnum, item in pairs(res.items) do
      if item.kind == 'pr' then
        rows[item.pr.id] = res.lines[lnum]
      end
    end
    contains(rows[1], '* 12  8/10 resolved')
    contains(rows[2], '* 3   2/2 resolved')
    contains(rows[3], '* 0')
    falsy(rows[3]:find('resolved', 1, true))
    contains(rows[4], icons.ellipsis)
    -- authors stay aligned after the column
    eq(rows[1]:find('Jan Kowalski', 1, true), rows[3]:find('Jan Kowalski', 1, true))
    local groups = {}
    for _, h in ipairs(res.highlights) do
      groups[h[4]] = true
    end
    truthy(groups.AzurePRWaiting, '8/10 is waiting')
    truthy(groups.AzurePRApproved, '2/2 is approved')
  end)

  it('empty list shows message', function()
    local res = render.pr_list({}, { now = NOW, icons = icons, filters_desc = 'x' })
    check_result(res)
    truthy(find_line(res, 'No pull requests match'))
    contains(res.lines[1], '(0)')
  end)
end)

describe('render.pr_detail', function()
  local pr = mkpr(123, {
    title = 'Add feature',
    description = 'Line one\r\n\r\n- bullet\nlast',
    merge_status = 'succeeded',
    url = 'https://dev.azure.com/o/p/_git/r/pullrequest/123',
    review_state = 'waiting',
    reviewers = {
      { id = 'u9', name = 'Anna', vote = 10, is_required = true },
      { id = 'me', name = 'Me Myself', vote = -5 },
      { id = 'g1', name = '[Proj]\\Team', vote = 0, is_container = true },
    },
  })
  local threads = {
    {
      id = 1,
      status = 'active',
      comments = {
        comment(10, 0, 'Anna', 'Top level\nsecond line', NOW - 2 * DAY),
        comment(11, 10, 'me', 'Reply one', NOW - DAY),
        comment(12, 11, 'Anna', 'Nested reply', NOW - 3600),
        comment(13, 10, 'Bob', 'Reply two', NOW - 2 * 3600),
      },
    },
    {
      id = 2,
      status = 'fixed',
      file_path = '/src/main.lua',
      line = 42,
      comments = { comment(20, 0, 'Bob', 'Fix this', NOW - DAY) },
    },
    {
      id = 3,
      status = 'pending',
      file_path = '/lua/x.lua',
      line = 5,
      end_line = 8,
      comments = { comment(30, 0, 'Bob', 'range', NOW - DAY), comment(31, 30, 'Anna', 'gone', NOW, { is_deleted = true }) },
    },
  }
  local statuses = { { state = 'succeeded', description = 'Build ok', context = { name = 'build', genre = 'ci' } } }
  local BUILD = { id = '0609b952-1397-4640-95ec-e00a01b2c241', displayName = 'Build' }
  local policies = {
    {
      evaluationId = 'ev-min',
      status = 'rejected',
      configuration = { isBlocking = true, type = { displayName = 'Minimum number of reviewers' }, settings = { minimumApproverCount = 2 } },
    },
    { evaluationId = 'ev-com', status = 'rejected', configuration = { isBlocking = true, type = { id = 'C6A1889D-B943-4856-B76F-9E46BB6B0DF2' } } },
    {
      evaluationId = 'ev-lint',
      status = 'approved',
      context = { buildId = 501 },
      configuration = { isBlocking = true, type = BUILD, settings = { buildDefinitionId = 7, displayName = 'CHECK LINTING ISSUES' } },
    },
    {
      evaluationId = 'ev-trivy',
      status = 'approved',
      context = { buildId = 502 },
      configuration = { isBlocking = false, type = BUILD, settings = { buildDefinitionId = 9 } },
    },
    { evaluationId = 'ev-na', status = 'notApplicable', configuration = { isBlocking = true, type = BUILD, settings = { buildDefinitionId = 11 } } },
  }

  local function do_render(o)
    o = vim.tbl_extend(
      'force',
      { now = NOW, icons = icons, user_id = 'me', statuses = statuses, policies = policies, date_format = '%Y', definition_names = { [9] = 'TRIVY SCAN' } },
      o or {}
    )
    local res = render.pr_detail(pr, threads, o)
    check_result(res)
    return res
  end

  it('renders title, hint and meta', function()
    local res = do_render()
    eq('!123 Add feature', res.lines[1])
    eq('pr', res.items[1].kind)
    contains(res.lines[2], '? help')
    truthy(find_line(res, 'Status:'))
    contains(res.lines[find_line(res, 'Branches:')], 'feature/x -> main')
    falsy(find_line(res, 'Merge:'), 'merge status moved to Merge readiness')
    contains(res.lines[find_line(res, 'URL:')], 'pullrequest/123')
    contains(res.lines[find_line(res, 'Author:')], 'Jan Kowalski')
    contains(res.lines[find_line(res, 'Review:')], 'Waiting for author')
    -- keys aligned
    local a = res.lines[find_line(res, 'Status:')]:find('active', 1, true)
    local r = res.lines[find_line(res, 'Repository:')]:find('repo-a', 1, true)
    eq(a, r)
  end)

  it('renders reviewers with votes', function()
    local res = do_render()
    local l = find_line(res, 'Reviewers (3)')
    truthy(l)
    local anna = find_line(res, 'Anna', l)
    contains(res.lines[anna], 'Approved')
    contains(res.lines[anna], 'required')
    eq('reviewer', res.items[anna].kind)
    local me = find_line(res, 'Me Myself')
    contains(res.lines[me], 'Waiting for author')
    contains(res.lines[me], 'you')
    contains(res.lines[find_line(res, 'Team')], 'group')
  end)

  it('renders merge readiness like the Azure overview', function()
    local res = do_render()
    local m = find_line(res, 'Merge readiness')
    truthy(m)
    -- reviewer policies feed the reviewers line, not the checks
    contains(res.lines[m + 1], 'A reviewer is waiting for the author')
    contains(res.lines[m + 1], '1 of 2 approvals')
    eq('summary', res.items[m + 1].kind)
    contains(res.lines[m + 2], 'No merge conflicts')
    contains(res.lines[m + 3], '3 of 4 checks passed')
    falsy(find_line(res, 'Minimum number of reviewers'))

    local p2 = vim.deepcopy(pr)
    p2.merge_status = 'conflicts'
    p2.reviewers = { { id = 'u9', name = 'Anna', vote = 10 }, { id = 'u8', name = 'Piotr', vote = 0, is_required = true } }
    p2.review_state = 'no_votes'
    local res2 = render.pr_detail(p2, {}, { now = NOW, icons = icons })
    check_result(res2)
    contains(res2.lines[find_line(res2, 'Waiting for reviewers to approve')], '1 approval - required: Piotr')
    truthy(find_line(res2, 'Merge conflicts'))
    falsy(find_line(res2, 'checks passed'), 'no checks line without checks')
  end)

  it('renders checks grouped into Required / Optional, like Azure', function()
    local res = do_render()
    local c = find_line(res, 'Checks (3/4)')
    truthy(c)
    eq('  Required', res.lines[c + 1])
    contains(res.lines[c + 2], 'Comments must be resolved')
    contains(res.lines[c + 2], 'Failed')
    contains(res.lines[c + 3], 'CHECK LINTING ISSUES')
    contains(res.lines[c + 3], 'CHECK LINTING ISSUES succeeded')
    contains(res.lines[c + 3], 'Q re-queue')
    eq('check', res.items[c + 3].kind)
    eq('ev-lint', res.items[c + 3].check.evaluation_id)
    eq(501, res.items[c + 3].check.build_id)
    falsy(res.lines[c + 2]:find('re-queue', 1, true), 'only build policies can be re-queued')
    eq('  Optional', res.lines[c + 4])
    -- a build policy without display name: pipeline name + "Build succeeded"
    contains(res.lines[c + 5], 'TRIVY SCAN')
    contains(res.lines[c + 5], 'Build succeeded')
    contains(res.lines[c + 6], 'ci/build')
    contains(res.lines[c + 6], 'Build ok')
    -- not applicable policies are dropped
    falsy(find_line(res, '#11'))
    local res2 = do_render { statuses = {}, policies = {} }
    falsy(find_line(res2, 'Checks'))
    local res3 = do_render { keymaps = { requeue = false } }
    falsy(find_line(res3, 're-queue'))
  end)

  it('greys out build checks waiting to be queued', function()
    local function group_of(res, needle)
      local l = find_line(res, needle)
      truthy(l)
      for _, h in ipairs(res.highlights) do
        if h[1] == l - 1 and res.lines[l]:sub(h[2] + 1, h[3] == -1 and #res.lines[l] or h[3]):find(needle, 1, true) then
          return h[4]
        end
      end
    end
    local function build(status, ctx)
      return {
        evaluationId = 'ev-' .. status,
        status = 'queued',
        context = ctx,
        configuration = { isBlocking = true, type = BUILD, settings = { buildDefinitionId = 7, displayName = status } },
      }
    end
    local res = do_render { policies = { build('MANUAL'), build('STARTED', { buildId = 9 }) } }
    eq('AzurePRMuted', group_of(res, 'MANUAL not run'))
    eq('AzurePRWaiting', group_of(res, 'STARTED queued'))
    contains(res.lines[find_line(res, 'MANUAL not run')], 'Q queue')
    contains(res.lines[find_line(res, 'STARTED queued')], 'Q re-queue')
  end)

  it('renders description split into lines', function()
    local res = do_render()
    local d = find_line(res, 'Description')
    eq('  Line one', res.lines[d + 1])
    eq('', res.lines[d + 2])
    eq('  - bullet', res.lines[d + 3])
    eq('  last', res.lines[d + 4])
    local p2 = vim.deepcopy(pr)
    p2.description = nil
    local res2 = render.pr_detail(p2, {}, { now = NOW, icons = icons })
    check_result(res2)
    truthy(find_line(res2, '(no description)'))
    truthy(find_line(res2, 'No comments yet'))
  end)

  it('renders threads with counts, locations and flat chronological replies', function()
    local res = do_render()
    truthy(find_line(res, 'Comments  2 active - 1/3 resolved - newest first'))
    local t1 = find_line(res, 'Active #1 - General')
    truthy(t1)
    eq('thread', res.items[t1].kind)
    eq(1, res.items[t1].thread.id)
    local t2 = find_line(res, 'Resolved #')
    contains(res.lines[t2], 'src/main.lua:42')
    falsy(res.lines[t2]:find('/src', 1, true))
    local t3 = find_line(res, 'Pending #')
    contains(res.lines[t3], 'lua/x.lua:5-8')
    -- newest threads first, by when they were started (replies do not move them):
    -- #3 and #2 (1d ago, higher id first), then #1 (2d ago, despite a reply 1h ago)
    truthy(t3 < t2 and t2 < t1)
    local old = do_render { comment_order = 'oldest' }
    truthy(find_line(old, 'Active #1 - General') < find_line(old, 'Pending #'))
    truthy(find_line(old, 'Comments  2 active - 1/3 resolved - oldest first'))

    local function indent(l)
      return #res.lines[l]:match '^| ( *)' -- inside the frame
    end
    local top = find_line(res, '> Anna', t1)
    local r1 = find_line(res, '> me', t1)
    local nested = find_line(res, 'Nested reply', t1) - 1
    local r2 = find_line(res, '> Bob', t1)
    eq('comment', res.items[top].kind)
    eq(10, res.items[top].comment.id)
    -- Azure DevOps threads are flat: every comment at the same indent, no reply icon
    eq(indent(top), indent(r1))
    eq(indent(top), indent(nested))
    eq(indent(top), indent(r2))
    contains(res.lines[nested], '> Anna')
    falsy(find_line(res, '\\ ', t1))
    -- chronological order (not by parent): top (2d), reply one (1d), reply two (2h), nested (1h)
    truthy(top < r1 and r1 < r2 and r2 < nested)
    -- consecutive comments are separated by a blank line
    eq('', vim.trim(res.lines[r1 - 1]:gsub('|', '')))
    -- content lines map to comment
    local second = find_line(res, 'second line', t1)
    eq(10, res.items[second].comment.id)
    eq(indent(top) + 2, indent(second))
    contains(res.lines[top], '2d ago')
    contains(res.lines[r1], '(you)')
    truthy(find_line(res, '(deleted)'))
  end)

  it('hides resolved threads when show_resolved = false', function()
    local res = do_render { show_resolved = false }
    falsy(find_line(res, 'Resolved #'))
    truthy(find_line(res, 'Pending #'))
    truthy(find_line(res, '1 resolved hidden'))
    truthy(find_line(res, 'Comments  2 active - 1/3 resolved'))
  end)

  it('folds threads', function()
    local res = do_render { folded = { [1] = true } }
    local t1 = find_line(res, 'Active #1 - General')
    contains(res.lines[t1], '(4 comments)')
    eq(t1 + 1, find_line(res, '+----', t1), 'folded thread is just top + bottom')
    truthy(res.items[t1].folded)
    falsy(find_line(res, 'Top level'))
    truthy(find_line(res, 'Fix this'))
  end)

  it('thread status highlights', function()
    local res = do_render()
    local t2 = find_line(res, 'Resolved #')
    local t1 = find_line(res, 'Active #')
    local groups = {}
    for _, h in ipairs(res.highlights) do
      if h[1] == t2 - 1 or h[1] == t1 - 1 then
        groups[h[4] .. (h[1] + 1)] = true
      end
    end
    truthy(groups['AzurePRThreadResolved' .. t2])
    truthy(groups['AzurePRThreadActive' .. t1])
    truthy(groups['AzurePRPath' .. t2])
  end)

  it('never emits newlines from any field', function()
    local nasty = mkpr(9, {
      title = 'a\nb',
      author = { name = 'x\ny' },
      source_branch = 's\r\n',
      url = 'u\n',
      reviewers = { { name = 'r\nr', vote = 5 } },
    })
    local th = { { id = 5, status = 'active', file_path = '/a\nb', line = 1, comments = { comment(1, 0, 'a\nb', 'x\r\ny\rz') } } }
    local res = render.pr_detail(nasty, th, { now = NOW, icons = icons })
    check_result(res)
    local res2 = render.pr_list({ { key = 'a\nb', label = 'a\nb', items = { nasty } } }, { now = NOW, icons = icons })
    check_result(res2)
  end)

  it('works with nerd icons and defaults', function()
    local res = render.pr_detail(pr, threads, {})
    check_result(res)
    local res2 = render.pr_list { { key = 'k', label = 'k', items = { pr } } }
    check_result(res2)
  end)
end)

describe('render (review fixes)', function()
  local pr = mkpr(7, { title = 'T' })

  it('latest_statuses keeps one status per context (iteration, then date, then id)', function()
    local list = {
      { id = 1, iterationId = 1, state = 'pending', context = { genre = 'ci', name = 'build' }, creationDate = '2024-01-01T10:00:00Z' },
      { id = 2, iterationId = 1, state = 'succeeded', context = { genre = 'ci', name = 'build' }, creationDate = '2024-01-01T10:05:00Z' },
      { id = 3, iterationId = 1, state = 'failed', context = { name = 'lint' } },
      { id = 4, iterationId = 2, state = 'pending', context = { name = 'lint' } },
    }
    local out = render.latest_statuses(list)
    eq(2, #out)
    eq(2, out[1].id)
    eq(4, out[2].id)
    local res = render.pr_detail(pr, {}, { now = NOW, icons = icons, statuses = list })
    check_result(res)
    truthy(find_line(res, 'Checks (1/2)'))
    contains(res.lines[find_line(res, 'ci/build')], 'Succeeded')
    contains(res.lines[find_line(res, 'lint')], 'Running')
    falsy(find_line(res, 'Failed'))
  end)

  it('threads loading / error states instead of "No comments yet"', function()
    local res = render.pr_detail(pr, {}, { now = NOW, icons = icons, threads_loading = true })
    truthy(find_line(res, 'Loading comments'))
    falsy(find_line(res, 'No comments yet'))
    res = render.pr_detail(pr, {}, { now = NOW, icons = icons, threads_error = 'HTTP 500' })
    contains(res.lines[find_line(res, 'Failed to load threads')], 'HTTP 500')
    contains(res.lines[find_line(res, 'Failed to load threads')], 'R to retry')
    falsy(find_line(res, 'No comments yet'))
  end)

  it('hints follow the keymap config', function()
    eq(
      { { 'gr', 'refresh' } },
      vim.tbl_filter(function(h)
        return h[2] == 'refresh'
      end, render.hints('list', { refresh = { 'gr', 'R' } }))
    )
    eq(
      {},
      vim.tbl_filter(function(h)
        return h[2] == 'vote'
      end, render.hints('detail', { vote = false }))
    )
    local res = render.pr_list({}, { icons = icons, hints = render.hints('list', { refresh = 'gr' }) })
    contains(res.lines[2], 'gr refresh')
    eq('Press gr to retry, x to close.', render.retry_hint { refresh = 'gr', close = { 'x', 'q' } })
    local d = render.pr_detail(pr, {}, { now = NOW, icons = icons, keymaps = { comment = 'C' } })
    contains(d.lines[find_line(d, 'No comments yet')], 'C to add one')
  end)

  it('header marks a truncated list', function()
    local res = render.pr_list({}, { icons = icons, total = 200, truncated = true })
    contains(res.lines[1], '(0/200+)')
    contains(res.lines[1], 'max_prs reached')
  end)
end)

describe('render.pr_detail thread frames', function()
  local frame = require 'azure_pr.ui.frame'
  local snippet = require 'azure_pr.snippet'
  local pr = mkpr(7)
  local long = string.rep('word ', 40)
  local file_thread = {
    id = 1,
    status = 'active',
    file_path = '/src/a.py',
    line = 42,
    end_line = 43,
    comments = { comment(10, 0, 'Anna', 'First line\n\nthird ' .. long, NOW - DAY), comment(11, 10, 'Bob', 'reply', NOW - 60) },
  }
  local rows = {
    { kind = ' ', old = 41, new = 41, text = 'ctx', focus = false },
    { kind = '-', old = 42, text = 'old', focus = false },
    { kind = '+', new = 42, text = 'new42', focus = true },
    { kind = ' ', old = 43, new = 43, text = 'ctx focus', focus = true },
  }
  local function render_one(t, o)
    local res = render.pr_detail(pr, { t }, vim.tbl_extend('force', { now = NOW, icons = icons, snippets = { [t.id] = rows } }, o or {}))
    check_result(res)
    return res
  end
  local function hl_on(res, lnum, group)
    for _, h in ipairs(res.highlights) do
      if h[1] == lnum - 1 and h[4] == group then
        return h
      end
    end
  end
  local function frame_range(res)
    local top = find_line(res, '+- ')
    local bot = find_line(res, '+----', top + 1)
    return top, bot
  end

  it('keeps every frame line at the requested display width', function()
    for _, w in ipairs { 60, 40 } do
      local res = render_one(file_thread, { width = w })
      local top, bot = frame_range(res)
      truthy(bot > top + 3)
      for l = top, bot do
        eq(w, vim.fn.strdisplaywidth(res.lines[l]), 'line ' .. l .. ': ' .. res.lines[l])
      end
    end
    -- nerd icons too
    local nerd = hl.icons(true)
    local res = render_one(file_thread, { width = 50, icons = nerd })
    for l = 2, #res.lines do
      if res.lines[l]:find(nerd.box_v, 1, true) or res.lines[l]:find(nerd.box_tl, 1, true) then
        eq(50, vim.fn.strdisplaywidth(res.lines[l]))
      end
    end
  end)

  it('cuts a too-long path from the left so the file name stays visible', function()
    local t = vim.tbl_extend('force', file_thread, { file_path = '/' .. string.rep('deep/', 20) .. 'pkg/module.py' })
    for _, folded in ipairs { false, true } do
      local res = render_one(t, { width = 70, folded = folded and { [1] = true } or nil })
      local top = frame_range(res)
      eq(70, vim.fn.strdisplaywidth(res.lines[top]))
      local h = hl_on(res, top, 'AzurePRPath')
      truthy(h)
      local shown = res.lines[top]:sub(h[2] + 1, h[3])
      eq('…', shown:sub(1, #'…'))
      eq('module.py:42-43', shown:sub(-#'module.py:42-43'))
      if folded then
        contains(res.lines[top], '(2 comments)')
      end
    end
  end)

  it('shows the path with AzurePRPath and highlights code and body', function()
    local res = render_one(file_thread, { width = 60 })
    local top, bot = frame_range(res)
    contains(res.lines[top], 'src/a.py:42-43')
    local h = hl_on(res, top, 'AzurePRPath')
    truthy(h)
    eq('src/a.py:42-43', res.lines[top]:sub(h[2] + 1, h[3]))
    truthy(hl_on(res, top, 'AzurePRBorder'))
    local add = find_line(res, '+new42')
    truthy(hl_on(res, add, 'AzurePRCodeAdd'))
    truthy(hl_on(res, add, 'AzurePRCodeFocus'))
    contains(res.lines[add], '  42 +new42')
    local del = find_line(res, '-old')
    truthy(hl_on(res, del, 'AzurePRCodeDel'))
    falsy(hl_on(res, del, 'AzurePRCodeFocus'))
    contains(res.lines[del], '  42 -old')
    local ctx = find_line(res, 'ctx focus')
    truthy(hl_on(res, ctx, 'AzurePRCodeFocus'))
    truthy(hl_on(res, ctx, 'AzurePRCodeBg'))
    -- the code background starts right after "| " and covers line number + text
    eq(2, hl_on(res, add, 'AzurePRCodeBg')[2])
    local ranges = 0
    for _, h in ipairs(res.highlights) do
      if h[1] == add - 1 and h[4] == 'AzurePRCodeBg' and h[2] <= 2 then
        ranges = ranges + 1
      end
    end
    truthy(ranges >= 1)
    truthy(hl_on(res, add, 'AzurePRLineNr'))
    local body = find_line(res, 'First line')
    truthy(hl_on(res, body, 'AzurePRCommentBody'))
    truthy(bot)
  end)

  it('wraps long comment bodies and keeps empty paragraphs as empty rows', function()
    local t = { id = 2, status = 'active', comments = { comment(1, 0, 'Anna', 'a\n\n' .. string.rep('word ', 40), NOW) } }
    local res = render_one(t, { width = 40 })
    local top, bot = frame_range(res)
    truthy(bot - top > 6)
    for l = top, bot do
      eq(40, vim.fn.strdisplaywidth(res.lines[l]))
    end
    local a = find_line(res, '|   a')
    eq(string.rep(' ', 36), res.lines[a + 1]:sub(3, -3), 'empty paragraph row')
  end)

  it('shows loading / unavailable placeholders and omits code for general threads', function()
    local res = render_one(file_thread, { width = 60, snippets = { [1] = 'unavailable' } })
    truthy(find_line(res, '(code unavailable)'))
    res = render_one(file_thread, { width = 60, snippets = { [1] = 'loading' } })
    truthy(find_line(res, 'Loading code…'))
    local gen = { id = 3, status = 'active', comments = { comment(1, 0, 'Anna', 'hi', NOW) } }
    res = render_one(gen, { width = 60 })
    contains(res.lines[find_line(res, '+- ')], 'General')
    falsy(find_line(res, '+new42'))
    falsy(find_line(res, 'ctx', 1))
  end)

  it('folds to exactly top + bottom with the comment count', function()
    local res = render_one(file_thread, { width = 60, folded = { [1] = true } })
    local top, bot = frame_range(res)
    eq(top + 1, bot)
    contains(res.lines[top], '(2 comments)')
    eq(60, vim.fn.strdisplaywidth(res.lines[top]))
    eq('thread', res.items[top].kind)
  end)

  it('maps frame lines to the thread and comment lines to their comment', function()
    local res = render_one(file_thread, { width = 60 })
    local top, bot = frame_range(res)
    eq('thread', res.items[top].kind)
    eq('thread', res.items[find_line(res, '+new42')].kind)
    eq('thread', res.items[bot].kind)
    eq(10, res.items[find_line(res, 'First line')].comment.id)
    eq('comment', res.items[find_line(res, 'First line')].kind)
    eq(11, res.items[find_line(res, 'reply', top)].comment.id)
    eq(11, res.items[find_line(res, 'Bob', top)].comment.id)
  end)

  it('works with rows built by snippet.build', function()
    local r = snippet.build({ line = 2, end_line = 2 }, { 'a', 'b', 'c' }, {})
    local res = render_one(file_thread, { width = 50, snippets = { [1] = r } })
    truthy(find_line(res, 'b'))
  end)

  it('thread_lines returns comments without frame characters', function()
    local res = render.thread_lines(file_thread, { width = 50, icons = icons, now = NOW })
    check_result(res)
    truthy(#res.lines > 3)
    for i, l in ipairs(res.lines) do
      falsy(l:find('|', 1, true), l)
      falsy(l:find('+-', 1, true), l)
      truthy(vim.fn.strdisplaywidth(l) <= 50, 'line ' .. i)
    end
    eq(10, res.items[1].comment.id)
    truthy(find_line(res, 'Bob'))
  end)
end)
