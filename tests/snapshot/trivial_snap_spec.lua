local assert = require('helpers.assert')
local snapshot = require('helpers.snapshot')

describe('snapshot harness self-test', function()
  it('matches the trivial fixture from a scratch buffer', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      'octopunk snapshot harness self-test',
      'line two',
      'line three',
    })
    snapshot.assert_buffer(buf, 'trivial.txt')
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('detects a mismatch', function()
    assert.error_matches(function()
      snapshot.assert_lines({ 'wrong' }, 'trivial.txt')
    end, 'snapshot mismatch')
  end)
end)
