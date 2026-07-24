--- browser.nvim plugin entry point
--- Provides :BrowserOpen and :BrowserRender commands

if vim.g.loaded_browser_nvim then return end
vim.g.loaded_browser_nvim = true

--- Open HTML in a new browser buffer
---@param opts table {args: string}
vim.api.nvim_create_user_command('BrowserOpen', function(opts)
  local arg = vim.trim(opts.args)
  if arg == '' then
    vim.notify('Usage: :BrowserOpen <file.html | URL>', vim.log.levels.INFO)
    return
  end

  -- Check if arg looks like a file path
  local stat = vim.uv.fs_stat(arg)
  if stat and stat.type == 'file' then
    require('browser').open_file(arg)
  else
    -- Assume URL: fetch with curl and render
    vim.notify('Fetching ' .. arg .. '...', vim.log.levels.INFO)
    vim.system({ 'curl', '-sL', arg }, {}, function(result)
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
        function() require('browser').open_html(html, { title = arg, base_url = arg }) end
      )
    end)
  end
end, {
  nargs = 1,
  complete = 'file',
  desc = 'Open HTML file or URL in browser buffer',
})

--- Render current buffer contents as HTML
vim.api.nvim_create_user_command('BrowserRender', function()
  local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
  local html = table.concat(lines, '\n')
  vim.cmd('new')
  require('browser').open_html(html, {
    winid = vim.api.nvim_get_current_win(),
    title = '[rendered]',
  })
end, {
  desc = 'Render current buffer as HTML in a new browser buffer',
})
