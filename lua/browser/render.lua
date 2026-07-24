--- Core rendering engine: DOM tree -> nvim buffer + extmark styling
--- Modeled after Emacs shr.el: recursive descent with tag handlers (shr-tag-*)
--- and ELinks: three-callback model (put_chars / line_break / special)
---
--- Architecture:
---   gumbo/fallback parser -> DOM tree
---   render_dom(doc, bufnr, width)
---     -> walk(doc.body, state)
---       -> dispatch node -> handler
---       -> handlers call render_text / new_line / ensure_new_line
---     -> apply extmark styling + link metadata in second pass
local api = vim.api

local M = {}

-- Namespace for all styling extmarks (hl_group spans)
-- Separate namespace for link extmarks (url, metadata)
-- so link queries don't mix with style marks.
local NS_STYLE = api.nvim_create_namespace('browser_style')
local NS_LINK = api.nvim_create_namespace('browser_link')

-- Module-level rendering state (set during render_dom call)
---@type table|nil
local state

-- Link list for Tab navigation
---@type table[]
local links = {}
local link_cursor = 0

-- Anchor targets: id -> {line, col} persisted across render for follow_link
---@type table<string, {line: integer, col: integer}>
local targets = {}

-- Current page base URL for relative link resolution
---@type string|nil
local base_url = nil

-----------------------------------------------------------------------
-- Highlight groups
-----------------------------------------------------------------------
local function setup_highlights()
  local set = vim.api.nvim_set_hl
  set(0, 'BrowserH1', { bold = true, underline = true, default = true })
  set(0, 'BrowserH2', { bold = true, default = true })
  set(0, 'BrowserH3', { italic = true, default = true })
  set(0, 'BrowserH4', { default = true })
  set(0, 'BrowserLink', { underline = true, fg = '#6cb6eb', default = true })
  set(0, 'BrowserLinkCurrent', { bold = true, underline = true, fg = '#f0c674', default = true })
  set(0, 'BrowserBold', { bold = true, default = true })
  set(0, 'BrowserItalic', { italic = true, default = true })
  set(0, 'BrowserCode', { bg = '#2a2a2a', fg = '#e06c75', default = true })
  set(0, 'BrowserPre', { bg = '#1a1a1a', default = true })
  set(0, 'BrowserBlockquote', { italic = true, fg = '#888888', default = true })
  set(0, 'BrowserHr', { fg = '#555555', default = true })
  set(0, 'BrowserBullet', { fg = '#98c379', default = true })
  set(0, 'BrowserTableSep', { fg = '#555555', default = true })
end

vim.api.nvim_create_autocmd('ColorScheme', {
  callback = setup_highlights,
})
setup_highlights()

-----------------------------------------------------------------------
-- Render context
-----------------------------------------------------------------------

---@return table
local function new_context(bufnr, width)
  return {
    bufnr = bufnr,
    width = width,
    lines = { '' }, -- in-memory line array (1-indexed)
    line = 0, -- current 0-based line index
    col = 0, -- current column position
    indent = 0, -- left indent (spaces)
    bold = false,
    italic = false,
    underline = false,
    strike = false,
    code = false,
    pre = false,
    heading = 0, -- 0 = none, 1-6 = h1-h6
    blockquote = false,
    link_url = nil,
    link_title = nil,
    link_start_pos = nil, -- {line, col} where current link text begins
    list_type = nil, -- nil / 'ul' / 'ol'
    list_counter = 0,
    bullet = '*',
    external = {}, -- tag -> handler overrides (shr-external-rendering-functions analog)
    targets = {}, -- id -> {line, col} for anchor navigation
  }
end

--- Current highlight group based on rendering context (highest priority wins)
---@return string|nil
local function current_hl()
  if state.heading == 1 then return 'BrowserH1' end
  if state.heading == 2 then return 'BrowserH2' end
  if state.heading == 3 then return 'BrowserH3' end
  if state.heading >= 4 then return 'BrowserH4' end
  if state.code then return 'BrowserCode' end
  if state.blockquote then return 'BrowserBlockquote' end
  if state.link_url then return 'BrowserLink' end
  if state.bold then return 'BrowserBold' end
  if state.italic then return 'BrowserItalic' end
  return nil
end

--- Pending extmarks collected during rendering; flushed after buffer write
---@type {sl: integer, sc: integer, el: integer, ec: integer, hl: string}[]
local pending_styles = {}

---@type {sl: integer, sc: integer, el: integer, ec: integer, hl: string, url: string, title: string}[]
local pending_links = {}

