--- Basic HTML parser fallback for when lua-gumbo (C extension) is not available.
--- This is a minimal streaming parser that produces just enough structure
--- to feed render.lua. It does NOT produce a full DOM tree.
---
--- Design: state-machine tokenizer feeding render callbacks directly,
--- similar to ELinks' parse_html + put_chars model.
--- No tree construction -- render.lua receives inline events instead.
local api = vim.api

local M = {}

-- Tag dispatch table: tag -> handler_name (subset of render.lua handlers)
-- Tags not listed here are treated as generic (children only)
local BLOCK_TAGS = {
  p = true,
  div = true,
  section = true,
  article = true,
  aside = true,
  nav = true,
  header = true,
  footer = true,
  main = true,
  blockquote = true,
  pre = true,
  hr = true,
  br = true,
  ul = true,
  ol = true,
  li = true,
  table = true,
  thead = true,
  tbody = true,
  tfoot = true,
  tr = true,
  dl = true,
  dt = true,
  dd = true,
  figure = true,
  figcaption = true,
  details = true,
  summary = true,
}

local HEADINGS = { h1 = 1, h2 = 2, h3 = 3, h4 = 4, h5 = 5, h6 = 6 }
local BOLD_TAGS = { b = true, strong = true, mark = true }
local ITALIC_TAGS = { i = true, em = true, cite = true, dfn = true }
local SKIP_TAGS = { script = true, style = true, head = true, meta = true, link = true }

--- Decode HTML entities (common ones only)
local function decode_entities(s)
  s = s:gsub('&amp;', '&')
  s = s:gsub('&lt;', '<')
  s = s:gsub('&gt;', '>')
  s = s:gsub('&quot;', '"')
  s = s:gsub('&#39;', "'")
  s = s:gsub('&apos;', "'")
  s = s:gsub('&nbsp;', ' ')
  s = s:gsub('&#(%d+);', function(n) return string.char(tonumber(n)) end)
  s = s:gsub('&#x([%da-fA-F]+);', function(h) return string.char(tonumber(h, 16)) end)
  return s
end

--- Parse attribute string into a table {name = value}
local function parse_attrs(attr_str)
  local attrs = {}
  for name, val in attr_str:gmatch('([%w%-]+)%s*=%s*"([^"]*)"') do
    attrs[name:lower()] = val
  end
  -- Also match single-quoted and unquoted
  for name, val in attr_str:gmatch("([%w%-]+)%s*=%s*'([^']*)'") do
    attrs[name:lower()] = val
  end
  for name, val in attr_str:gmatch('([%w%-]+)%s*=%s*([^%s"\'>]+)') do
    if not attrs[name:lower()] then attrs[name:lower()] = val end
  end
  -- Boolean attributes (no value)
  for name in attr_str:gmatch('([%w%-]+)(?:%s|$)') do
    if not attrs[name:lower()] then attrs[name:lower()] = '' end
  end
  return attrs
end

