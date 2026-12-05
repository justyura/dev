-- explain：选中几行，让 AI 解释它是做什么的。只读，AI 不会改任何东西。
--
-- 第 1 步（现在）：拿到选区 → 拼出要发给 AI 的提示词 → 在右边的分屏里显示出来。
--   还没有调用 AI。先看清楚「AI 会收到什么」，这是整个插件最关键的部分。
-- 第 2 步（之后）：把提示词通过 curl 发给 Magpie 网关，把回答一边收一边写进分屏。

local M = {}

-- 1. 拿到可视模式下选中的文字和行号
--
-- 在可视模式里：getpos("v") 是选区开始那一端，getpos(".") 是光标所在那一端。
-- 两端谁在前不一定（往上选时光标在前），所以行号要取 min / max。
-- getregion 按当前的可视模式（v 按字符、V 按行、⌃v 按块）把中间的文字取出来。
local function get_selection()
  local start_pos = vim.fn.getpos("v")
  local end_pos = vim.fn.getpos(".")
  local lines = vim.fn.getregion(start_pos, end_pos, { type = vim.fn.mode() })
  return {
    text = table.concat(lines, "\n"),
    first = math.min(start_pos[2], end_pos[2]),
    last = math.max(start_pos[2], end_pos[2]),
  }
end

-- 2. 收集上下文：选中的内容之外，AI 还需要知道它在哪个文件、整个文件长什么样
local function collect_context(sel)
  local buf = vim.api.nvim_get_current_buf()
  local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)

  -- 给整个文件加上行号，这样 AI 回答时可以说「第 12 行」
  local numbered = {}
  for i, line in ipairs(all) do
    numbered[#numbered + 1] = string.format("%4d  %s", i, line)
  end

  return {
    path = vim.fn.expand("%:p:~"), -- ~/personal/dev/... 这种写法，短一些
    filetype = vim.bo[buf].filetype,
    selection = sel,
    file = table.concat(numbered, "\n"),
  }
end

-- 3. 把上下文拼成一段提示词。改这里就能改变 AI 回答的风格
local function build_prompt(ctx)
  return table.concat({
    "你在帮我理解我自己的 Neovim 配置。请用中文解释我选中的这几行：",
    "",
    "- 每一项是做什么的，不写会怎样",
    "- 它来自哪里：Neovim 内置、哪个插件、还是我自己写的；能对上 :help 条目就给出来",
    "- 只解释，不要给我改写后的代码",
    "",
    string.format("文件：%s（%s）", ctx.path, ctx.filetype),
    string.format("选中：第 %d–%d 行", ctx.selection.first, ctx.selection.last),
    "",
    "```" .. ctx.filetype,
    ctx.selection.text,
    "```",
    "",
    "整个文件（供参考）：",
    "```" .. ctx.filetype,
    ctx.file,
    "```",
  }, "\n")
end

-- 4. 在右边开一个临时分屏显示文字
--
-- buftype=nofile：不对应磁盘上的文件，:w 不会写到哪里去
-- bufhidden=wipe：窗口关掉后 buffer 直接删掉，不会堆在 :ls 里
local function open_output(text)
  vim.cmd("botright vnew")
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "关闭解释窗口" })
  return buf
end

function M.explain()
  local sel = get_selection()
  -- 先退出可视模式，否则新开的窗口里还处在可视模式
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "nx", false)
  local prompt = build_prompt(collect_context(sel))
  open_output(prompt)
end

function M.setup()
  -- "x" 是纯可视模式（不含选择模式 "s"）
  vim.keymap.set("x", "<leader>ae", M.explain, { desc = "AI 解释选中的代码" })
end

return M
