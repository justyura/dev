-- 模糊查找：文件、文本、buffer、帮助文档……
local telescope = require("telescope")
local builtin = require("telescope.builtin")

telescope.setup({
  defaults = {
    layout_strategy = "horizontal",
    file_ignore_patterns = { ".git/" },
    history = { limit = 100 },
  },
  pickers = {
    -- hidden：也搜点开头的文件和目录（如 env/.config、.zshrc）；.git/ 已被上面的 file_ignore_patterns 排除
    find_files = { theme = "ivy", hidden = true },
    help_tags = { theme = "dropdown" },
    oldfiles = { only_cwd = true },
    diagnostics = { severity = "error" },
  },
})

-- 用 C 写的 fzf 排序算法替换默认的 Lua 版本，大项目里明显更快。
-- 以前只把 telescope-fzf-native 写进了 dependencies，却没有这一行，所以它一直没生效。
telescope.load_extension("fzf")

local map = function(lhs, rhs, desc)
  vim.keymap.set("n", lhs, rhs, { desc = desc })
end

map("<leader>ff", builtin.find_files, "Telescope find files")
map("<leader>fg", builtin.live_grep, "Telescope live grep")
map("<leader>fb", builtin.buffers, "Telescope buffers")
map("<leader>fh", builtin.help_tags, "Telescope help tags")
map("<leader>fo", builtin.oldfiles, "Recent files")
map("<leader>fe", builtin.diagnostics, "Diagnostics")
map("<leader>fc", builtin.git_commits, "Git commits")
map("<leader>ft", "<cmd>Telescope todo-comments<cr>", "Telescope todo-comments")

map("<leader>en", function()
  builtin.find_files({ cwd = vim.fn.stdpath("config") })
end, "Neovim config files")

-- 从 git 仓库根目录找文件；不在 git 仓库里就从当前文件所在目录找
map("<leader>fd", function()
  local current_file = vim.fn.expand("%:p")
  local current_dir = current_file == "" and vim.fn.getcwd() or vim.fn.expand("%:p:h")
  local git_root = vim.fn.systemlist("git -C " .. vim.fn.shellescape(current_dir) .. " rev-parse --show-toplevel")[1]
  builtin.find_files({ cwd = vim.v.shell_error == 0 and git_root or current_dir })
end, "Find files from git root")
