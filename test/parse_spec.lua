--- Test specs for lua/browser/parse.lua (fallback HTML parser).
--- Exercises parse.parse_into() directly, then asserts on the rendered buffer.
local h = require('test.helpers')
local helpers = h.helpers
local eq = helpers.eq
local exec_lua = helpers.exec_lua

local WIDTH = 80

--- Run the fallback parser on a fresh buffer and collect assertions.
---@param html string
---@return {bufnr: integer, lines: string[], links: table[]}
local function parse(html)
  return exec_lua(function(s, w)
    local buf = vim.api.nvim_create_buf(false, true)
    require('browser.parse').parse_into(s, buf, w)
    return {
      bufnr = buf,
      lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
      links = require('browser.render').get_links(),
    }
  end, html, WIDTH)
end

describe('browser.parse (fallback HTML parser)', function()
  before_each(function()
    helpers.clear()
    local cwd = helpers.exec_lua(function() return vim.fn.getcwd() end)
    helpers.exec_lua(function(c) vim.opt.rtp:append(c) end, cwd)
  end)

  -- 1. Basic parsing: simple HTML with tags produces renderable output
  it('renders simple HTML with tags into buffer', function()
    local r = parse('<p>hello world</p>')
    h.assert_text(r.lines, 'hello world')
  end)

  -- 2. Entity decoding: named entities
  it('decodes named HTML entities (&amp; &lt; &gt; &quot; &#39; &apos; &nbsp;)', function()
    local r = parse('<p>a&amp;b&lt;c&gt;d&quot;e&#39;f&apos;g&nbsp;h</p>')
    h.assert_text(r.lines, "a&b<c>d\"e'f'g h")
  end)

  -- 2b. Entity decoding: numeric and hex entities
  it('decodes numeric (&#NNN;) and hex (&#xHH;) entities', function()
    local r = parse('<p>&#65;&#x42;&#67;&#x44;</p>')
    h.assert_text(r.lines, 'ABCD')
  end)

  -- 3. Self-closing tags
  it('handles <br> self-closing tag (forced line break)', function()
    local r = parse('<p>line1<br>line2</p>')
    h.assert_text(r.lines, 'line1')
    h.assert_text(r.lines, 'line2')
    eq(true, #r.lines >= 2)
  end)

  it('handles <hr> self-closing tag', function()
    local r = parse('<p>before</p><hr><p>after</p>')
    h.assert_text(r.lines, 'before')
    h.assert_text(r.lines, 'after')
  end)

  it('handles <img> self-closing tag with alt text', function()
    local r = parse('<p><img src="logo.png" alt="My Logo"></p>')
    h.assert_text(r.lines, 'My Logo')
  end)

  it('handles <input> self-closing tag without crashing', function()
    local r = parse('<form><input type="text" name="foo" disabled></form>')
    eq(true, #r.lines >= 1)
  end)

  -- 4. Comment stripping
  it('strips HTML comments', function()
    local r = parse('<p>before<!-- secret comment -->after</p>')
    h.assert_text(r.lines, 'before')
    h.assert_text(r.lines, 'after')
    local joined = h.join(r.lines)
    eq(nil, joined:find('secret', 1, true))
    eq(nil, joined:find('comment', 1, true))
  end)

  -- 5. DOCTYPE is stripped
  it('strips DOCTYPE declarations', function()
    local r = parse('<!DOCTYPE html><p>content</p>')
    h.assert_text(r.lines, 'content')
    local joined = h.join(r.lines)
    eq(nil, joined:find('DOCTYPE', 1, true))
  end)

  -- 6. Script/style content is skipped
  it('skips <script> tag content', function()
    local r = parse('<p>before</p><script>alert("evil payload")</script><p>after</p>')
    h.assert_text(r.lines, 'before')
    h.assert_text(r.lines, 'after')
    local joined = h.join(r.lines)
    eq(nil, joined:find('alert', 1, true))
    eq(nil, joined:find('evil', 1, true))
  end)

  it('skips <style> tag content', function()
    local r = parse('<p>before</p><style>body{color:red;background:black}</style><p>after</p>')
    h.assert_text(r.lines, 'before')
    h.assert_text(r.lines, 'after')
    local joined = h.join(r.lines)
    eq(nil, joined:find('color:red', 1, true))
  end)

  -- 7. Attribute parsing
  it('parses double-quoted attribute values', function()
    local r = parse('<a href="https://double.com" title="T">link</a>')
    h.assert_link(r.links, 'https://double.com')
  end)

  it('parses single-quoted attribute values', function()
    local r = parse("<a href='https://single.com'>link</a>")
    h.assert_link(r.links, 'https://single.com')
  end)

  it('parses boolean (value-less) attributes without crashing', function()
    local r = parse('<form><input disabled type="text" name="x"></form>')
    eq(true, #r.lines >= 1)
  end)

  -- 8. Nested tags
  it('renders deeply nested block tags', function()
    local r = parse('<div><section><article><p><b><i>deep</i></b></p></article></section></div>')
    h.assert_text(r.lines, 'deep')
  end)

  -- 9. Malformed HTML
  it('handles unclosed tags gracefully (auto-close at EOF)', function()
    local r = parse('<p>orphan text without closing')
    h.assert_text(r.lines, 'orphan')
  end)

  -- 10. Empty input
  it('handles empty input without errors', function()
    local r = parse('')
    eq(true, #r.lines >= 1)
  end)

  -- 11. Whitespace inside tag delimiters
  it('handles whitespace inside tag delimiters without crashing', function()
    local ok = pcall(function() parse('< div >spaced</div>') end)
    eq(true, ok)
  end)

  -- 12. Integration: parse + render produces correct buffer output
  it('integration: parse + render produces correct output', function()
    local html = '<h1>Title</h1><p>Body with <b>bold</b> '
      .. 'and <a href="https://x.com">link</a></p>'
    local r = parse(html)
    h.assert_text(r.lines, 'Title')
    h.assert_text(r.lines, 'Body with')
    h.assert_text(r.lines, 'bold')
    h.assert_text(r.lines, 'link')
    h.assert_link(r.links, 'https://x.com')
  end)
end)
