-- translate_panel：左边原文不动，右边开一个分屏显示翻译后的版本，两边一起滚动。
--
-- 关键的设计：右边的每一段译文，占的行数和左边原文一模一样。
--   原文这段注释 3 行，译文也排成 3 行（不够就补空行，太长就把每行排宽一点）。
--   这样左右两边第 N 行永远对应第 N 行，就能直接用 Neovim 自带的两个选项：
--     'scrollbind'  两个窗口一起滚动          :help scrollbind
--     'cursorbind'  两个窗口的光标在同一行    :help cursorbind
--   不需要自己写任何同步滚动的代码。
-- 代码一个字都不动，只有注释 / 文档段落换成中文；注释符号、缩进都照原样保留。
--
-- 用法：<leader>tr 打开/关闭右边的翻译面板。

local tr = require("config.translate")

local M = {}

-- 面板跟着「左边的窗口」走，不跟着某个文件走：
--   左边窗口换了文档（跳到另一个 :help、打开别的文件），右边自动换成新文档的翻译。
-- panels[左边窗口] = { win = 面板窗口, buf = 面板 buffer, src_buf = 左边现在显示的 buffer,
--                      saved = 左边窗口原来的设置, timer = 防抖用的定时器 }
local panels = {}

-------------------------------------------------------------------------------
-- 把一段译文排进刚好 n 行
-------------------------------------------------------------------------------

