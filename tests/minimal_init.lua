local plugin_root = vim.fn.fnamemodify(
  vim.fn.resolve(debug.getinfo(1, 'S').source:sub(2)),
  ':p:h:h'
)
vim.opt.runtimepath:prepend(plugin_root)
vim.opt.runtimepath:prepend(plugin_root .. '/tests')
package.path = table.concat({
  plugin_root .. '/lua/?.lua',
  plugin_root .. '/lua/?/init.lua',
  plugin_root .. '/tests/?.lua',
  plugin_root .. '/tests/?/init.lua',
  package.path,
}, ';')
_G.octopunk_plugin_root = plugin_root
