local assert  = require('helpers.assert')
local DP      = require('octopunk.review.diff_parse')
local Threads = require('octopunk.review.threads')

local function diff(text)
  return DP.parse(text)
end

describe('octopunk.review.threads', function()
  describe('commented_content_lines', function()
    it('returns the last RIGHT line for a single-line comment on an addition', function()
      local hunk = table.concat({
        '@@ -10,2 +10,3 @@',
        ' alpha',
        ' beta',
        '+gamma',
      }, '\n')
      local out = Threads.commented_content_lines(hunk, 12, 12, 'RIGHT')
      assert.eq(#out, 1)
      assert.eq(out[1], 'gamma')
    end)

    -- GitHub's diff_hunk is TRUNCATED at the commented line (the hunk
    -- never includes context past the comment's anchor), so "last N
    -- lines" reliably yields the commented content.
    it('returns the last LEFT line for a deletion comment', function()
      local hunk = table.concat({
        '@@ -1,3 +1,2 @@',
        ' a',
        '-b',
      }, '\n')
      local out = Threads.commented_content_lines(hunk, 2, 2, 'LEFT')
      assert.eq(#out, 1)
      assert.eq(out[1], 'b')
    end)

    it('extracts multiple lines for a multi-line comment', function()
      local hunk = table.concat({
        '@@ -1,3 +1,5 @@',
        ' a',
        '+x',
        '+y',
        '+z',
      }, '\n')
      -- start_line=2, line=4 -> 3 lines, taken from the END of the hunk
      local out = Threads.commented_content_lines(hunk, 2, 4, 'RIGHT')
      assert.eq(#out, 3)
      assert.eq(out[1], 'x')
      assert.eq(out[2], 'y')
      assert.eq(out[3], 'z')
    end)
  end)

  describe('find_anchor', function()
    it('matches a single-line target on RIGHT side', function()
      local lines = diff(table.concat({
        '@@ -1,3 +1,4 @@',
        ' alpha',
        ' beta',
        '+gamma',
        ' delta',
      }, '\n'))
      local idx = Threads.find_anchor(lines, { 'gamma' }, 'RIGHT', 3)
      assert.eq(idx ~= nil, true)
      assert.eq(lines[idx].kind, 'add')
      assert.eq(lines[idx].new_line, 3)
    end)

    it('rejects matches outside the distance threshold', function()
      -- target line is 50; we have a single match at new_line=3.
      -- |50 - 3| = 47 > 10, so reject.
      local lines = diff('@@ -1,1 +1,3 @@\n a\n+gamma\n b\n')
      local idx = Threads.find_anchor(lines, { 'gamma' }, 'RIGHT', 50)
      assert.eq(idx, nil)
    end)

    it('picks the closest match when multiple candidates exist', function()
      -- Two `gamma` lines at new_line 3 and new_line 12. original=10.
      -- |3-10|=7 within threshold; |12-10|=2 within threshold and closer.
      local lines = diff(table.concat({
        '@@ -1,8 +1,12 @@',
        ' a',
        ' b',
        '+gamma',
        ' c',
        ' d',
        ' e',
        ' f',
        ' g',
        ' h',
        ' i',
        ' j',
        '+gamma',
      }, '\n'))
      local idx = Threads.find_anchor(lines, { 'gamma' }, 'RIGHT', 10)
      assert.eq(lines[idx].new_line, 12)
    end)

    it('matches multi-line targets in order', function()
      local lines = diff(table.concat({
        '@@ -1,3 +1,5 @@',
        ' a',
        '+x',
        '+y',
        '+z',
        ' b',
      }, '\n'))
      -- Targets: x,y,z. Anchor is the LAST target, which sits at new_line=4.
      local idx = Threads.find_anchor(lines, { 'x', 'y', 'z' }, 'RIGHT', 4)
      assert.eq(lines[idx].kind, 'add')
      assert.eq(lines[idx].content, 'z')
      assert.eq(lines[idx].new_line, 4)
    end)
  end)

  describe('anchor', function()
    it('uses tier-1 (recorded original_line) when viewing the original commit', function()
      local lines = diff(table.concat({
        '@@ -1,3 +1,4 @@',
        ' a',
        ' b',
        '+gamma',
        ' c',
      }, '\n'))
      local thread = {
        diff_hunk = '@@ -1,3 +1,4 @@\n a\n b\n+gamma\n c',
        side = 'RIGHT',
        line = 3, original_line = 3,
        original_commit_id = 'sha-x',
      }
      local out = Threads.anchor(thread, lines, 'sha-x')
      assert.eq(out.kind, 'anchored')
      assert.eq(out.line, 3)
      assert.eq(out.side, 'RIGHT')
    end)

    it('falls back to tier-2 content match when commits differ', function()
      local lines = diff(table.concat({
        '@@ -1,3 +1,4 @@',
        ' a',
        ' b',
        '+gamma',
        ' c',
      }, '\n'))
      local thread = {
        diff_hunk = '@@ -10,2 +10,3 @@\n alpha\n+gamma',
        side = 'RIGHT',
        line = nil, original_line = 11,
        original_commit_id = 'sha-old',
      }
      -- viewing_commit = sha-new (different) -> tier-2.
      local out = Threads.anchor(thread, lines, 'sha-new')
      assert.eq(out.kind, 'anchored')
      assert.eq(out.line, 3)   -- gamma sits at new_line 3 in the parsed diff
    end)

    it('returns outdated when content cannot be found', function()
      local lines = diff('@@ -1,1 +1,1 @@\n-a\n+A')
      local thread = {
        diff_hunk = '@@ -1,1 +1,2 @@\n a\n+gamma',
        side = 'RIGHT',
        line = nil, original_line = 2,
        original_commit_id = 'sha-old',
      }
      local out = Threads.anchor(thread, lines, 'sha-new')
      assert.eq(out.kind, 'outdated')
    end)

    it('returns outdated when the recorded line is not in the viewed commit (tier-1)', function()
      -- thread.original_commit_id matches, but original_line=99 doesn't
      -- appear in the parsed diff.
      local lines = diff('@@ -1,1 +1,1 @@\n-a\n+A')
      local thread = {
        diff_hunk = '@@ -99,1 +99,1 @@\n+something',
        side = 'RIGHT',
        line = 99, original_line = 99,
        original_commit_id = 'sha-x',
      }
      local out = Threads.anchor(thread, lines, 'sha-x')
      assert.eq(out.kind, 'outdated')
    end)
  end)
end)