-- width：想要的宽度（和原文一样宽）；max_width：面板窗口里放得下的宽度
local function fit(zh, n, width, max_width)
  -- 先算「排成 n 行时每行至少要多宽」，再和原文宽度取大的那个，但不能超过窗口
  local total = vim.fn.strdisplaywidth((zh:gsub("\n", "")))
  width = math.min(math.max(width, math.ceil(total / n) + 2), max_width)
  -- 需要折成 k 行的话，让每行差不多长，不要最后一行只剩一两个字
  local k = math.ceil(total / width)
  if k > 1 then
    width = math.min(width, math.ceil(total / k) + 2)
  end
  local lines = tr.wrap(zh, width)
  -- 还是多于 n 行（模型自己分了段）：多出来的接到第 n 行后面
  while #lines > n do
    lines[n] = lines[n] .. lines[n + 1]
    table.remove(lines, n + 1)
  end
  -- 少于 n 行：用空行补齐
  while #lines < n do
    lines[#lines + 1] = ""
  end
  return lines
end

-- 一行注释开头的注释符号：-- 、// 、# 、/* 、块注释中间行的 *
local function comment_marker(rest)
  for _, pat in ipairs({ "^(%-%-+%s?)", "^(//+!?%s?)", "^(#+!?%s?)", "^(/%*+%s?)", "^(%*%s?)" }) do
    local m = rest:match(pat)
    if m then
      return m
    end
  end
  return ""
end

-------------------------------------------------------------------------------
-- 生成右边面板的全部行。行数和原文完全一样
-------------------------------------------------------------------------------

-- 代码里的一段注释：每行保留自己原来的缩进和注释符号，只把文字换掉
local function code_lines(src, c, zh, max_width)
  local rows = {} -- 这段里要放译文的行（---@ 这种注解行原样保留，不放译文）
  for r = c.first, c.last do
    if not src[r + 1]:match("^%s*%-%-%-%s*@") then
      rows[#rows + 1] = r
    end
  end
  local out = {}
  for r = c.first, c.last do
    out[r] = src[r + 1]
  end
  if #rows == 0 then
    return out
  end

  local prefix = vim.fn.strdisplaywidth(src[c.first + 1]:sub(1, c.indent)) + 4
  local texts = fit(zh, #rows, math.max(30, (c.width or 78) - 4), max_width - prefix)
  for i, r in ipairs(rows) do
    local line = src[r + 1]
    -- 第一行的注释可能跟在代码后面（x = 1 -- 说明）：注释前面的部分原样保留
    local col = r == c.first and c.indent or #line:match("^%s*")
    local before, rest = line:sub(1, col), line:sub(col + 1)
    local tail = rest:match("%s*%*/%s*$") and " */" or "" -- 块注释的结尾符号也保留
    out[r] = (before .. comment_marker(rest) .. texts[i]):gsub("%s+$", "") .. tail
  end
  return out
end

-- 正文的一段：保留缩进。:help 里行尾的 *标签* 和代码块开头的 > 也要保留，
-- 不然右边的高亮（标签颜色、代码块颜色）就和左边对不上了
local function prose_lines(src, c, zh, is_help, max_width)
  local n = c.last - c.first + 1
  -- 以 < 开头的行（代码块结束）：< 在 help 里隐藏不占位，右边也照样带上，缩进才对得齐
  local ws = src[c.first + 1]:match("^<?%s*")
  local texts = fit(zh, n, math.max(30, c.width or 78), max_width - (c.pad or #ws) - 1)
  local out = {}
  for i, t in ipairs(texts) do
    -- 每行用它自己原来的缩进（可能带着 <，也可能没有）
    local own = (src[c.first + i] or ""):match("^<?%s*")
    out[c.first + i - 1] = t == "" and "" or own .. t
  end
  -- 悬挂缩进的条目（-t {tag}   A tag...）：第一行原样保留条目名，续行对齐到说明那一列
  if c.lead then
    local cont = string.rep(" ", c.pad)
    for i, t in ipairs(texts) do
      out[c.first + i - 1] = i == 1 and c.lead .. t or (t == "" and "" or cont .. t)
    end
  end
  -- 「说明 + 空白 + 引用」的一行：译文后面补空格到引用原来那一列，再接上原样的引用
  if c.tail then
    local line = out[c.first]
    local w = vim.fn.strdisplaywidth(line)
    out[c.first] = line .. string.rep(" ", math.max(1, c.tail_col - w)) .. c.tail
    return out -- 引用已经原样带上了，不用再补标签
  end
  if is_help then
    local tags = {}
    for r = c.first, c.last do
      for tag in (" " .. src[r + 1]):gmatch("%s(%*[^%s%*]+%*)") do
        tags[#tags + 1] = tag
      end
    end
    if #tags > 0 then
      out[c.first] = out[c.first] .. "  " .. table.concat(tags, " ")
    end
    local marker = src[c.last + 1]:match("%s(>%w*)$") or src[c.last + 1]:match("^(>%w*)$")
    if marker then
      out[c.last] = out[c.last] == "" and marker or out[c.last] .. " " .. marker
    end
  end
  return out
end

-- 两段原文有多像：新段的词里有几成在旧段里出现过
local function similarity(a, b)
  local seen, total, hit = {}, 0, 0
  for w in b:lower():gmatch("%w+") do
    seen[w] = true
  end
  for w in a:lower():gmatch("%w+") do
    total = total + 1
    hit = hit + (seen[w] and 1 or 0)
  end
  return total == 0 and 0 or hit / total
end

-- 上一次显示过的译文里，找位置重叠、原文也差不多的那一段（编辑时用：新译文回来之前先顶着用旧的）。
-- 要看原文像不像：新插进来的一行和旁边那段位置重叠，但内容完全不同，不能拿那段的译文
local function stale_for(shown, c)
  for _, s in ipairs(shown or {}) do
    if s.first <= c.last and c.first <= s.last and similarity(c.text, s.text) >= 0.5 then
      return s.zh
    end
  end
end

-- 返回右边每一行的内容，以及这次用到的译文（下次编辑时当「旧译文」）
local function build(src_buf, chunks, max_width, prev_shown)
  local src = vim.api.nvim_buf_get_lines(src_buf, 0, -1, false)
  local ft = vim.bo[src_buf].filetype
  local prose = tr.is_prose(src_buf)

  -- 先整份照抄原文，再把有译文的段换掉
  local out = {}
  for i, l in ipairs(src) do
    out[i - 1] = l
  end
  local shown = {}
  for _, c in ipairs(chunks) do
    -- 正在编辑的段：文字变了，缓存里没有。新译文回来之前先用这个位置上的旧译文，
    -- 不然右边会先变回英文、过一会儿又变成中文，来回闪
    local zh = tr.cached(c.text) or stale_for(prev_shown, c)
    if zh then
      shown[#shown + 1] = { first = c.first, last = c.last, text = c.text, zh = zh }
      local repl = prose and prose_lines(src, c, zh, ft == "help", max_width) or code_lines(src, c, zh, max_width)
      for r, l in pairs(repl) do
        out[r] = l
      end
    end
  end

  local lines = {}
  for i = 0, #src - 1 do
    lines[i + 1] = out[i]
  end
  return lines, shown
end

-------------------------------------------------------------------------------
-- 面板本身
-------------------------------------------------------------------------------

local function refresh(p, src_buf, chunks)
  -- 翻译回来时左边可能已经换了文档：旧文档的结果不要画上去
  if p.src_buf ~= src_buf or not vim.api.nvim_buf_is_valid(p.buf) then
    return
  end
  -- 面板里文字区的宽度：窗口宽度减掉左边栏（行号、标记列）
  local max_width = 80
  if vim.api.nvim_win_is_valid(p.win) then
    max_width = vim.api.nvim_win_get_width(p.win) - vim.fn.getwininfo(p.win)[1].textoff
  end
  local lines, shown = build(src_buf, chunks, max_width, p.shown)
  p.shown = shown
  -- 只改真正变了的行：整份替换会让窗口重画、视图跳一下
  local old = vim.api.nvim_buf_get_lines(p.buf, 0, -1, false)
  vim.bo[p.buf].modifiable = true
  if #old ~= #lines then
    vim.api.nvim_buf_set_lines(p.buf, 0, -1, false, lines)
  else
    for i, l in ipairs(lines) do
      if old[i] ~= l then
        vim.api.nvim_buf_set_lines(p.buf, i - 1, i, false, { l })
      end
    end
  end
  vim.bo[p.buf].modifiable = false
end

-- 只重新排版、不发请求：插入模式里打字时用，让右边的行数一直跟左边对齐
local function relayout(p)
  local chunks = tr.get_chunks(p.src_buf)
  refresh(p, p.src_buf, chunks or {})
end

-- 切段 + 翻译（有缓存的立刻显示，没缓存的每回来一批刷新一次）
local function translate(p)
  local src_buf = p.src_buf
  local chunks, err = tr.get_chunks(src_buf)
  if not chunks then
    refresh(p, src_buf, {}) -- 没法切段（比如没有 treesitter 解析器）：右边就照抄原文
    return vim.notify("translate: " .. err, vim.log.levels.WARN)
  end
  refresh(p, src_buf, chunks)
  tr.translate_texts(tr.texts_near_cursor(chunks), function()
    refresh(p, src_buf, chunks)
  end, function(n_new, failed)
    refresh(p, src_buf, chunks)
    if failed then
      vim.notify("translate: 有一批失败了：" .. failed, vim.log.levels.WARN)
    elseif n_new > 0 and p.src_buf == src_buf then
      vim.notify(string.format("translate: 新翻译 %d 段", n_new))
    end
  end)
end

-- 两边每一行要在屏幕上的同一个高度，并且绑在一起滚动。
-- 注意：窗口选项属于「这个窗口里的这个 buffer」。左边换了文档，这些设置就换成新文档自己的了，
-- 所以每次换文档（attach）都要重新设一遍，不能只在打开面板时设一次。
local function bind(p)
  for _, w in ipairs({ p.src_win, p.win }) do
    vim.wo[w].wrap = false -- 左边一行太长折成两行，右边就会错开一行
    vim.wo[w].signcolumn = "yes" -- 标记列在 auto 时有标记才出现，左右会不一样宽
    vim.wo[w].scrollbind = true -- 一起滚动
    vim.wo[w].cursorbind = true -- 光标在同一行
  end
  -- 左边栏（行号、折叠列）设成一样宽
  for _, opt in ipairs({ "number", "relativenumber", "numberwidth", "foldcolumn", "list", "conceallevel" }) do
    vim.wo[p.win][opt] = vim.wo[p.src_win][opt]
  end
  vim.wo[p.win].foldenable = false
end

-- 让面板显示 src_buf 的翻译：第一次打开、左边换了文档，都走这里
local function attach(p, src_buf)
  p.src_buf = src_buf
  p.shown = nil -- 换了文档，旧文档的译文不能拿来顶
  pcall(vim.api.nvim_buf_set_name, p.buf, "中文://" .. vim.fn.bufname(src_buf))
  -- 先放一份原文（行数对齐），再设文件类型：右边就有和左边一样的语法高亮
  refresh(p, src_buf, {})
  vim.bo[p.buf].filetype = vim.bo[src_buf].filetype
  vim.bo[p.buf].tabstop = vim.bo[src_buf].tabstop
  bind(p)
  -- 换了文档，两边的滚动位置要重新对齐一次（:syncbind 以当前窗口为准）
  vim.api.nvim_win_call(p.src_win, function()
    vim.cmd("syncbind")
  end)
  translate(p)
end

local function close(src_win)
  local p = panels[src_win]
  if p and vim.api.nvim_buf_is_valid(p.buf) then
    vim.api.nvim_buf_delete(p.buf, { force = true }) -- 触发下面的 BufWipeout，恢复左边窗口
  end
  panels[src_win] = nil
end

local function open(src_win)
  local src_buf = vim.api.nvim_win_get_buf(src_win)
  -- 在右边开一个新窗口，放一个临时 buffer
  vim.cmd("rightbelow vnew")
  local p = { src_win = src_win, win = vim.api.nvim_get_current_win(), buf = vim.api.nvim_get_current_buf() }
  vim.bo[p.buf].buftype = "nofile"
  vim.bo[p.buf].bufhidden = "wipe"
  vim.bo[p.buf].swapfile = false
  panels[src_win] = p

  -- 记下左边窗口原来的设置，关面板时恢复
  p.saved = { wrap = vim.wo[src_win].wrap, signcolumn = vim.wo[src_win].signcolumn }
  vim.api.nvim_set_current_win(src_win) -- 光标回到左边的原文

  vim.keymap.set("n", "q", function()
    close(src_win)
  end, { buffer = p.buf, desc = "关闭翻译面板" })

  -- 面板关掉（:q、q、<leader>tr）时，左边窗口解除绑定、恢复原来的设置
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = p.buf,
    once = true,
    callback = function()
      panels[src_win] = nil
      if vim.api.nvim_win_is_valid(src_win) then
        vim.wo[src_win].scrollbind = false
        vim.wo[src_win].cursorbind = false
        vim.wo[src_win].wrap = p.saved.wrap
        vim.wo[src_win].signcolumn = p.saved.signcolumn
      end
    end,
  })

  attach(p, src_buf)
end

function M.toggle()
  local win = vim.api.nvim_get_current_win()
  if panels[win] then
    return close(win) -- 在原文窗口里按：关掉它的面板
  end
  for src_win, p in pairs(panels) do
    if p.win == win then
      return close(src_win) -- 在面板里按：也是关掉
    end
  end
  open(win)
end

function M.setup()
  vim.keymap.set("n", "<leader>tr", M.toggle, { desc = "右边分屏显示中文翻译（打开/关闭）" })
  vim.api.nvim_create_user_command(
    "Translate",
    M.toggle,
    { desc = "右边分屏显示中文翻译（打开/关闭）" }
  )

  local group = vim.api.nvim_create_augroup("translate_panel", { clear = true })

  -- 左边窗口换了文档：右边跟过去。BufWinEnter = 某个 buffer 被放进了某个窗口
  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = group,
    callback = function(ev)
      -- schedule：等这次切换全部完成（文件类型、:help 的设置都弄好）再处理
      vim.schedule(function()
        for src_win, p in pairs(panels) do
          if
            vim.api.nvim_win_is_valid(src_win)
            and vim.api.nvim_win_get_buf(src_win) == ev.buf
            and p.src_buf ~= ev.buf
          then
            attach(p, ev.buf)
          end
        end
      end)
    end,
  })

  -- 插入模式里打字：只重新排版（很快，不调模型），右边行数跟着左边变，不会错开
  vim.api.nvim_create_autocmd("TextChangedI", {
    group = group,
    callback = function(ev)
      for _, p in pairs(panels) do
        if p.src_buf == ev.buf then
          if p.layout_timer then
            p.layout_timer:stop()
          end
          p.layout_timer = vim.defer_fn(function()
            if p.src_buf == ev.buf and vim.api.nvim_buf_is_valid(p.buf) then
              relayout(p)
            end
          end, 150)
        end
      end
    end,
  })

  -- 左边改了内容：停顿一下再重新翻译变了的段
  vim.api.nvim_create_autocmd({ "TextChanged", "InsertLeave" }, {
    group = group,
    callback = function(ev)
      for _, p in pairs(panels) do
        if p.src_buf == ev.buf then
          if p.timer then
            p.timer:stop()
          end
          p.timer = vim.defer_fn(function()
            if p.src_buf == ev.buf then
              translate(p)
            end
          end, 800)
        end
      end
    end,
  })

  -- 左边的窗口关了：面板也关掉
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    callback = function(ev)
      local win = tonumber(ev.match)
      if panels[win] then
        vim.schedule(function()
          close(win)
        end)
      end
    end,
  })
end

return M
