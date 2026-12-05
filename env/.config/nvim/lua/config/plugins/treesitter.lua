-- 语法树：高亮、缩进、折叠（折叠见 options.lua）。
-- 用的是 main 分支（新版 API），安装/更新后的 :TSUpdate 在 plugins/init.lua 的 PackChanged 里。
local ts = require("nvim-treesitter")

ts.setup({
  install_dir = vim.fn.stdpath("data") .. "/site",
})

ts.install({
  -- Neovim 0.12 已包含 Lua、Vim、Vimdoc、Markdown 和 Markdown Inline 解析器。
  -- 这里只保留此配置使用的语言。
  "bash",
  "json",
  "yaml",
  "toml",
  "go",
  "gomod",
  "gosum",
  "gowork",
})

vim.api.nvim_create_autocmd("FileType", {
  callback = function(args)
    pcall(vim.treesitter.start, args.buf)
  end,
})

vim.api.nvim_create_autocmd("FileType", {
  callback = function(args)
    if pcall(vim.treesitter.language.get_lang, vim.bo[args.buf].filetype) then
      vim.bo[args.buf].indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()"
    end
  end,
})
