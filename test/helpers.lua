--- Test helpers for browser.nvim
--- Wraps nvim-test.helpers with browser-specific convenience functions.
local helpers = require('nvim-test.helpers')
local exec_lua = helpers.exec_lua
local eq = helpers.eq

local M = {
  helpers = helpers,
  exec_lua = exec_lua,
  eq = eq,
  matches = helpers.matches,
  feed = helpers.feed,
}

--- Assert that two values are not equal.
--- Custom implementation that avoids the luassert `assert.are_not.same` modifier bug,
--- where capturing it as a function reference loses the `not` modifier.
---@param expected any
---@param actual any
function M.neq(expected, actual)
  if expected == actual then
    error(
      string.format(
        'Expected objects to not be equal.\nExpected: %s\nActual: %s',
        tostring(expected),
        tostring(actual)
      )
    )
  end
end

--- Render HTML in a fresh buffer and return {bufnr, lines, style_marks, link_marks}.
---@param html string
---@param opts? {width?: integer}
---@return table {bufnr: integer, lines: string[], style_marks: table[], link_marks: table[], links: table[]}
function M.render(html, opts)
  opts = opts or {}
  local width = opts.width or 80

  local bufnr = exec_lua(function(h, w)
    local buf = require('browser').open_html(h, { width = w })
    return buf
  end, html, width)

  local lines = helpers.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  local style_ns = exec_lua(function() return vim.api.nvim_create_namespace('browser_style') end)
  local link_ns = exec_lua(function() return vim.api.nvim_create_namespace('browser_link') end)

  local style_marks = exec_lua(
    function(b, ns) return vim.api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true }) end,
    bufnr,
    style_ns
  )

  local link_marks = exec_lua(
    function(b, ns) return vim.api.nvim_buf_get_extmarks(b, ns, 0, -1, { details = true }) end,
    bufnr,
    link_ns
  )

  local render_links = exec_lua(function() return require('browser.render').get_links() end)

  return {
    bufnr = bufnr,
    lines = lines,
    style_marks = style_marks,
    link_marks = link_marks,
    links = render_links,
  }
end

--- Find a line containing the given text, or nil.
---@param lines string[]
---@param text string
---@return integer|nil 0-based line index
function M.find_line(lines, text)
  for i, line in ipairs(lines) do
    if line:find(text, 1, true) then return i - 1 end
  end
  return nil
end

--- Assert that a line exists containing the text.
---@param lines string[]
---@param text string
function M.assert_line(lines, text)
  local idx = M.find_line(lines, text)
  if not idx then
    error('Expected line containing "' .. text .. '" not found in:\n' .. table.concat(lines, '\n'))
  end
end

--- Assert that an extmark with a specific hl_group exists.
---@param marks table[] extmarks with details
---@param hl_group string
function M.assert_hl(marks, hl_group)
  for _, m in ipairs(marks) do
    local details = m.details or m[4]
    if type(details) == 'table' and details.hl_group == hl_group then return end
  end
  error('Expected extmark with hl_group="' .. hl_group .. '" not found')
end

--- Assert that a link with the given URL was registered.
---@param render_links table[]
---@param url string
function M.assert_link(render_links, url)
  for _, lnk in ipairs(render_links) do
    if lnk.url == url then return end
  end
  local urls = {}
  for _, lnk in ipairs(render_links) do
    urls[#urls + 1] = lnk.url
  end
  error('Expected link "' .. url .. '" not found. Found: ' .. table.concat(urls, ', '))
end

--- Assert buffer has exactly N lines (or between min/max).
---@param lines string[]
---@param count_or_min integer
---@param max? integer
function M.assert_line_count(lines, count_or_min, max)
  local n = #lines
  if max then
    if n < count_or_min or n > max then
      error('Expected ' .. count_or_min .. '-' .. max .. ' lines, got ' .. n)
    end
  else
    if n ~= count_or_min then
      error(
        'Expected ' .. count_or_min .. ' lines, got ' .. n .. ':\n' .. table.concat(lines, '\n')
      )
    end
  end
end

--- Get the concatenated buffer text as a single string.
---@param lines string[]
---@return string
function M.join(lines) return table.concat(lines, '\n') end

--- Assert text appears in the concatenated buffer output.
---@param lines string[]
---@param text string
function M.assert_text(lines, text)
  local joined = M.join(lines)
  if not joined:find(text, 1, true) then
    error('Expected text "' .. text .. '" not found in buffer:\n' .. joined)
  end
end

return M
