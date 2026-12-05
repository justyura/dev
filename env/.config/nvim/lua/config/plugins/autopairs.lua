-- 自动补全括号和引号。以前的 config = true 就等于下面这一行。
-- 以前还有 event = "InsertEnter"（第一次进入插入模式才加载），现在启动时就加载，差别感觉不到。
require("nvim-autopairs").setup({})