--- Emit a styled extmark for [sl, sc) -> [el, ec) if a highlight is active.
--- Deferred until flush_to_buffer() so the buffer has the corresponding rows.
local function apply_style(sl, sc, el, ec)
  if el < sl or (el == sl and ec <= sc) then return end
  local hl = current_hl()
  if hl then
    pending_styles[#pending_styles + 1] = {
      sl = sl,
      sc = sc,
      el = el,
      ec = ec,
      hl = hl,
    }
  end
end

--- Get current line content from in-memory array (1-indexed: state.line+1)
---@return string
local function get_cur() return state.lines[state.line + 1] or '' end

--- Set current line content in in-memory array
---@param text string
local function set_cur(text) state.lines[state.line + 1] = text end

--- Ensure the in-memory array has enough lines up to target index (0-based)
---@param target integer 0-based line index
local function ensure_lines(target)
  while #state.lines <= target do
    state.lines[#state.lines + 1] = ''
  end
end

local function flush_to_buffer()
  local count = api.nvim_buf_line_count(state.bufnr)
  api.nvim_buf_set_lines(state.bufnr, 0, count, false, state.lines)
end

local function apply_pending_extmarks()
  for _, m in ipairs(pending_styles) do
    api.nvim_buf_set_extmark(state.bufnr, NS_STYLE, m.sl, m.sc, {
      end_row = m.el,
      end_col = m.ec,
      hl_group = m.hl,
    })
  end
  for _, l in ipairs(pending_links) do
    local mark_id = api.nvim_buf_set_extmark(state.bufnr, NS_LINK, l.sl, l.sc, {
      end_row = l.el,
      end_col = l.ec,
      hl_group = l.hl,
      url = l.url,
    })
    links[#links + 1] = {
      url = l.url,
      title = l.title,
      mark_id = mark_id,
      pos = { l.sl, l.sc },
    }
  end
  pending_styles = {}
  pending_links = {}
end

--- Terminate current line and advance to the next line.
--- If current line is already empty (col==0), just advance.
local function new_line()
  state.line = state.line + 1
  state.col = 0
  ensure_lines(state.line + 1)
end

--- Ensure there is a blank line separator (paragraph boundary).
--- Analog of shr.el's shr-ensure-paragraph.
local function ensure_new_line()
  -- If we're not on a fresh line, terminate the current one first
  if state.col > 0 then new_line() end
  -- Add an empty separator line
  new_line()
end

-----------------------------------------------------------------------
-- Text writing with HTML whitespace collapsing
-----------------------------------------------------------------------

--- Write indentation spaces to the current line
local function write_indent()
  if state.indent > 0 and state.col == 0 then
    local pad = string.rep(' ', state.indent)
    ensure_lines(state.line + 1)
    set_cur(pad)
    state.col = state.indent
  end
end

--- Insert rendered text into the buffer, handling whitespace collapsing
--- and line wrapping. This is the core put_chars analog.
---
--- Whitespace rules (following HTML spec):
---   - Collapse consecutive whitespace chars to single space
---   - Leading whitespace at line start: trim
---   - Trailing whitespace before next element: preserved as separator
---   - In <pre>: preserve all whitespace and newlines
---@param raw string raw text from DOM text node
local function render_text(raw)
  if not raw or raw == '' then return end

  -- In <pre> mode: preserve all whitespace and newlines
  if state.pre then
    -- Strip single leading newline (HTML spec: first \n after <pre> is ignored)
    if raw:sub(1, 1) == '\n' then raw = raw:sub(2) end
    if raw == '' then return end
    local first = true
    for segment, nl in raw:gmatch('([^\n]*)(\n?)') do
      if not first then
        new_line()
        write_indent()
      end
      if segment ~= '' then
        if state.col == 0 then write_indent() end
        local start_line, start_col = state.line, state.col
        local cur = get_cur()
        local after = cur:sub(1, state.col) .. segment
        set_cur(after)
        state.col = state.col + #segment
        apply_style(start_line, start_col, state.line, state.col)
      end
      if nl == '\n' then
        new_line()
        write_indent()
      end
      first = false
    end
    return
  end

  -- Normal mode: HTML whitespace collapsing
  local text = raw:gsub('[ \t\r\n]+', ' ') -- collapse all whitespace to single space
  local had_leading_ws = raw:match('^[ \t\r\n]') ~= nil
  local had_trailing_ws = raw:match('[ \t\r\n]$') ~= nil
  text = text:match('^%s*(.-)%s*$') or '' -- trim

  if text == '' then
    -- Only whitespace in source
    if had_leading_ws and state.col > 0 then
      -- Emit separator space (like between <a>x</a> <b>y</b>)
      local cur = get_cur()
      local last = cur:sub(state.col, state.col)
      if last ~= ' ' and last ~= '' then
        if state.col == 0 then write_indent() end
        local start_line, start_col = state.line, state.col
        set_cur(cur:sub(1, state.col) .. ' ')
        state.col = state.col + 1
        apply_style(start_line, start_col, state.line, state.col)
      end
    end
    return
  end

  -- Prepend space if source had leading whitespace and we're mid-line
  if had_leading_ws and state.col > 0 then text = ' ' .. text end

  -- Append space if source had trailing whitespace (separator for next element)
  if had_trailing_ws then text = text .. ' ' end

  -- Word-wrap: break at word boundaries when exceeding width
  while #text > 0 do
    local remaining = state.width - state.col
    if remaining <= 0 then
      new_line()
      write_indent()
      remaining = state.width - state.col
    end

    local chunk = text
    if #chunk > remaining then
      -- Find last space within limit for clean word break
      local break_at = chunk:sub(1, remaining):find(' [^ ]*$')
      if not break_at or break_at <= 1 then
        -- No good break point: force-break at column limit
        break_at = remaining
      end
      chunk = chunk:sub(1, break_at)
      text = chunk:match(' $') and (chunk:sub(1, -2) .. text:sub(break_at + 1))
        or (text:sub(break_at + 1))
    else
      text = ''
    end

    if state.col == 0 then write_indent() end
    local start_line, start_col = state.line, state.col
    local cur = get_cur()
    set_cur(cur:sub(1, state.col) .. chunk)
    state.col = state.col + #chunk
    apply_style(start_line, start_col, state.line, state.col)

    if text ~= '' and state.col >= state.width then
      new_line()
      write_indent()
    end
  end
end

--- Write literal text without whitespace collapsing (for separators, bullets, etc.)
local function write_literal(text)
  if text == '' then return end
  if state.col == 0 then write_indent() end
  local sl, sc = state.line, state.col
  local cur = get_cur()
  set_cur(cur:sub(1, state.col) .. text)
  state.col = state.col + #text
  if current_hl() then apply_style(sl, sc, state.line, state.col) end
end

-----------------------------------------------------------------------
-- DOM utilities
-----------------------------------------------------------------------

--- Recursively collect textContent from a node (emulates Node.textContent)
local function text_content(node)
  if not node then return '' end
  local t = node.type
  if t == 'text' or t == 'whitespace' then return node.data or '' end
  if t == 'comment' then return '' end
  if not node.childNodes or node.childNodes.length == 0 then
    return node.data or node.textContent or ''
  end
  local parts = {}
  for i = 1, node.childNodes.length do
    parts[#parts + 1] = text_content(node.childNodes[i])
  end
  return table.concat(parts)
end

--- Find first element child with given localName
local function find_child(parent, name)
  if not parent or not parent.childNodes then return nil end
  for i = 1, parent.childNodes.length do
    local ch = parent.childNodes[i]
    if ch.type == 'element' and ch.localName == name then return ch end
  end
  return nil
end

local function is_element(node, name)
  return node and node.type == 'element' and node.localName == name
end

--- Parse inline style attribute to extract CSS properties
local function parse_style(style_str)
  if not style_str then return {} end
  local props = {}
  for decl in style_str:gmatch('[^;]+') do
    local k, v = decl:match('^%s*([^:]+)%s*:%s*(.-)%s*$')
    if k and v then props[k:gsub('%s+', '-')] = v end
  end
  return props
end

--- Check if a node should be skipped entirely
local function is_hidden(node)
  if node.type ~= 'element' then return false end
  local display = node:getAttribute('style')
  if display and display:match('display%s*:%s*none') then return true end
  if node:getAttribute('hidden') ~= nil then return true end
  if node:getAttribute('aria-hidden') == 'true' then return true end
  return false
end

--- Get integer attribute or default
local function attr_int(node, name, default)
  local v = node:getAttribute(name)
  return v and tonumber(v) or default
end

-----------------------------------------------------------------------
-- DOM walk and tag dispatch
-----------------------------------------------------------------------
-- This mirrors shr.el's shr-descend / shr-generic pattern:
--   walk(node) -> dispatch(node) -> handler(node) -> walk children or render_text
--   Unknown tags fall through to generic (render children only)

--- Recursive DOM walk. Dispatches each node to its tag handler.
---@param node table DOM node (gumbo node or fallback parser node)
local function walk(node)
  if not node then return end
  local t = node.type

  if t == 'text' then
    render_text(node.data or '')
    return
  end

  if t == 'whitespace' then
    render_text(' ')
    return
  end

  if t ~= 'element' then return end -- skip comment / doctype / etc.

  -- Check external overrides first (like shr-external-rendering-functions)
  local tag = node.localName
  if state.external[tag] then
    state.external[tag](node)
    return
  end

  -- Skip hidden elements
  if is_hidden(node) then return end

  -- Skip script/style content
  if tag == 'script' or tag == 'style' then return end

  -- Capture pre-state so we can record the anchor AFTER the handler runs.
  -- Handlers like <h2> call ensure_new_line() before writing content, so
  -- recording before dispatch would land on a line that gets shifted away.
  local pre_line = state.line

  -- Dispatch to tag handler, or generic (render children) for unknown tags
  local handler = M.handlers[tag]
  if handler then
    handler(node)
  else
    -- generic: just render children (shr-generic equivalent)
    if node.childNodes then
      for i = 1, node.childNodes.length do
        walk(node.childNodes[i])
      end
    end
  end

  -- Record id anchors AFTER dispatch so the position reflects the content
  -- line. Scan backward from state.line - 1 to find the closest non-empty
  -- line written by this element. For block handlers that advance state.line
  -- past the content, the content is on the last non-empty line <= state.line.
  if node.getAttribute then
    local id = node:getAttribute('id')
    if id and id ~= '' then
      local target_line = state.line - 1
      while target_line >= pre_line do
        local line_content = state.lines[target_line + 1]
        if line_content and #line_content:gsub('%s+', '') > 0 then
          state.targets[id] = { line = target_line, col = 0 }
          break
        end
        target_line = target_line - 1
      end
      if not state.targets[id] then state.targets[id] = { line = state.line, col = state.col } end
    end
  end
end

-----------------------------------------------------------------------
-- Tag handlers
-- Each handler corresponds to shr-tag-<TAG> in Emacs shr.el
-- Pattern: save state -> render children/content -> apply extmarks -> restore state
-----------------------------------------------------------------------
M.handlers = {}

--- <body> / <html>: render children only
function M.handlers.body(node)
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
end

M.handlers.html = M.handlers.body

--- <p>: paragraph with blank-line boundary
function M.handlers.p(node)
  ensure_new_line()
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  new_line()
end

--- <h1> through <h6>: headings
local function heading_handler(node, level)
  ensure_new_line()
  local old = state.heading
  state.heading = level
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.heading = old
  new_line()
end

for i = 1, 6 do
  M.handlers['h' .. i] = function(node) heading_handler(node, i) end
end

--- <a href="...">: hyperlinks
--- Records link URL + creates extmark with url metadata for follow on <CR>
function M.handlers.a(node)
  local href = node:getAttribute('href')
  local title = node:getAttribute('title')
  local old_url, old_title, old_pos = state.link_url, state.link_title, state.link_start_pos

  state.link_url = href
  state.link_title = title
  state.link_start_pos = { line = state.line, col = state.col }

  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  -- Register link extmark if href is present and we produced output.
  -- Deferred until after flush_to_buffer so the buffer has the rows.
  if href and state.link_start_pos then
    local sl, sc = state.link_start_pos.line, state.link_start_pos.col
    local el, ec = state.line, state.col
    if el > sl or (el == sl and ec > sc) then
      pending_links[#pending_links + 1] = {
        sl = sl,
        sc = sc,
        el = el,
        ec = ec,
        hl = 'BrowserLink',
        url = href,
        title = title or '',
      }
    end
  end

  state.link_url = old_url
  state.link_title = old_title
  state.link_start_pos = old_pos
end

--- <img>: show alt text placeholder or [IMG] marker
function M.handlers.img(node)
  local alt = node:getAttribute('alt') or ''
  local src = node:getAttribute('src') or ''
  if alt == '' and src ~= '' then
    alt = ('[IMG: %s]'):format(src:match('[^/]+$') or src)
  elseif alt == '' then
    alt = '[IMG]'
  else
    alt = ('[IMG: %s]'):format(alt)
  end
  write_literal(alt)
end

--- <br>: forced line break (no paragraph spacing)
function M.handlers.br(_node) new_line() end

--- <hr>: horizontal rule
function M.handlers.hr(_node)
  new_line()
  write_literal(string.rep('-', math.min(state.width - state.col, 40)))
  new_line()
end

--- <b> / <strong>: bold text
function M.handlers.b(node)
  local old = state.bold
  state.bold = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.bold = old
end
M.handlers.strong = M.handlers.b

--- <i> / <em> / <cite> / <dfn>: italic text
function M.handlers.i(node)
  local old = state.italic
  state.italic = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.italic = old
end
M.handlers.em = M.handlers.i
M.handlers.cite = M.handlers.i
M.handlers.dfn = M.handlers.i

--- <u>: underline
function M.handlers.u(node)
  local old = state.underline
  state.underline = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.underline = old
end

--- <s> / <strike> / <del>: strikethrough
function M.handlers.s(node)
  local old = state.strike
  state.strike = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.strike = old
end
M.handlers.strike = M.handlers.s
M.handlers.del = M.handlers.s

--- <code>: inline code (monospace-style highlight)
function M.handlers.code(node)
  local old = state.code
  state.code = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.code = old
end

--- <pre>: preformatted block (preserve whitespace, disable folding)
function M.handlers.pre(node)
  ensure_new_line()
  local old_pre, old_code = state.pre, state.code
  state.pre = true
  state.code = true

  -- Detect nested <code> to avoid double-styling
  local inner = find_child(node, 'code')
  if inner then
    walk(inner)
  elseif node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  state.pre = old_pre
  state.code = old_code
  if state.col > 0 then new_line() end
end

--- <blockquote>: indented quote block with left bar
function M.handlers.blockquote(node)
  ensure_new_line()
  local old_indent = state.indent
  local old_bq = state.blockquote
  state.indent = state.indent + 4
  state.blockquote = true

  -- Add visual left border marker
  write_literal('│')
  write_literal(string.rep(' ', 2))

  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  state.indent = old_indent
  state.blockquote = old_bq
  if state.col > 0 then new_line() end
  new_line()
end

--- <ul>: unordered list
function M.handlers.ul(node)
  local old_type, old_counter, old_indent = state.list_type, state.list_counter, state.indent
  state.list_type = 'ul'
  state.list_counter = 0
  state.indent = state.indent + 2

  ensure_new_line()
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  state.list_type = old_type
  state.list_counter = old_counter
  state.indent = old_indent
  new_line()
end

--- <ol>: ordered list
function M.handlers.ol(node)
  local start = attr_int(node, 'start', 1)
  local old_type, old_counter, old_indent = state.list_type, state.list_counter, state.indent
  state.list_type = 'ol'
  state.list_counter = start
  state.indent = state.indent + 4

  ensure_new_line()
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  state.list_type = old_type
  state.list_counter = old_counter
  state.indent = old_indent
  new_line()
end

--- <li>: list item with bullet or number prefix
function M.handlers.li(node)
  if state.col > 0 then new_line() end

  -- Write indent (current list indent from enclosing <ul>/<ol>)
  write_indent()
  local saved_indent = state.indent

  if state.list_type == 'ol' then
    local prefix = ('%d. '):format(state.list_counter)
    state.list_counter = state.list_counter + 1
    write_literal(prefix)
  else
    write_literal(state.bullet .. ' ')
  end

  -- Account for the bullet width in effective indent for wrapped/child content
  local bullet_indent = state.col
  state.indent = saved_indent + bullet_indent

  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end

  state.indent = saved_indent
  if state.col > 0 then new_line() end
end

--- <div>: generic block container
function M.handlers.div(node)
  if state.col > 0 then new_line() end
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  if state.col > 0 then new_line() end
end

--- <span>: generic inline container
function M.handlers.span(node)
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
end

--- <table>: simplified linear table rendering
--- Full column-aligned layout requires two-pass (like shr.el / ELinks).
--- For prototype: each row on its own line, cells pipe-separated.
function M.handlers.table(node)
  ensure_new_line()

  -- Collect all <tr> from <thead>/<tbody>/<tfoot> or direct children
  local rows = {}
  for i = 1, (node.childNodes and node.childNodes.length or 0) do
    local child = node.childNodes[i]
    if is_element(child, 'tr') then
      rows[#rows + 1] = child
    elseif
      is_element(child, 'thead')
      or is_element(child, 'tbody')
      or is_element(child, 'tfoot')
    then
      for j = 1, (child.childNodes and child.childNodes.length or 0) do
        if is_element(child.childNodes[j], 'tr') then rows[#rows + 1] = child.childNodes[j] end
      end
    end
  end

  -- Estimate width for individual cells
  local n_cols = 0
  for _, row in ipairs(rows) do
    local c = 0
    if row.childNodes then
      for j = 1, row.childNodes.length do
        if is_element(row.childNodes[j], 'td') or is_element(row.childNodes[j], 'th') then
          c = c + 1
        end
      end
    end
    n_cols = math.max(n_cols, c)
  end

  local cell_width =
    math.max(15, math.floor((state.width - state.indent - n_cols - 1) / math.max(n_cols, 1)))
  local indent_str = string.rep(' ', state.indent)

  local function render_row(row, idx)
    -- Top separator
    local sep_parts = {}
    for _ = 1, n_cols do
      sep_parts[#sep_parts + 1] = string.rep('-', cell_width)
    end
    local sep = indent_str .. '+' .. table.concat(sep_parts, '+') .. '+'
    write_literal(sep)
    new_line()

    -- Cell content (single-line, truncate overflow)
    local cells = {}
    if row.childNodes then
      for j = 1, row.childNodes.length do
        local cell = row.childNodes[j]
        if is_element(cell, 'td') or is_element(cell, 'th') then
          local txt = text_content(cell):gsub('[\n\r]+', ' '):gsub('%s+', ' ')
          txt = txt:match('^%s*(.-)%s*$') or ''
          if #txt > cell_width - 2 then txt = txt:sub(1, cell_width - 4) .. '..' end
          cells[#cells + 1] = txt
        end
      end
    end

    local line = indent_str .. '|'
    for _, c in ipairs(cells) do
      line = line .. ' ' .. c .. string.rep(' ', math.max(0, cell_width - #c - 1)) .. '|'
    end
    write_literal(line)
    new_line()

    -- Bottom separator on last row
    if idx == #rows then
      write_literal(sep)
      new_line()
    end
  end

  for idx, row in ipairs(rows) do
    render_row(row, idx)
  end

  new_line()
end

--- <dl> / <dt> / <dd>: definition list
function M.handlers.dl(node)
  ensure_new_line()
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  new_line()
end

function M.handlers.dt(node)
  ensure_new_line()
  local old = state.bold
  state.bold = true
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.bold = old
  new_line()
end

function M.handlers.dd(node)
  local old = state.indent
  state.indent = state.indent + 4
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  state.indent = old
  new_line()
end

--- <small>: smaller text (no special rendering, just pass through)
function M.handlers.small(node)
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
end

--- <mark>: highlighted text (render as bold)
M.handlers.mark = M.handlers.b

--- <sub> / <sup>: subscript/superscript (render inline with marker)
function M.handlers.sup(node)
  write_literal('^')
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
end

function M.handlers.sub(node)
  write_literal('_')
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
end

--- <figure> / <figcaption>: render children (img + caption)
function M.handlers.figure(node)
  ensure_new_line()
  if node.childNodes then
    for i = 1, node.childNodes.length do
      walk(node.childNodes[i])
    end
  end
  new_line()
end
M.handlers.figcaption = M.handlers.figure

--- <nav> / <header> / <footer> / <main> / <section> / <article> / <aside>: block containers
for _, tag in ipairs({
  'nav',
  'header',
  'footer',
  'main',
  'section',
  'article',
  'aside',
  'details',
  'summary',
}) do
  if not M.handlers[tag] then M.handlers[tag] = M.handlers.div end
end

-----------------------------------------------------------------------
-- Public API
-----------------------------------------------------------------------

--- Render HTML string into a Neovim buffer.
--- This is the main entry point. Parses HTML, walks the DOM, and populates
--- the buffer with rendered text + extmark styling.
---@param html string HTML source
---@param bufnr integer target buffer number
---@param width? integer render width (default: window width)
---@param url? string base URL for relative link resolution
function M.render_html(html, bufnr, width, url)
  width = width or api.nvim_win_get_width(0)
  links = {}
  link_cursor = 0
  pending_styles = {}
  pending_links = {}

  base_url = url or base_url -- update base URL for this page

  -- Parse HTML: try gumbo first, fall back to basic parser
  local ok, gumbo = pcall(require, 'gumbo')
  local doc
  if ok then
    doc = gumbo.parse(html)
    if not doc then
      api.nvim_buf_set_lines(bufnr, 0, -1, false, { 'browser: HTML parse error' })
      return
    end
  else
    -- Fallback: treat entire HTML as text content
    -- TODO: implement basic HTML parser (deps/parse.lua)
    require('browser.parse').parse_into(html, bufnr, width)
    return
  end

  -- <base href="..."> in <head> overrides the base URL for this page
  local head0 = doc.head
  if head0 and head0.getElementsByTagName then
    local bases = head0:getElementsByTagName('base')
    local base_el = bases and bases[1]
    if base_el and base_el.getAttribute then
      local href = base_el:getAttribute('href')
      if href and href ~= '' then base_url = href end
    end
  end

  -- Initialize buffer
  api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  api.nvim_buf_clear_namespace(bufnr, NS_STYLE, 0, -1)
  api.nvim_buf_clear_namespace(bufnr, NS_LINK, 0, -1)

  -- Create render context (state.lines = {''} lives here)
  state = new_context(bufnr, width)

  -- Render title if present
  local head = doc.head
  if head then
    local title_el = find_child(head, 'title')
    if title_el then
      local title_text = text_content(title_el)
      local banner = ('= %s ='):format(title_text)
      write_literal(banner)
      new_line()
      new_line()
    end
  end

  -- Render body (or entire document if no body)
  local body = doc.body
  if body then
    walk(body)
  else
    walk(doc)
  end

  -- Ensure final newline
  if state.col > 0 then new_line() end

  -- Trim trailing blank lines from in-memory array, then flush to buffer,
  -- then apply all collected extmarks on the now-populated buffer.
  while #state.lines > 1 and state.lines[#state.lines] == '' do
    state.lines[#state.lines] = nil
  end
  flush_to_buffer()
  apply_pending_extmarks()

  -- Persist anchor targets for follow_link (state is nil'd below)
  targets = state.targets

  api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  state = nil
end

--- Get page title from the last render
---@return string
function M.get_title()
  -- Extract from buffer first line if it looks like a title banner
  return ''
end

--- Get the current page's base URL (for relative link resolution)
---@return string|nil
function M.get_base_url() return base_url end

--- Move cursor to the next link in the buffer
function M.next_link()
  if #links == 0 then
    vim.notify('No links on this page', vim.log.levels.INFO)
    return
  end
  link_cursor = link_cursor + 1
  if link_cursor > #links then link_cursor = 1 end

  -- Reset previous highlight
  for _, link in ipairs(links) do
    api.nvim_buf_set_extmark(state and state.bufnr or 0, NS_LINK, link.pos[1], link.pos[2], {
      id = link.mark_id,
      hl_group = 'BrowserLink',
    })
  end

  local link = links[link_cursor]
  local pos = api.nvim_buf_get_extmark_by_id(0, NS_LINK, link.mark_id, {})
  if pos[1] then
    api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] })
    -- Highlight current link differently
    api.nvim_buf_set_extmark(0, NS_LINK, pos[1], pos[2], {
      id = link.mark_id,
      hl_group = 'BrowserLinkCurrent',
    })
  end

  -- Show URL in command line
  if link.url then vim.api.nvim_echo({ { '-> ' .. link.url, 'BrowserLink' } }, false, {}) end
end

--- Move cursor to the previous link in the buffer
function M.prev_link()
  if #links == 0 then
    vim.notify('No links on this page', vim.log.levels.INFO)
    return
  end
  link_cursor = link_cursor - 1
  if link_cursor < 1 then link_cursor = #links end

  for _, link in ipairs(links) do
    api.nvim_buf_set_extmark(state and state.bufnr or 0, NS_LINK, link.pos[1], link.pos[2], {
      id = link.mark_id,
      hl_group = 'BrowserLink',
    })
  end

  local link = links[link_cursor]
  local pos = api.nvim_buf_get_extmark_by_id(0, NS_LINK, link.mark_id, {})
  if pos[1] then
    api.nvim_win_set_cursor(0, { pos[1] + 1, pos[2] })
    api.nvim_buf_set_extmark(0, NS_LINK, pos[1], pos[2], {
      id = link.mark_id,
      hl_group = 'BrowserLinkCurrent',
    })
  end

  if link.url then vim.api.nvim_echo({ { '-> ' .. link.url, 'BrowserLink' } }, false, {}) end
end

--- Resolve a possibly-relative URL against a base URL (simplified RFC 3986)
---@param base string|nil base URL (e.g. "https://example.com/dir/page.html")
---@param ref string  reference URL to resolve
---@return string resolved absolute URL
local function resolve_url(base, ref)
  if not base or base == '' then return ref end
  -- Already absolute
  if ref:match('^https?://') or ref:match('^file://') then return ref end
  -- Protocol-relative: inherit scheme from base
  if ref:sub(1, 2) == '//' then
    local scheme = base:match('^(https?:)') or 'https:'
    return scheme .. ref
  end
  -- Fragment only
  if ref:sub(1, 1) == '#' then return ref end
  -- Absolute path: replace path in base
  if ref:sub(1, 1) == '/' then
    local origin = base:match('^(https?://[^/]+)')
    if origin then return origin .. ref end
    return ref
  end
  -- Relative path: resolve against base directory
  local dir = base:match('^(.+/)[^/]*$') or base
  return dir .. ref
end

--- Find the link at the current cursor position, or return nil.
---@return table|nil link entry from the links list
local function link_at_cursor()
  local cursor = api.nvim_win_get_cursor(0)
  local row, col = cursor[1] - 1, cursor[2] -- 0-based
  -- Get all link extmarks overlapping the cursor position
  local marks = api.nvim_buf_get_extmarks(
    0,
    NS_LINK,
    { row, col },
    { row, col },
    { details = true }
  )
  for _, m in ipairs(marks) do
    local mark_id = m[1]
    for _, lnk in ipairs(links) do
      if lnk.mark_id == mark_id then return lnk end
    end
  end
  return nil
end

--- Follow the link under the cursor.
--- If no link was focused via <Tab>, auto-detect the link at cursor position.
function M.follow_link()
  -- Try link at cursor first, fall back to link_cursor selection
  local link = link_at_cursor()
  if not link and link_cursor >= 1 and link_cursor <= #links then link = links[link_cursor] end

  if not link or not link.url then
    -- No link found at cursor: if there are links on the page, auto-select first one
    if #links > 0 then
      -- Find nearest link on the same line or next
      local cursor = api.nvim_win_get_cursor(0)
      local row = cursor[1] - 1
      local best, best_dist
      for _, lnk in ipairs(links) do
        local pos = api.nvim_buf_get_extmark_by_id(0, NS_LINK, lnk.mark_id, {})
        if pos[1] then
          local dist = math.abs(pos[1] - row)
          if not best_dist or dist < best_dist then
            best = lnk
            best_dist = dist
          end
        end
      end
      if best then link = best end
    end
  end

  if not link or not link.url then
    vim.notify('No link found under cursor', vim.log.levels.INFO)
    return
  end

  local url = link.url
  url = resolve_url(base_url, url)

  -- Handle fragment URLs (jump to anchor within same buffer)
  if url:match('^#') then
    local target_id = url:sub(2)
    if targets[target_id] then
      local tgt = targets[target_id]
      api.nvim_win_set_cursor(0, { tgt.line + 1, tgt.col })
    else
      vim.notify('Anchor not found: ' .. target_id, vim.log.levels.WARN)
    end
    return
  end

  -- Fetch http(s) URLs via curl, render result in a new browser buffer
  if url:match('^https?://') then
    vim.notify('Fetching ' .. url .. '...', vim.log.levels.INFO)
    vim.system({ 'curl', '-sL', url }, {}, function(result)
      if result.code ~= 0 then
        vim.schedule(
          function()
            vim.notify('browser: fetch failed (exit ' .. result.code .. ')', vim.log.levels.ERROR)
          end
        )
        return
      end
      local html = result.stdout or ''
      vim.schedule(
        function() require('browser').open_html(html, { title = url, base_url = url }) end
      )
    end)
    return
  end

  -- Relative path or file:// URL: open via browser.open_file
  local path = url:gsub('^file://', '')
  local stat = vim.uv.fs_stat(path)
  if stat and stat.type == 'file' then
    require('browser').open_file(path)
    return
  end

  vim.notify('browser: unsupported URL: ' .. url, vim.log.levels.WARN)
end

--- Get all links in the current render
---@return table[] list of {url, title, mark_id, pos}
function M.get_links() return links end

--- Render a pre-built DOM node (or fake node from fallback parser) into buffer.
--- This is the core rendering function used by both gumbo and the fallback parser.
---@param root table DOM node with childNodes, getAttribute, localName, type fields
---@param bufnr integer target buffer
---@param width? integer render width
---@param url? string base URL for relative link resolution
function M.render_html_from_dom(root, bufnr, width, url)
  width = width or api.nvim_win_get_width(0)
  links = {}
  link_cursor = 0
  pending_styles = {}
  pending_links = {}

  base_url = url or base_url

  api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  api.nvim_buf_clear_namespace(bufnr, NS_STYLE, 0, -1)
  api.nvim_buf_clear_namespace(bufnr, NS_LINK, 0, -1)

  -- Create render context (state.lines = {''} lives here)
  state = new_context(bufnr, width)
  walk(root)

  if state.col > 0 then new_line() end

  while #state.lines > 1 and state.lines[#state.lines] == '' do
    state.lines[#state.lines] = nil
  end
  flush_to_buffer()
  apply_pending_extmarks()
  targets = state.targets

  api.nvim_set_option_value('modifiable', false, { buf = bufnr })
  state = nil
end

--- Register external tag handler override
---@param tag string HTML tag name
---@param handler function(dom_node) rendering function
function M.register_handler(tag, handler) M.handlers[tag] = handler end

return M
