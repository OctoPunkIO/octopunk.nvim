local assert = require('helpers.assert')
local DP     = require('octopunk.review.diff_parse')

describe('octopunk.review.diff_parse', function()
  it('parses a simple add/del hunk', function()
    local text = table.concat({
      '@@ -1,3 +1,3 @@',
      ' a',
      '-b',
      '+B',
      ' c',
    }, '\n')
    local lines, hunks = DP.parse(text)
    assert.eq(#hunks, 1)
    assert.eq(hunks[1].old_start, 1)
    assert.eq(hunks[1].new_start, 1)
    -- 1: header, 2..5: content
    assert.eq(lines[1].kind, 'header')
    assert.eq(lines[2].kind, 'context')
    assert.eq(lines[2].old_line, 1); assert.eq(lines[2].new_line, 1)
    assert.eq(lines[3].kind, 'del');     assert.eq(lines[3].old_line, 2)
    assert.eq(lines[4].kind, 'add');     assert.eq(lines[4].new_line, 2)
    assert.eq(lines[5].kind, 'context'); assert.eq(lines[5].old_line, 3)
    assert.eq(lines[5].new_line, 3)
  end)

  it('handles single-line count omission in headers', function()
    local lines, hunks = DP.parse('@@ -10 +10 @@\n a')
    assert.eq(hunks[1].old_count, 1)
    assert.eq(hunks[1].new_count, 1)
    assert.eq(lines[2].old_line, 10)
    assert.eq(lines[2].new_line, 10)
  end)

  it('treats ---/+++/diff/index/\\ lines as meta', function()
    local lines = DP.parse(table.concat({
      'diff --git a/x b/x',
      'index abc..def 100644',
      '--- a/x',
      '+++ b/x',
      '@@ -1 +1 @@',
      '-old',
      '+new',
      '\\ No newline at end of file',
    }, '\n'))
    -- 4 meta + 1 header + 2 content + 1 meta
    assert.eq(lines[1].kind, 'meta')
    assert.eq(lines[2].kind, 'meta')
    assert.eq(lines[3].kind, 'meta')
    assert.eq(lines[4].kind, 'meta')
    assert.eq(lines[5].kind, 'header')
    assert.eq(lines[6].kind, 'del')
    assert.eq(lines[7].kind, 'add')
    assert.eq(lines[8].kind, 'meta')
  end)

  it('numbering jumps correctly across multiple hunks', function()
    local lines = DP.parse(table.concat({
      '@@ -1,1 +1,1 @@',
      '-a',
      '+A',
      '@@ -10,1 +10,1 @@',
      '-z',
      '+Z',
    }, '\n'))
    -- second hunk: starts at 10
    assert.eq(lines[5].old_line, 10)
    assert.eq(lines[6].new_line, 10)
  end)
end)
