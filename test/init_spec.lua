--- Test specs for lua/browser/init.lua (high-level browser API).
--- Covers open_html(), open_file(), buffer-local keymaps, window options.
local h = require('test.helpers')
local helpers = h.helpers
local eq = helpers.eq
local exec_lua = helpers.exec_lua

local WIDTH = 80

--- Open HTML with default opts in the current nvim instance.
---@param html string
---@param opts? table  forwarded to open_html
---@return integer bufnr
local function open_html(html, opts)
  opts = opts or {}
  return exec_lua(
    function(s, w, o)
      return require('browser').open_html(s, vim.tbl_extend('force', { width = w }, o))
    end,
    html,
    WIDTH,
    opts
  )
end

describe('browser (high-level API)', function()
  before_each(function()
    helpers.clear()
    local cwd = helpers.exec_lua(function() return vim.fn.getcwd() end)
    helpers.exec_lua(function(c) vim.opt.rtp:append(c) end, cwd)
  end)

  -- 1. open_html creates buffer with buftype=nofile
  it('open_html creates buffer with buftype=nofile', function()
    local bufnr = open_html('<p>hi</p>')
    local buftype = exec_lua(
      function(b) return vim.api.nvim_get_option_value('buftype', { buf = b }) end,
      bufnr
    )
    eq('nofile', buftype)
  end)

  -- 2. open_html sets filetype to 'browser'
  it('open_html sets filetype to "browser"', function()
    local bufnr = open_html('<p>hi</p>')
    local ft = exec_lua(
      function(b) return vim.api.nvim_get_option_value('filetype', { buf = b }) end,
      bufnr
    )
    eq('browser', ft)
  end)

  -- 3. open_html sets buffer name from opts.title
  it('open_html sets buffer name from opts.title', function()
    open_html('<p>hi</p>', { title = 'MyTitle' })
    local name = exec_lua(function() return vim.api.nvim_buf_get_name(0) end)
    -- nvim_buf_set_name may resolve the relative path to include cwd; the
    -- important thing is that the title is used as the buffer name suffix.
    helpers.matches('MyTitle$', name)
  end)

  -- 4. open_html sets buffer non-modifiable after render
  it('open_html sets buffer to non-modifiable after render', function()
    local bufnr = open_html('<p>hi</p>')
    local modifiable = exec_lua(
      function(b) return vim.api.nvim_get_option_value('modifiable', { buf = b }) end,
      bufnr
    )
    eq(false, modifiable)
  end)

  -- 5. open_html sets buffer-local keymaps: q, Tab, S-Tab, CR
  it('open_html sets buffer-local keymaps q, Tab, S-Tab, CR', function()
    local bufnr = open_html('<p>hi</p>')
    local lhs = exec_lua(function(b)
      local s = {}
      for _, km in ipairs(vim.api.nvim_buf_get_keymap(b, 'n')) do
        s[km.lhs] = true
      end
      return s
    end, bufnr)
    eq(true, lhs['q'])
    eq(true, lhs['<Tab>'])
    eq(true, lhs['<S-Tab>'])
    eq(true, lhs['<CR>'])
  end)

  -- 6. open_html with opts.bufnr reuses existing buffer
  it('open_html with opts.bufnr reuses existing buffer', function()
    local existing = exec_lua(function() return vim.api.nvim_create_buf(false, true) end)
    local returned = exec_lua(
      function(b, w) return require('browser').open_html('<p>hi</p>', { bufnr = b, width = w }) end,
      existing,
      WIDTH
    )
    eq(existing, returned)
    local lines = helpers.api.nvim_buf_get_lines(returned, 0, -1, false)
    h.assert_text(lines, 'hi')
  end)

  -- 7. open_html sets wrap, conceallevel, linebreak window options
  it('open_html sets wrap, conceallevel, linebreak on the window', function()
    open_html('<p>hi</p>')
    local winopts = exec_lua(
      function()
        return {
          wrap = vim.wo.wrap,
          conceallevel = vim.wo.conceallevel,
          linebreak = vim.wo.linebreak,
        }
      end
    )
    eq(true, winopts.wrap)
    eq(2, winopts.conceallevel)
    eq(true, winopts.linebreak)
  end)

  -- 8. open_file reads and renders a real file
  it('open_file reads and renders test/sample.html', function()
    local bufnr = exec_lua(
      function(w) return require('browser').open_file('test/sample.html', { width = w }) end,
      WIDTH
    )
    local lines = helpers.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    h.assert_line(lines, 'browser.nvim')
  end)

  -- 9. open_file with nonexistent path does not crash
  it('open_file with nonexistent path does not crash (no buffer created)', function()
    local counts = exec_lua(function()
      local browser = require('browser')
      local before = #vim.api.nvim_list_bufs()
      browser.open_file('/nonexistent/path/does/not/exist.html')
      local after = #vim.api.nvim_list_bufs()
      return { before, after }
    end)
    eq(counts[1], counts[2])
  end)

  -- 10. Buffer-local keymap q triggers bwipeout
  it('buffer-local keymap q triggers bwipeout', function()
    local bufnr = open_html('<p>hi</p>')
    eq(true, helpers.api.nvim_buf_is_valid(bufnr))
    helpers.feed('q')
    eq(false, helpers.api.nvim_buf_is_valid(bufnr))
  end)

  -- 11. Tab keymap invokes render.next_link
  it('Tab keymap invokes render.next_link', function()
    open_html('<p><a href="https://a.com">A</a></p>')

    -- Verify keymap rhs references render.next_link
    local tab_rhs = exec_lua(function()
      for _, km in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
        if km.lhs == '<Tab>' then return km.rhs end
      end
    end)
    helpers.matches('next_link', tab_rhs)

    -- Verify Tab actually moves the cursor to the registered link
    local link_row = exec_lua(function()
      local links = require('browser.render').get_links()
      local ns = vim.api.nvim_create_namespace('browser_link')
      local pos = vim.api.nvim_buf_get_extmark_by_id(0, ns, links[1].mark_id, {})
      return pos[1]
    end)
    helpers.feed('<Tab>')
    local post_row = exec_lua(function() return vim.api.nvim_win_get_cursor(0)[1] end)
    eq(link_row + 1, post_row) -- cursor at link row (1-indexed)
  end)

  -- 12. CR keymap invokes render.follow_link
  it('CR keymap invokes render.follow_link', function()
    open_html('<p><a href="https://a.com">A</a></p>')
    local cr_rhs = exec_lua(function()
      for _, km in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
        if km.lhs == '<CR>' then return km.rhs end
      end
    end)
    helpers.matches('follow_link', cr_rhs)
  end)
end)
