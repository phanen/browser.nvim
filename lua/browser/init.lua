--- browser.nvim: HTML browser inside Neovim
--- Inspired by Emacs eww/shr, ELinks, and qutebrowser.
--- Architecture: gumbo (HTML5 parse) -> DOM tree -> recursive render -> buffer + extmark
local M = {}

local render = require('browser.render')

--- Open a browser buffer and render the given HTML string.
---@param html string
---@param opts? {bufnr?: integer, winid?: integer, width?: integer, title?: string, base_url?: string}
---@return integer bufnr
function M.open_html(html, opts)
  opts = opts or {}
  local width = opts.width or vim.o.columns
  local title = opts.title or '[browser]'

  local bufnr = opts.bufnr or vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_option(bufnr, 'buftype', 'nofile')
  vim.api.nvim_buf_set_option(bufnr, 'bufhidden', 'wipe')
  vim.api.nvim_buf_set_option(bufnr, 'swapfile', false)
  vim.api.nvim_buf_set_option(bufnr, 'filetype', 'browser')
  vim.api.nvim_buf_set_name(bufnr, title)

  local winid
  if opts.winid and vim.api.nvim_win_is_valid(opts.winid) then
    winid = opts.winid
    vim.api.nvim_win_set_buf(winid, bufnr)
  else
    winid = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(winid, bufnr)
  end

  vim.api.nvim_set_option_value('wrap', true, { win = winid })
  vim.api.nvim_set_option_value('conceallevel', 2, { win = winid })
  vim.api.nvim_set_option_value('concealcursor', 'nc', { win = winid })
  vim.api.nvim_set_option_value('linebreak', true, { win = winid })

  render.render_html(html, bufnr, width, opts.base_url)

  vim.api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  vim.api.nvim_buf_set_keymap(
    bufnr,
    'n',
    'q',
    '<Cmd>bwipeout<CR>',
    { noremap = true, silent = true }
  )
  vim.api.nvim_buf_set_keymap(
    bufnr,
    'n',
    '<Tab>',
    '<Cmd>lua require("browser.render").next_link()<CR>',
    { noremap = true, silent = true }
  )
  vim.api.nvim_buf_set_keymap(
    bufnr,
    'n',
    '<S-Tab>',
    '<Cmd>lua require("browser.render").prev_link()<CR>',
    { noremap = true, silent = true }
  )
  vim.api.nvim_buf_set_keymap(
    bufnr,
    'n',
    '<CR>',
    '<Cmd>lua require("browser.render").follow_link()<CR>',
    { noremap = true, silent = true }
  )

  return bufnr
end

--- Open a browser buffer and render HTML from a file path.
---@param path string
---@param opts? {bufnr?: integer, winid?: integer, width?: integer}
function M.open_file(path, opts)
  opts = opts or {}
  local f = io.open(path, 'r')
  if not f then
    vim.notify('browser: cannot open ' .. path, vim.log.levels.ERROR)
    return
  end
  local html = f:read('*a')
  f:close()
  opts.title = opts.title or path
  return M.open_html(html, opts)
end

--- Render HTML string into a new scratch buffer (convenience wrapper).
---@param html string
function M.render_scratch(html)
  vim.cmd('new')
  return M.open_html(html, { winid = vim.api.nvim_get_current_win() })
end

return M
