if vim.fn.has("nvim-0.12") == 0 then
  vim.api.nvim_echo({ { "This configuration requires Neovim 0.12 or newer.", "ErrorMsg" } }, true, {})
  return
end

-- leader 键必须在定义任何 <leader> 快捷键之前设好：映射是在定义那一刻把 <leader> 换成空格的
vim.g.mapleader = " "
vim.g.maplocalleader = "\\"

vim.diagnostic.config({ virtual_text = true })

-- 下面的顺序就是执行顺序
require("config.plugins") -- lua/config/plugins/init.lua：下载插件 + 每个插件的配置
require("config.keymaps")
require("config.options")
require("config.rime").setup() -- 在 blink 之后：要往 blink 上挂钩子
require("config.explain").setup()
require("config.translate_panel").setup()
require("config.dict")

vim.lsp.enable("lua_ls")
vim.lsp.enable("gopls")
vim.lsp.enable("html")
-- rime-ls：markdown 里的中文输入（装好二进制后自动启用）
-- if vim.fn.executable(vim.fn.expand("~/.local/bin/rime_ls")) == 1 then
--   vim.lsp.enable("rime_ls")
-- end
