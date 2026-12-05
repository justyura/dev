-- 高亮 TODO 注释；<leader>ft 用 telescope 列出所有 TODO（见 telescope.lua）
require("todo-comments").setup({
  merge_keywords = false,
  keywords = {
    TODO = { icon = " ", color = "info" },
  },
})
