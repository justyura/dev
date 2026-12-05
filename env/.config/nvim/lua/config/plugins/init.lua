-- 插件：用 Neovim 0.12 自带的 vim.pack 管理（:help vim.pack）
--
-- 分两步，都写在明面上：
--   1. vim.pack.add：把插件 git clone 到 ~/.local/share/nvim/site/pack/core/opt/，
--      再 :packadd 进 runtimepath。之后 require("xxx") 就能找到它。
--   2. require 下面的每个文件：调用插件的 setup()、定义快捷键。
--
-- 版本记录在 ~/.config/nvim/nvim-pack-lock.json（和 git 一起管理）。
-- 常用命令：
--   :lua vim.pack.update()        检查更新，弹出的缓冲区里 :w 确认、:q 放弃
--   :lua vim.pack.del({ "名字" })  删掉一个插件（同时也要从下面的列表里删掉）

-- 安装/更新后要执行的命令（lazy.nvim 里的 build = ...）。
-- 必须在 vim.pack.add 之前定义，否则第一次安装时事件已经发过了。
vim.api.nvim_create_autocmd("PackChanged", {
  group = vim.api.nvim_create_augroup("pack_build", { clear = true }),
  callback = function(ev)
    local name, kind = ev.data.spec.name, ev.data.kind
    if kind ~= "install" and kind ~= "update" then
      return
    end

    -- telescope-fzf-native 是 C 写的，要 make 出 .so 才能用
    if name == "telescope-fzf-native.nvim" then
      vim.system({ "make" }, { cwd = ev.data.path }):wait()
    end

    -- treesitter 更新后，已安装的语法解析器也要跟着更新
    -- 这里要调用插件自己的命令，所以先确保它已经加载
    if name == "nvim-treesitter" and kind == "update" then
      if not ev.data.active then
        vim.cmd.packadd("nvim-treesitter")
      end
      vim.cmd("TSUpdate")
    end
  end,
})

local gh = function(repo)
  return "https://github.com/" .. repo
end

vim.pack.add({
  -- 被别的插件依赖的库：lazy.nvim 里写在 dependencies，这里要自己列出来
  gh("nvim-lua/plenary.nvim"), -- telescope、todo-comments 用
  gh("nvim-mini/mini.nvim"), -- render-markdown 用它的图标

  -- 语法树
  { src = gh("nvim-treesitter/nvim-treesitter"), version = "main" },

  -- 模糊查找
  { src = gh("nvim-telescope/telescope.nvim"), version = vim.version.range("0.2") },
  gh("nvim-telescope/telescope-fzf-native.nvim"),

  -- 补全：blink 只在打了版本号 tag 的提交上才能下载预编译的模糊匹配库
  { src = gh("saghen/blink.cmp"), version = vim.version.range("1") },
  gh("rafamadriz/friendly-snippets"), -- blink 发现它在 runtimepath 里就会自动读取

  -- 其他
  gh("windwp/nvim-autopairs"),
  gh("folke/todo-comments.nvim"),
  gh("MeanderingProgrammer/render-markdown.nvim"),
})

-- 第 2 步：每个插件的配置。顺序就是执行顺序
require("config.plugins.treesitter")
require("config.plugins.telescope")
require("config.plugins.blink")
require("config.plugins.autopairs")
require("config.plugins.todo")
require("config.plugins.markdownrender")
