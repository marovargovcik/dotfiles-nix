vim.opt.number = true
vim.opt.relativenumber = true
vim.opt.scrolloff = 8
-- Colors LSP semantic tokens like their treesitter captures, so the two layers
-- do not visibly swap while a server recomputes its tokens after a save.
vim.cmd.colorscheme('catppuccin')
vim.opt.completeopt = { 'menuone', 'noselect', 'popup' }
vim.opt.statusline = "%!v:lua.require'statusline'.render()"

-- cw/cW as dw/yw, not Vi's special-cased ce/cE behavior (:help cpo-_).
vim.opt.cpoptions:remove('_')

-- Plugins and treesitter parsers: home/neovim.nix.

-- Highlighting is Neovim's own and has to be started per filetype.
local treesitter_languages = { 'python', 'javascript', 'typescript', 'html', 'css', 'scala' }
vim.api.nvim_create_autocmd('FileType', {
  pattern = treesitter_languages,
  -- pcall: without a parser start() throws and would abort the other FileType
  -- handlers, LSP attach included.
  callback = function() pcall(vim.treesitter.start) end,
})

-- A project's language servers are its own: its devShell puts them on PATH and
-- its committed .nvim.lua configures and enables them, and sets up format on
-- save. Neovim asks before running that file the first time and after each
-- change (:help exrc, :trust). Read once, from the directory nvim starts in.
vim.o.exrc = true

-- Whatever servers a project starts get the same keys and completion.
vim.api.nvim_create_autocmd('LspAttach', {
  callback = function(ev)
    vim.keymap.set('n', 'gd', vim.lsp.buf.definition, { buffer = ev.buf })

    local client = assert(vim.lsp.get_client_by_id(ev.data.client_id))
    if client:supports_method('textDocument/completion') then
      vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
    end
  end,
})

require('fzf-lua').setup({})
vim.keymap.set('n', '<leader>f', '<cmd>FzfLua files<cr>')
vim.keymap.set('n', '<leader>g', '<cmd>FzfLua live_grep<cr>')
vim.keymap.set('n', '<leader>b', '<cmd>FzfLua buffers<cr>', { desc = 'Open buffers (currently loaded)' })
vim.keymap.set('n', '<leader>r', '<cmd>FzfLua oldfiles<cr>', { desc = 'Recently opened files (MRU)' })
vim.keymap.set(
  'n',
  '<leader>q',
  '<cmd>FzfLua diagnostics_workspace<cr>',
  { desc = 'Diagnostics (project-wide, fuzzy)' }
)

vim.keymap.set('n', '<leader>dd', '<cmd>DiffviewOpen<cr>', { desc = 'Diff: uncommitted changes' })
-- origin/HEAD is the remote's default branch; three dots diff from the merge base.
-- --imply-local shows the right-hand side as the working files, so they stay
-- editable and LSP attaches.
vim.keymap.set(
  'n',
  '<leader>dp',
  '<cmd>DiffviewOpen origin/HEAD...HEAD --imply-local<cr>',
  { desc = 'Diff: this branch against the default branch (PR view)' }
)
vim.keymap.set('n', '<leader>dh', '<cmd>DiffviewFileHistory %<cr>', { desc = 'Diff: history of this file' })
vim.keymap.set('n', '<leader>dc', '<cmd>DiffviewClose<cr>', { desc = 'Diff: close' })
