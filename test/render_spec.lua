---@diagnostic disable: undefined-field, undefined-global
local h = require('test.helpers')
local helpers = h.helpers

describe('render engine', function()
  before_each(function()
    helpers.clear()
    helpers.exec_lua(function() vim.opt.rtp:append(vim.fn.getcwd()) end)
  end)

  --------------------------------------------------------------------------
  -- Basic HTML structure
  --------------------------------------------------------------------------
  describe('basic HTML structure', function()
    it('renders a minimal HTML document with title and body', function()
      local r = h.render('<html><head><title>Hi</title></head><body><p>Hello</p></body></html>')
      h.assert_line(r.lines, '= Hi =')
      h.assert_text(r.lines, 'Hello')
    end)

    it('renders empty body produces at least one buffer line', function()
      local r = h.render('<html><body></body></html>')
      h.assert_line_count(r.lines, 1, 1)
    end)

    it('strips script tags completely', function()
      local r = h.render(
        '<html><body><p>Before</p><script>SECRET_SCRIPT_CONTENT()</script><p>After</p></body></html>'
      )
      h.assert_text(r.lines, 'Before')
      h.assert_text(r.lines, 'After')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:find('SECRET_SCRIPT_CONTENT', 1, true) then found = true end
      end
      helpers.eq(false, found)
    end)

    it('strips style tags completely', function()
      local r = h.render('<html><body><style>body { color: red; }</style><p>Hi</p></body></html>')
      h.assert_text(r.lines, 'Hi')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:find('color:', 1, true) then found = true end
      end
      helpers.eq(false, found)
    end)

    it('strips display:none elements', function()
      local r = h.render(
        '<html><body><p>Visible</p><div style="display:none">HIDDEN_DISPLAY_NONE</div></body></html>'
      )
      h.assert_text(r.lines, 'Visible')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:find('HIDDEN_DISPLAY_NONE', 1, true) then found = true end
      end
      helpers.eq(false, found)
    end)

    it('strips hidden attribute elements', function()
      local r =
        h.render('<html><body><p>Visible</p><div hidden>HIDDEN_ATTR_TEXT</div></body></html>')
      h.assert_text(r.lines, 'Visible')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:find('HIDDEN_ATTR_TEXT', 1, true) then found = true end
      end
      helpers.eq(false, found)
    end)
  end)

  --------------------------------------------------------------------------
  -- Headings
  --------------------------------------------------------------------------
  describe('headings', function()
    it('h1 renders text and applies BrowserH1 highlight', function()
      local r = h.render('<html><body><h1>Title</h1></body></html>')
      h.assert_line(r.lines, 'Title')
      h.assert_hl(r.style_marks, 'BrowserH1')
    end)

    it('h2 applies BrowserH2 highlight', function()
      local r = h.render('<html><body><h2>Sub</h2></body></html>')
      h.assert_line(r.lines, 'Sub')
      h.assert_hl(r.style_marks, 'BrowserH2')
    end)

    it('h3 applies BrowserH3 highlight', function()
      local r = h.render('<html><body><h3>SubSub</h3></body></html>')
      h.assert_text(r.lines, 'SubSub')
      h.assert_hl(r.style_marks, 'BrowserH3')
    end)

    it('h4 renders text without error', function()
      local r = h.render('<html><body><h4>H4 text</h4></body></html>')
      h.assert_text(r.lines, 'H4 text')
    end)

    it('h5 renders text without error', function()
      local r = h.render('<html><body><h5>H5 text</h5></body></html>')
      h.assert_text(r.lines, 'H5 text')
    end)

    it('h6 renders text without error', function()
      local r = h.render('<html><body><h6>H6 text</h6></body></html>')
      h.assert_text(r.lines, 'H6 text')
    end)

    it('headings ensure paragraph separation', function()
      local r = h.render('<html><body><h1>Title</h1><p>Body</p></body></html>')
      local title_idx = h.find_line(r.lines, 'Title')
      local body_idx = h.find_line(r.lines, 'Body')
      h.neq(nil, title_idx)
      h.neq(nil, body_idx)
      helpers.eq(true, body_idx > title_idx + 1)
    end)
  end)

  --------------------------------------------------------------------------
  -- Paragraphs and text
  --------------------------------------------------------------------------
  describe('paragraphs and text', function()
    it('consecutive paragraphs produce blank-line separation', function()
      local r = h.render('<html><body><p>First</p><p>Second</p></body></html>')
      local first = h.find_line(r.lines, 'First')
      local second = h.find_line(r.lines, 'Second')
      h.neq(nil, first)
      h.neq(nil, second)
      helpers.eq('', r.lines[first + 2])
    end)

    it('text content is rendered correctly', function()
      local r = h.render('<html><body><p>Hello world</p></body></html>')
      h.assert_text(r.lines, 'Hello world')
    end)

    it('multiple spaces collapse to a single space', function()
      local r = h.render('<html><body><p>foo    bar</p></body></html>')
      h.assert_text(r.lines, 'foo bar')
      local found_multi = false
      for _, line in ipairs(r.lines) do
        if line:find('foo    bar', 1, true) then found_multi = true end
      end
      helpers.eq(false, found_multi)
    end)

    it('leading and trailing whitespace in text nodes is handled', function()
      local r = h.render('<html><body><p>foo</p>   <p>bar</p></body></html>')
      h.assert_text(r.lines, 'foo')
      h.assert_text(r.lines, 'bar')
    end)
  end)

  --------------------------------------------------------------------------
  -- Inline formatting
  --------------------------------------------------------------------------
  describe('inline formatting', function()
    it('<b> applies BrowserBold highlight', function()
      local r = h.render('<html><body><p><b>bold</b></p></body></html>')
      h.assert_text(r.lines, 'bold')
      h.assert_hl(r.style_marks, 'BrowserBold')
    end)

    it('<strong> applies BrowserBold highlight', function()
      local r = h.render('<html><body><p><strong>strong</strong></p></body></html>')
      h.assert_text(r.lines, 'strong')
      h.assert_hl(r.style_marks, 'BrowserBold')
    end)

    it('<i> applies BrowserItalic highlight', function()
      local r = h.render('<html><body><p><i>italic</i></p></body></html>')
      h.assert_text(r.lines, 'italic')
      h.assert_hl(r.style_marks, 'BrowserItalic')
    end)

    it('<em> applies BrowserItalic highlight', function()
      local r = h.render('<html><body><p><em>emp</em></p></body></html>')
      h.assert_text(r.lines, 'emp')
      h.assert_hl(r.style_marks, 'BrowserItalic')
    end)

    it('<code> applies BrowserCode highlight', function()
      local r = h.render('<html><body><p><code>x = 1</code></p></body></html>')
      h.assert_text(r.lines, 'x = 1')
      h.assert_hl(r.style_marks, 'BrowserCode')
    end)

    it('nested inline formatting renders text', function()
      local r = h.render('<html><body><p><b><i>nested</i></b></p></body></html>')
      h.assert_text(r.lines, 'nested')
    end)

    it('<mark> renders text', function()
      local r = h.render('<html><body><p><mark>highlighted</mark></p></body></html>')
      h.assert_text(r.lines, 'highlighted')
    end)
  end)

  --------------------------------------------------------------------------
  -- Links
  --------------------------------------------------------------------------
  describe('links', function()
    it('renders link text and registers link with the correct URL', function()
      local r =
        h.render('<html><body><p><a href="https://example.com">Example</a></p></body></html>')
      h.assert_text(r.lines, 'Example')
      h.assert_link(r.links, 'https://example.com')
    end)

    it('link applies BrowserLink highlight via extmark', function()
      local r = h.render('<html><body><p><a href="https://example.com">Link</a></p></body></html>')
      h.assert_hl(r.link_marks, 'BrowserLink')
    end)

    it('multiple links are all registered', function()
      local r = h.render(
        '<html><body><p><a href="https://a.test">A</a> and <a href="https://b.test">B</a></p></body></html>'
      )
      h.assert_link(r.links, 'https://a.test')
      h.assert_link(r.links, 'https://b.test')
    end)

    it('link with title attribute stores the title', function()
      local r = h.render(
        '<html><body><p><a href="https://example.com" title="My Title">Link</a></p></body></html>'
      )
      h.assert_link(r.links, 'https://example.com')
      helpers.eq('My Title', r.links[1].title)
    end)

    it('<a> without href renders text but registers no link', function()
      local r = h.render('<html><body><p><a>no href</a></p></body></html>')
      h.assert_text(r.lines, 'no href')
      helpers.eq(0, #r.links)
    end)
  end)

  --------------------------------------------------------------------------
  -- Lists
  --------------------------------------------------------------------------
  describe('lists', function()
    it('<ul> renders items with "* " bullet prefix', function()
      local r = h.render('<html><body><ul><li>one</li><li>two</li></ul></body></html>')
      h.assert_line(r.lines, '* one')
      h.assert_line(r.lines, '* two')
    end)

    it('<ol> renders items with numbered prefix', function()
      local r = h.render('<html><body><ol><li>first</li><li>second</li></ol></body></html>')
      h.assert_line(r.lines, '1. first')
      h.assert_line(r.lines, '2. second')
    end)

    it('<ol start="5"> starts numbering at the given value', function()
      local r = h.render('<html><body><ol start="5"><li>five</li><li>six</li></ol></body></html>')
      h.assert_line(r.lines, '5. five')
      h.assert_line(r.lines, '6. six')
    end)

    it('nested <ul> has increased indent for inner items', function()
      local r = h.render('<html><body><ul><li>outer<ul><li>inner</li></ul></li></ul></body></html>')
      local outer_idx = h.find_line(r.lines, 'outer')
      local inner_idx = h.find_line(r.lines, 'inner')
      h.neq(nil, outer_idx)
      h.neq(nil, inner_idx)
      helpers.eq(true, #r.lines[inner_idx + 1] > #r.lines[outer_idx + 1])
    end)

    it('<li> content is rendered correctly', function()
      local r = h.render('<html><body><ul><li>content test</li></ul></body></html>')
      h.assert_text(r.lines, 'content test')
    end)
  end)

  --------------------------------------------------------------------------
  -- Preformatted text
  --------------------------------------------------------------------------
  describe('preformatted text', function()
    it('<pre> preserves newlines', function()
      local r = h.render('<html><body><pre>line1\nline2\nline3</pre></body></html>')
      h.assert_line(r.lines, 'line1')
      h.assert_line(r.lines, 'line2')
      h.assert_line(r.lines, 'line3')
    end)

    it('<pre><code> renders content correctly', function()
      local r = h.render('<html><body><pre><code>local x = 1</code></pre></body></html>')
      h.assert_text(r.lines, 'local x = 1')
    end)

    it('<pre> preserves leading whitespace', function()
      local r = h.render('<html><body><pre>  indented text</pre></body></html>')
      h.assert_line(r.lines, '  indented text')
    end)
  end)

  --------------------------------------------------------------------------
  -- Blockquote
  --------------------------------------------------------------------------
  describe('blockquote', function()
    it('<blockquote> adds indent and renders children', function()
      local r = h.render('<html><body><blockquote><p>quoted</p></blockquote></body></html>')
      h.assert_text(r.lines, 'quoted')
      local idx = h.find_line(r.lines, 'quoted')
      h.neq(nil, idx)
      helpers.eq(true, r.lines[idx + 1]:match('^%s+%S') ~= nil)
    end)

    it('blockquote content is rendered', function()
      local r = h.render('<html><body><blockquote>Some quote text</blockquote></body></html>')
      h.assert_text(r.lines, 'Some quote text')
    end)
  end)

  --------------------------------------------------------------------------
  -- Tables
  --------------------------------------------------------------------------
  describe('tables', function()
    it('simple 2x2 table renders all cells', function()
      local r = h.render(
        '<html><body><table><tr><td>A</td><td>B</td></tr><tr><td>C</td><td>D</td></tr></table></body></html>'
      )
      h.assert_line(r.lines, 'A')
      h.assert_line(r.lines, 'B')
      h.assert_line(r.lines, 'C')
      h.assert_line(r.lines, 'D')
    end)

    it('table with thead/tbody renders all rows', function()
      local r = h.render([[
        <html><body>
        <table>
          <thead><tr><th>H1</th><th>H2</th></tr></thead>
          <tbody><tr><td>D1</td><td>D2</td></tr></tbody>
        </table>
        </body></html>
      ]])
      h.assert_text(r.lines, 'H1')
      h.assert_text(r.lines, 'H2')
      h.assert_text(r.lines, 'D1')
      h.assert_text(r.lines, 'D2')
    end)

    it('table cells are separated by pipe characters', function()
      local r = h.render('<html><body><table><tr><td>X</td><td>Y</td></tr></table></body></html>')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:find('|', 1, true) and line:find('X', 1, true) and line:find('Y', 1, true) then
          found = true
        end
      end
      helpers.eq(true, found)
    end)
  end)

  --------------------------------------------------------------------------
  -- Images
  --------------------------------------------------------------------------
  describe('images', function()
    it('<img alt="text"> renders [IMG: text] placeholder', function()
      local r = h.render('<html><body><p><img alt="My image"></p></body></html>')
      h.assert_text(r.lines, '[IMG: My image]')
    end)

    it('<img src="url"> without alt renders [IMG: filename]', function()
      local r = h.render('<html><body><p><img src="https://example.com/pic.png"></p></body></html>')
      h.assert_text(r.lines, '[IMG:')
      h.assert_text(r.lines, 'pic.png')
    end)

    it('<img> with empty alt and src renders [IMG: filename]', function()
      local r = h.render('<html><body><p><img src="logo.svg" alt=""></p></body></html>')
      h.assert_text(r.lines, 'logo.svg')
    end)
  end)

  --------------------------------------------------------------------------
  -- Horizontal rule
  --------------------------------------------------------------------------
  describe('horizontal rule', function()
    it('<hr> renders a line of dashes', function()
      local r = h.render('<html><body><p>before</p><hr><p>after</p></body></html>')
      local found = false
      for _, line in ipairs(r.lines) do
        if line:match('^%-+$') then found = true end
      end
      helpers.eq(true, found)
    end)
  end)

  --------------------------------------------------------------------------
  -- Line break
  --------------------------------------------------------------------------
  describe('line break', function()
    it('<br> forces a line break without paragraph spacing', function()
      local r = h.render('<html><body><p>line1<br>line2</p></body></html>')
      local l1 = h.find_line(r.lines, 'line1')
      local l2 = h.find_line(r.lines, 'line2')
      h.neq(nil, l1)
      h.neq(nil, l2)
      helpers.eq(1, l2 - l1)
    end)
  end)

  --------------------------------------------------------------------------
  -- Word wrapping
  --------------------------------------------------------------------------
  describe('word wrapping', function()
    it('long text wraps across multiple lines at the specified width', function()
      local long_text = string.rep('word ', 20)
      local r = h.render('<html><body><p>' .. long_text .. '</p></body></html>', { width = 20 })
      helpers.eq(true, #r.lines > 3)
      local joined = h.join(r.lines)
      helpers.eq(true, joined:find('word word word', 1, true) ~= nil)
    end)

    it('wrapping breaks at word boundaries', function()
      local r =
        h.render('<html><body><p>aaa bbb ccc ddd eee fff ggg</p></body></html>', { width = 15 })
      helpers.eq(true, #r.lines > 1)
      for _, line in ipairs(r.lines) do
        if line ~= '' then helpers.eq(true, #line <= 16) end
      end
    end)

    it('short text does not wrap', function()
      local r = h.render('<html><body><p>short</p></body></html>', { width = 80 })
      h.assert_text(r.lines, 'short')
      local text_idx = h.find_line(r.lines, 'short')
      h.neq(nil, text_idx)
    end)
  end)

  --------------------------------------------------------------------------
  -- Anchor targets
  --------------------------------------------------------------------------
  describe('anchor targets', function()
    it('elements with id="foo" are registered for fragment navigation', function()
      local r = h.render(
        '<html><body><a href="#anchor1">jump</a><h2 id="anchor1">target</h2></body></html>'
      )
      h.assert_link(r.links, '#anchor1')
      h.assert_text(r.lines, 'jump')
      h.assert_text(r.lines, 'target')
    end)

    it('#fragment links can be followed to the registered anchor', function()
      h.render('<html><body><a href="#anchor1">jump</a><h2 id="anchor1">target</h2></body></html>')
      helpers.exec_lua(function()
        require('browser.render').next_link()
        require('browser.render').follow_link()
      end)
      local cursor = helpers.exec_lua(function() return vim.api.nvim_win_get_cursor(0) end)
      local lines = helpers.exec_lua(
        function() return vim.api.nvim_buf_get_lines(0, 0, -1, false) end
      )
      local target_idx = h.find_line(lines, 'target')
      h.neq(nil, target_idx)
      helpers.eq(target_idx + 1, cursor[1])
    end)
  end)

  --------------------------------------------------------------------------
  -- Custom tag handlers (register_handler)
  --------------------------------------------------------------------------
  describe('custom tag handlers', function()
    it('register_handler overrides default rendering for a tag', function()
      helpers.exec_lua(function()
        _G.__custom_handler_called = false
        require('browser.render').register_handler(
          'mycustom',
          function(_node) _G.__custom_handler_called = true end
        )
      end)
      h.render('<html><body><mycustom>Hello</mycustom></body></html>')
      local called = helpers.exec_lua(function() return _G.__custom_handler_called end)
      helpers.eq(true, called)
    end)

    it('custom handler receives the DOM node', function()
      helpers.exec_lua(function()
        _G.__test_node_type = nil
        _G.__test_node_name = nil
        require('browser.render').register_handler('testnode', function(node)
          _G.__test_node_type = node.type
          _G.__test_node_name = node.localName
        end)
      end)
      h.render('<html><body><testnode>content</testnode></body></html>')
      local node_type = helpers.exec_lua(function() return _G.__test_node_type end)
      local node_name = helpers.exec_lua(function() return _G.__test_node_name end)
      helpers.eq('element', node_type)
      helpers.eq('testnode', node_name)
    end)
  end)
end)