--- Stream-parse HTML and render directly into buffer using render.lua's machinery.
--- This bypasses DOM construction entirely.
---@param html string
---@param bufnr integer
---@param width integer
function M.parse_into(html, bufnr, width)
  local render = require('browser.render')
  api.nvim_set_option_value('modifiable', true, { buf = bufnr })
  api.nvim_buf_set_lines(bufnr, 0, -1, false, { '' })

  -- Build a minimal node-like interface for render.lua's handlers
  -- We'll construct a lightweight tree by tokenizing first, then calling render functions

  local tokens = {}
  local pos = 1
  local skip_depth = 0

  while pos <= #html do
    if html:sub(pos, pos) == '<' then
      local close = html:find('>', pos, true)
      if not close then break end

      local tag_content = html:sub(pos + 1, close - 1)
      pos = close + 1

      -- Skip comments
      if tag_content:sub(1, 3) == '!--' then
        local comment_end = html:find('-->', pos, true)
        if comment_end then pos = comment_end + 3 end
      -- Skip doctype
      elseif tag_content:sub(1, 1) == '!' then
        -- skip
      else
        -- Parse tag name and attributes
        local is_closing = tag_content:sub(1, 1) == '/'
        local is_self_closing = tag_content:sub(-1) == '/'
        if is_closing then tag_content = tag_content:sub(2) end
        if is_self_closing then tag_content = tag_content:sub(1, -2) end

        -- Remove comments within tags
        tag_content = tag_content:gsub('/%*.-*/', '')

        local tag_name = tag_content:match('^[%w%-]+')
        if tag_name then
          tag_name = tag_name:lower()

          local attr_str = tag_content:sub(#tag_name + 1)
          local attrs = parse_attrs(attr_str)

          -- Handle skip tags
          if SKIP_TAGS[tag_name] and not is_closing then
            skip_depth = skip_depth + 1
          elseif SKIP_TAGS[tag_name] and is_closing then
            skip_depth = math.max(0, skip_depth - 1)
          end

          if skip_depth == 0 then
            tokens[#tokens + 1] = {
              type = 'tag',
              name = tag_name,
              closing = is_closing,
              self_closing = is_self_closing,
              attrs = attrs,
            }
          end
        end
      end
    else
      -- Text content
      local next_tag = html:find('<', pos, true) or (#html + 1)
      local text = html:sub(pos, next_tag - 1)
      pos = next_tag

      if skip_depth == 0 and text ~= '' then
        tokens[#tokens + 1] = {
          type = 'text',
          data = decode_entities(text),
        }
      end
    end
  end

  -- Now replay tokens through render.lua's public rendering functions
  -- We need a shim: create fake DOM nodes that look like gumbo nodes

  local function make_fake_node(tag_name, attrs, children, text_data)
    local node = {
      type = text_data and 'text' or 'element',
      localName = tag_name,
      data = text_data,
      children_list = children or {},
      attrs_tbl = attrs or {},
    }
    -- Shim: childNodes with .length and indexed access
    node.childNodes = setmetatable({}, {
      __index = function(_, k)
        if k == 'length' then return #node.children_list end
        return node.children_list[k]
      end,
    })
    -- Shim: getAttribute
    node.getAttribute = function(_, name) return node.attrs_tbl[name] end
    node.hasAttribute = function(_, name) return node.attrs_tbl[name] ~= nil end
    return node
  end

  -- Build tree from tokens (simple stack-based)
  local stack = {}
  local root_children = {}
  stack[#stack + 1] = { children = root_children, name = 'root' }

  local self_closing_tags = {
    br = true,
    hr = true,
    img = true,
    input = true,
    area = true,
    base = true,
    col = true,
    embed = true,
    source = true,
    track = true,
    wbr = true,
  }

  for _, token in ipairs(tokens) do
    if token.type == 'text' then
      stack[#stack].children[#stack[#stack].children + 1] =
        make_fake_node(nil, nil, nil, token.data)
    elseif token.closing then
      -- Find matching open tag and pop
      for i = #stack, 2, -1 do
        if stack[i].name == token.name then
          -- Pop everything up to and including this tag
          while #stack > i do
            local popped = table.remove(stack)
            local fake = make_fake_node(popped.name, popped.attrs, popped.children)
            stack[#stack].children[#stack[#stack].children + 1] = fake
          end
          break
        end
      end
    else
      if token.self_closing or self_closing_tags[token.name] then
        stack[#stack].children[#stack[#stack].children + 1] =
          make_fake_node(token.name, token.attrs, {})
      else
        stack[#stack + 1] = { children = {}, name = token.name, attrs = token.attrs }
      end
    end
  end

  -- Close any remaining open tags
  while #stack > 1 do
    local popped = table.remove(stack)
    local fake = make_fake_node(popped.name, popped.attrs, popped.children)
    stack[#stack].children[#stack[#stack].children + 1] = fake
  end

  -- Now we have a tree in root_children. Wrap it in a fake body node and render.
  local fake_body = make_fake_node('body', {}, root_children)
  render.render_html_from_dom(fake_body, bufnr, width)
end

return M
