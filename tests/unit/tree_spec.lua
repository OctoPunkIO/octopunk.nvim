local assert = require('helpers.assert')
local Icons  = require('octopunk.icons')
local Tree   = require('octopunk.tree')

describe('octopunk.tree render (pure)', function()
  before_each(function()
    Icons._reset()
    Icons.set_mode(false)  -- text mode for predictable strings
  end)

  it('returns a single (empty) line when nodes is empty', function()
    local lines, l2n, ranges = Tree.render({})
    assert.eq(lines, { '(empty)' })
    assert.eq(l2n, {})
    assert.eq(ranges, {})
  end)

  it('renders a single flat node without indent or icon', function()
    local lines, _, ranges = Tree.render({ { label = 'one' } })
    assert.eq(lines, { 'one' })
    assert.eq(ranges, {}, 'leaf node has no fold range')
  end)

  it('indents children two spaces per depth level', function()
    local lines = Tree.render({
      {
        label = 'A', children = {
          { label = 'B', children = {
            { label = 'C' },
          } },
        },
      },
    })
    assert.eq(lines, { 'A', '  B', '    C' })
  end)

  it('emits one fold range per parent covering parent through last descendant', function()
    local _, _, ranges = Tree.render({
      {
        label = 'A', children = {
          { label = 'B' }, { label = 'C' }, { label = 'D' },
        },
      },
    })
    assert.eq(#ranges, 1)
    assert.eq(ranges[1], { parent = 1, last = 4 })
  end)

  it('emits a range per nested parent', function()
    local _, _, ranges = Tree.render({
      {
        label = 'A', children = {
          { label = 'B', children = { { label = 'C' } } },
          { label = 'D' },
        },
      },
    })
    -- Inner parent (B at line 2, child C at line 3) registers first; outer
    -- (A at line 1, last descendant D at line 4) registers after recursion.
    assert.eq(#ranges, 2)
    assert.eq(ranges[1], { parent = 2, last = 3 })
    assert.eq(ranges[2], { parent = 1, last = 4 })
  end)

  it('prefixes the label with the icon glyph and a space', function()
    local lines = Tree.render({ { label = 'Labels', icon = 'labels' } })
    -- Section icon fallbacks are a single `>` so children render with
    -- visible indentation in text mode without parents being wider than
    -- the leaf rows.
    assert.eq(lines[1], '> Labels')
  end)

  it('line_to_node maps each rendered line back to its source node', function()
    local n = {
      { label = 'A', children = {
        { label = 'B' }, { label = 'C' },
      } },
    }
    local _, l2n = Tree.render(n)
    assert.eq(l2n[1], n[1])
    assert.eq(l2n[2], n[1].children[1])
    assert.eq(l2n[3], n[1].children[2])
  end)

  it('translates node hl_ranges to absolute extmark coords', function()
    -- A child node at depth 1 sits behind a 2-byte indent ('  '); a
    -- node-relative range { 0, 3 } therefore lands at absolute cols 2..5.
    local _, _, _, extmarks = Tree.render({
      { label = 'Parent', children = {
        { label = 'XYZ', hl_ranges = {
          { start = 0, ['end'] = 3, hl = 'TestHL' },
        } },
      } },
    })
    assert.eq(#extmarks, 1)
    local em = extmarks[1]
    assert.eq(em.lnum, 2)        -- 1-indexed: parent is line 1, child is 2
    assert.eq(em.col_start, 2)   -- 2-byte indent
    assert.eq(em.col_end, 5)     -- 2 + 3
    assert.eq(em.hl, 'TestHL')
  end)

  it('icon prefix bytes shift hl_range offsets', function()
    -- Top-level node with an icon; in text-mode the section icon
    -- fallback is `>` (1 byte) followed by a space (1 byte), so the
    -- label content starts at column 2.
    local _, _, _, extmarks = Tree.render({
      { label = 'A', icon = 'labels', hl_ranges = {
        { start = 0, ['end'] = 1, hl = 'X' },
      } },
    })
    assert.eq(#extmarks, 1)
    assert.eq(extmarks[1].col_start, 2)
    assert.eq(extmarks[1].col_end, 3)
  end)
end)
