-- translate：翻译的底层工作，给 translate_panel.lua（<leader>tr，右边分屏的翻译）用。
-- 只翻英文的注释、文档段落，代码不翻译。
--
-- 做四件事：把文件切成段、把没翻过的段发给模型、存取翻译缓存、把译文按显示宽度折行。
-- 有缓存：每段原文算一个 sha256，译文存在 ~/.cache/nvim/translate.json。
--   同一段英文只翻译一次；关掉再打开、换个文件遇到同样的注释，都直接用缓存，不再调用模型。

local ai = require("config.ai")

local M = {}

local cache_path = vim.fn.stdpath("cache") .. "/translate.json"
local cache -- 第一次用到时才从磁盘读

-------------------------------------------------------------------------------
-- 缓存
-------------------------------------------------------------------------------

local function cache_load()
  if cache then
    return cache
  end
  local f = io.open(cache_path, "r")
  if f then
    local ok, data = pcall(vim.json.decode, f:read("*a"))
    f:close()
    cache = ok and type(data) == "table" and data or {}
  else
    cache = {}
  end
  return cache
end

local function cache_save()
  local f = io.open(cache_path, "w")
  if f then
    f:write(vim.json.encode(cache))
    f:close()
  end
end

-------------------------------------------------------------------------------
-- 第 1 步：把文件切成「段」。每段 = { first, last（行号，从 0 开始）, indent, text }
-------------------------------------------------------------------------------

-- 值得翻译：有一点英文（至少一个 3 个字母以上的单词），而且还没有中文
local function worth_translating(text)
  return text:find("%a%a%a") ~= nil and text:find("[\228-\233][\128-\191][\128-\191]") == nil
end

-- 去掉注释符号：-- // # /* */ 开头的 * 、 Lua 的 ---@ 注解整行跳过
local function strip_comment(line)
  line = vim.trim(line)
  if line:match("^%-%-%-?%s*@") then
    return "" -- ---@param 这种类型注解，翻了也没用
  end
  line = line:gsub("^%-%-+%s?", ""):gsub("^//+!?%s?", ""):gsub("^#+!?%s?", "")
  line = line:gsub("^/%*+%s?", ""):gsub("%s?%*+/$", ""):gsub("^%*%s?", "")
  return line
end

-- 代码文件：用 treesitter 找出所有注释节点。不同语言节点名不同
-- （comment、line_comment、block_comment……），所以只看名字里带不带 comment。
local function code_chunks(buf)
  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  if not ok or not parser then
    return nil, "这个文件类型没有 treesitter 解析器，找不到注释"
  end
  parser:parse(true) -- true：连嵌入的语言也解析（比如 markdown 里的代码块）

  local nodes = {}
  parser:for_each_tree(function(tree)
    local function walk(node)
      if node:type():find("comment") then
        nodes[#nodes + 1] = node
        return
      end
      for child in node:iter_children() do
        walk(child)
      end
    end
    walk(tree:root())
  end)
  table.sort(nodes, function(a, b)
    return a:start() < b:start()
  end)

  -- 连续几行的单行注释（// a \n // b）合成一段，一起翻译才通顺
  local chunks = {}
  for _, node in ipairs(nodes) do
    local sr, sc, er = node:range()
    local prev = chunks[#chunks]
    if prev and sr <= prev.last then
      -- 和上一段重叠：嵌入的语言树（比如注释里的 TODO 解析器）又报了一次同一个注释，跳过
    elseif prev and sr == prev.last + 1 and sc == prev.indent then
      prev.last = er
    else
      chunks[#chunks + 1] = { first = sr, last = er, indent = sc }
    end
  end

  for _, c in ipairs(chunks) do
    local lines = vim.api.nvim_buf_get_lines(buf, c.first, c.last + 1, false)
    for i, l in ipairs(lines) do
      -- 注释可能在代码后面（x = 1 -- 说明），第一行只取注释开始之后的部分
      lines[i] = strip_comment(i == 1 and l:sub(c.indent + 1) or l)
    end
    c.text = vim.trim(table.concat(lines, "\n"))
    -- 译文要和注释对齐，得按「显示宽度」算缩进：一个 tab 是 1 个字节，却占 tabstop 格
    local first_line = vim.api.nvim_buf_get_lines(buf, c.first, c.first + 1, false)[1]
    c.pad = vim.fn.strdisplaywidth(first_line:sub(1, c.indent))
    c.width = 0
    for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, c.first, c.last + 1, false)) do
      c.width = math.max(c.width, vim.fn.strdisplaywidth(l) - c.pad)
    end
  end
  return chunks
end

-- 发给模型之前先把排版用的东西去掉，模型只看到干净的句子：
--   :help 里居中用的一长串空格、标题行右边的 *标签*（跳转目标，翻译了反而找不到）
local function clean_prose(line, is_help)
  if is_help then
    -- 标签前后必须是空白：不然路径 "pack/*/start/*" 里的 */start/* 也会被当成标签删掉。
    -- 前后各补一个空格，这样行首、行尾的标签也满足「前后是空白」
    line = (" " .. line .. " "):gsub("%s%*[^%s%*]+%*%f[%s]", " ")
  end
  return (vim.trim(line):gsub("%s%s+", " "))
end

-- ====、---- 这种只有符号的分隔线：不翻译，而且要把上下两段分开
local function is_separator(line)
  local t = vim.trim(line)
  return #t >= 3 and t:match("^[=%-~_*]+$") ~= nil
end

-- 排好版的字符画、对齐成几列的表格：重新折行会把它弄乱，整行不翻译
--   +-----+       边框
--   | file  |     以「| 」开头的框（:help 的 |标签| 后面没有空格，不会误判）
--   aaa   bbb   ccc   中间有两处以上 3 个空格的对齐空隙
local function is_preformatted(line)
  if line:find("%+%-%-%-") or line:find("%-%-%-%+") or line:match("^%s*|%s") then
    return true
  end
  local _, gaps = vim.trim(line):gsub("%S%s%s%s+%S", "")
  return gaps >= 2
end

-- 一行能不能拆成「说明 + 空白 + 引用」：
--   - Job control                     |job-control|
--   New Features                                                   *nvim-features*
-- 空白是 tab 或 3 个以上空格；右边只有 |标签|、*标签*、`代码`、'选项' 这类引用，没有要翻译的字。
-- 能拆就返回 说明、引用开始的那一列、引用本身
local function ref_tail(line, enabled)
  if not enabled then
    return nil
  end
  local cell, gap, tail = line:match("^(%s*%S.-%S)( %s%s+)(%S.*)$")
  local cell2, gap2, tail2 = line:match("^(%s*%S.-%S?)(%s*\t%s*)(%S.*)$")
  if cell2 and (not cell or #cell2 < #cell) then
    cell, gap, tail = cell2, gap2, tail2
  end
  if not cell then
    return nil
  end
  local rest = tail:gsub("|[^|%s]+|", ""):gsub("%*[^%*%s]+%*", ""):gsub("`[^`]+`", ""):gsub("'[%w_]+'", "")
  if vim.trim(rest) ~= "" or not cell:match("%a%a") then
    return nil
  end
  return cell, vim.fn.strdisplaywidth(cell .. gap), tail
end

-- markdown / 纯文本：按空行分段；``` 代码块整个跳过
local function prose_chunks(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local chunks, cur, in_fence = {}, nil, false

  local function flush()
    if cur then
      cur.text = table.concat(cur.lines, "\n")
      chunks[#chunks + 1] = cur
      cur = nil
    end
  end

  -- :help 文档的代码块写法不一样：上一行以 > 或 >lua 结尾，代码缩进，
  -- 遇到以 < 开头的行、或者不缩进的行就结束（:help help-writing）
  local is_help = vim.bo[buf].filetype == "help"
  -- 这份文档的行宽：有 'textwidth' 就用它（:help 是 78），没有就按 80 算
  local wrap_width = vim.bo[buf].textwidth > 0 and vim.bo[buf].textwidth or 80
  -- man 手册没有 textwidth：它是按打开时的窗口宽度排版的。不能取最长的行（表格、长命令会超出），
  -- 取「九成的行都不超过」的那个宽度，正文段落的行基本都排到这个宽度附近
  local is_man = vim.bo[buf].filetype == "man"
  if is_man then
    local widths = {}
    for _, l in ipairs(lines) do
      if l:match("%S") then
        widths[#widths + 1] = vim.fn.strdisplaywidth(l)
      end
    end
    table.sort(widths)
    wrap_width = widths[math.max(1, math.floor(#widths * 0.9))] or 80
  end
  local in_help_code = false

  for i, line in ipairs(lines) do
    local row = i - 1
    if in_help_code then
      if line:match("^<") or (line ~= "" and not line:match("^%s")) then
        in_help_code = false
        line = line:gsub("^<", "") -- < 后面可能还跟着正文（< 在 help 里是隐藏的，不占位置）
      else
        line = "" -- 代码块里的行当作空行：不翻译，也能把前后两段分开
      end
    end

    -- 行尾的 > 只是「下面是代码块」的标记：去掉它，这一行照普通正文处理（该不该接上一行，
    -- 和别的行一样判断），处理完再进入代码块。
    -- 注意括号：Lua 里 and 比 or 优先，不加括号的话后半句对 markdown 也生效
    local enter_code = false
    if is_help and (line:match("%s>%w*$") or line:match("^>%w*$")) then
      line = line:gsub("%s*>%w*$", "")
      enter_code = true
    end

    if line:match("^%s*```") or line:match("^%s*~~~") then
      flush()
      in_fence = not in_fence
    elseif in_fence or vim.trim(line) == "" or is_separator(line) or is_preformatted(line) then
      flush()
    elseif line:match("^#") then
      flush() -- 标题自己单独一段
      chunks[#chunks + 1] = { first = row, last = row, indent = 0, text = line }
    elseif clean_prose(line, is_help) == "" then
      flush() -- 只有一个 *标签* 的行（居中放在段落上方）：去掉标签就空了，当作分段
    else
      local cell, tail_col, tail = ref_tail(line, is_help or is_man)
      if cell then
        -- 「说明 + 很多空格 + 引用」的一行（- Job control      |job-control|）：只翻左边的说明，
        -- 右边的引用原样保留、留在原来那一列，表格才对得齐
        flush()
        local ws = line:match("^%s*")
        local pad = vim.fn.strdisplaywidth(ws)
        chunks[#chunks + 1] = {
          first = row,
          last = row,
          indent = #ws,
          pad = pad,
          width = vim.fn.strdisplaywidth(cell) - pad,
          text = clean_prose(cell, is_help),
          tail = tail,
          tail_col = tail_col,
        }
      else
        -- :help 里缩进变了就是另一部分：顶格的条目名（v:argf）下面跟着缩进的说明，不能合成一段
        -- man 也一样：顶格/少缩进的选项名（--verbose）下面跟着多缩进的说明
        -- 例外：列表项的续行对齐到项目符号后面那一列（"- Vim's internal..." 下一行 "  not exposed..."），
        -- 那是同一个列表项，不能拆开
        local ws_w = vim.fn.strdisplaywidth(line:match("^%s*"))
        local item_cont = cur and cur.item_col == ws_w
        if (is_help or is_man) and cur and not cur.lead and not item_cont and #line:match("^%s*") ~= cur.indent then
          flush()
        elseif cur and cur.lead and cur.last ~= nil and #line:match("^%s*") ~= cur.indent then
          flush()
        end
        local text = clean_prose(line, is_help)
        -- 行中间有 tab 的是表格的一行（"yes"<Tab>make a copy...）
        local is_row = line:sub(#line:match("^%s*") + 1):find("\t") ~= nil

        -- 「悬挂缩进」的条目：左边是条目名，空几格后是说明，说明的续行对齐到说明那一列
        --   -t {tag}        A tag.  "tag" is looked up in the tags file, the associated
        --                   file becomes the current file, and the associated command is
        -- 条目名（lead）原样保留，只翻译说明；说明和它的续行合成一段，译文从说明那一列开始。
        local lead = (is_help or is_man) and line:match("^(%s*%S.-%S?[ \t][ \t]+)%S")
        local next_ws = (lines[i + 1] or ""):match("^%s*")
        -- help 里 `-`、|tag|、*tag* 的符号是隐藏的，屏幕上不占位置，算宽度时去掉
        local lead_w = lead and vim.fn.strdisplaywidth(is_help and lead:gsub("[`|*]", "") or lead)
        -- 下一行对齐到说明那一列，就是悬挂缩进；只有一行的条目（下一行是空行）看不出对齐，
        -- 就只认以 - 开头的选项名（man 里的 -C      Force multi-column output）
        local next_line = lines[i + 1] or ""
        local aligned = next_line:match("%S") and vim.fn.strdisplaywidth(next_ws) == lead_w
        local lone_option = not next_line:match("%S") and lead and vim.trim(lead):match("^%-%S") ~= nil
        if lead and (aligned or lone_option) and lead_w > vim.fn.strdisplaywidth(line:match("^%s*")) then
          flush()
          cur = {
            first = row,
            indent = #next_ws, -- 续行的缩进：下一行缩进一样才接进来
            pad = lead_w,
            lead = lead,
            lines = {},
          }
          text = clean_prose(line:sub(#lead + 1), is_help)
          is_row = false
        end

        -- 这一行是不是上一行的「续行」：原文里的换行只是为了不超过行宽，那种要接回去，
        -- 让译文按自己的宽度重新排。判断标准：上一行之所以换行，是因为这一行的第一个词放不下了，
        -- 也就是「上一行 + 空格 + 第一个词」超过行宽。目录、标题、短的列表项后面明明还放得下，
        -- 却换了行，说明是作者有意分开的，要保持各自一行。
        local first_word = line:match("^%s*(%S+)") or ""
        local joinable = cur ~= nil
          and cur.last ~= nil
          and (cur.prev_width or 0) + 1 + vim.fn.strdisplaywidth(first_word) > wrap_width - 2
          and not is_row
          and not cur.last_is_row
          and not text:match("^[-*+] ")
          and not text:match("^%d+[.)] ")

        -- 不是续行就另起一段：每个列表项、每行目录都是单独的一段、单独翻译。
        -- 这样译文一定落在原来那一行，不用指望模型「保持原来的换行」
        if cur and cur.last ~= nil and not joinable then
          flush()
        end
        if not cur then
          -- pad：缩进的显示宽度（:help 用 tab 缩进，3 个 tab 是 3 个字节，却占 24 格）
          local ws = line:match("^%s*")
          cur = { first = row, indent = #ws, pad = vim.fn.strdisplaywidth(ws), lines = {} }
          -- 列表项：记下项目符号后面文字开始的那一列，续行缩进到这一列就算同一项
          local marker = text:match("^[-*+] ") or text:match("^%d+[.)] ")
          if marker then
            cur.item_col = cur.pad + #marker
          end
        end
        cur.last = row
        cur.width = math.max(cur.width or 0, vim.fn.strdisplaywidth(line) - cur.pad)
        cur.last_is_row = is_row
        cur.prev_width = vim.fn.strdisplaywidth(line)
        if #cur.lines > 0 then
          cur.lines[#cur.lines] = cur.lines[#cur.lines] .. " " .. text
        else
          cur.lines[1] = text
        end
      end
    end

    if enter_code then
      flush()
      in_help_code = true
    end
  end
  flush()
  return chunks
end

local prose_filetypes =
  { markdown = true, text = true, help = true, man = true, tutor = true, gitcommit = true, [""] = true }

-- 是不是「整篇都是正文」的文件：上面列出的类型，或者没有 treesitter 解析器的类型
-- （:Tutor 的 .tutor、各种说明文件……没有解析器就找不到注释，那就当正文整篇翻译）
local function is_prose(buf)
  if prose_filetypes[vim.bo[buf].filetype] then
    return true
  end
  local ok, parser = pcall(vim.treesitter.get_parser, buf)
  return not (ok and parser)
end

local function get_chunks(buf)
  local chunks, err
  if is_prose(buf) then
    chunks = prose_chunks(buf)
  else
    chunks, err = code_chunks(buf)
  end
  if not chunks then
    return nil, err
  end
  return vim.tbl_filter(function(c)
    return worth_translating(c.text)
  end, chunks)
end

-------------------------------------------------------------------------------
-- 第 2 步：没有缓存的段，分批发给模型
-------------------------------------------------------------------------------

local SYSTEM = [[你是技术文档翻译。把用户给的 JSON 对象里每个值从英文翻成简体中文。
- 代码标识符、函数名、变量名、文件路径、命令、版本号保持原样，不翻译
- markdown 格式（`行内代码`、**粗体**、[链接](url)、列表符号、# 标题符号）保留
- 句子要通顺，按中文习惯说，不要逐词硬译
- 不要自己加换行：原文有几行（比如几个列表项）译文就几行
- 只输出一个 JSON 对象，键和输入完全相同，值是译文。不要输出任何别的文字]]

-- 每次请求几段。所有批次是同时发出去的，所以批次小 = 并行的请求多 = 每个回答短、回来得快。
-- 每回来一批就画一批，不用等全部翻完
local BATCH = 6
local PARALLEL = 10

-- 模型偶尔会把 JSON 包在 ```json ... ``` 里，先剥掉再解析
local function parse_json_object(text)
  text = text:gsub("^%s*```%w*%s*", ""):gsub("%s*```%s*$", "")
  local ok, data = pcall(vim.json.decode, text)
  return ok and type(data) == "table" and data or nil
end

-- texts 的顺序就是发送顺序（toggle 里把光标附近的排在前面）。
-- on_batch()：每回来一批调用一次；on_done(新翻译段数, 错误)：全部结束时调用一次
local function translate_texts(texts, on_batch, on_done)
  local c = cache_load()
  local todo, keys = {}, {}
  for _, t in ipairs(texts) do
    local key = vim.fn.sha256(t)
    if not c[key] and not todo[key] then
      todo[key] = t
      keys[#keys + 1] = key
    end
  end
  if #keys == 0 then
    return on_done(0, nil)
  end

  -- 先把所有段分好批，按顺序排成一个队列（光标附近的在最前面）
  local batches = {}
  for i = 1, #keys, BATCH do
    -- 发给模型的键用 1、2、3…，比 64 位的哈希短得多，省 token
    local payload, idmap = {}, {}
    for j = i, math.min(i + BATCH - 1, #keys) do
      local id = tostring(j - i + 1)
      payload[id] = todo[keys[j]]
      idmap[id] = keys[j]
    end
    batches[#batches + 1] = { payload = payload, idmap = idmap }
  end

  -- 同时最多 PARALLEL 个请求在路上，回来一个再发下一个。
  -- 一次全发出去的话，服务端按自己的顺序处理，光标附近的那批不一定先回来
  local next_batch, running, failed = 1, 0, nil
  local function send_next()
    if next_batch > #batches then
      if running == 0 then
        cache_save()
        on_done(#keys, failed)
      end
      return
    end
    local b = batches[next_batch]
    next_batch = next_batch + 1
    running = running + 1
    ai.chat({
      { role = "system", content = SYSTEM },
      { role = "user", content = vim.json.encode(b.payload) },
    }, function(text, err)
      local data = text and parse_json_object(text)
      if data then
        for id, zh in pairs(data) do
          if b.idmap[id] and type(zh) == "string" then
            c[b.idmap[id]] = zh
          end
        end
      else
        failed = err or "模型的回答不是 JSON"
      end
      running = running - 1
      on_batch()
      send_next()
    end)
  end
  for _ = 1, math.min(PARALLEL, #batches) do
    send_next()
  end
end

-------------------------------------------------------------------------------
-- 第 3 步：按显示宽度折行
-------------------------------------------------------------------------------

-- 面板里每段译文要排进固定的宽度，长句子要自己按显示宽度切开（中文一个字占 2 格）。
-- 中文每个字之间都能断行；英文单词、`代码`、|标签| 不能从中间断开，
-- 所以把文字切成「不可分的小块」：一个中文字是一块，一串连续的英文/符号是一块。
local CLOSE = {}
for _, c in ipairs({
  "，",
  "。",
  "、",
  "；",
  "：",
  "！",
  "？",
  "）",
  "」",
  "』",
  "》",
  "”",
  ")",
  "]",
  "}",
  ",",
  ".",
  ";",
  ":",
}) do
  CLOSE[c] = true
end
local OPEN = { ["（"] = true, ["「"] = true, ["《"] = true, ["“"] = true, ["("] = true, ["["] = true }

local function tokens(para)
  local out = {}
  for _, ch in ipairs(vim.fn.split(para, "\\zs")) do
    local ascii_word = #ch == 1 and not ch:match("%s")
    local last = out[#out]
    if ascii_word and last and last.word then
      last.text = last.text .. ch -- 接在上一个英文块后面
    elseif last and (CLOSE[ch] or OPEN[last.text:sub(-1)] or OPEN[last.text:match("[\128-\255]+$") or ""]) then
      -- 标点不能出现在行首（，。）] 这类），也不能留在行尾（（ [ 这类）：和前一块粘在一起
      last.text = last.text .. ch
      last.word = last.word and ascii_word
    else
      out[#out + 1] = { text = ch, word = ascii_word }
    end
  end
  return out
end

local function wrap(text, width)
  local out = {}
  for _, para in ipairs(vim.split(text, "\n")) do
    local line, w = "", 0
    for _, tok in ipairs(tokens(para)) do
      local tw = vim.fn.strdisplaywidth(tok.text)
      if w + tw > width and w > 0 then
        out[#out + 1] = vim.trim(line)
        line, w = "", 0
      end
      -- 新行不以空格开头
      if not (w == 0 and tok.text:match("^%s+$")) then
        line = line .. tok.text
        w = w + tw
      end
    end
    out[#out + 1] = vim.trim(line)
  end
  return out
end

-------------------------------------------------------------------------------
-- 入口
-------------------------------------------------------------------------------

-- 先翻译光标附近的：按离光标的距离排序，眼前这一屏最先回来
function M.texts_near_cursor(chunks)
  local cursor = vim.api.nvim_win_get_cursor(0)[1] - 1
  local ordered = vim.deepcopy(chunks)
  table.sort(ordered, function(a, b)
    return math.abs(a.first - cursor) < math.abs(b.first - cursor)
  end)
  return vim.tbl_map(function(ch)
    return ch.text
  end, ordered)
end

-- 给 translate_panel.lua 用的：切段、翻译、换行、查缓存
M.get_chunks = get_chunks
M.is_prose = is_prose
M.translate_texts = translate_texts
M.wrap = wrap
function M.cached(text)
  local zh = cache_load()[vim.fn.sha256(text)]
  -- 译文和原文一样（标题、徽章）就当作没有译文
  if zh and vim.trim(zh) ~= vim.trim(text) then
    return vim.trim(zh)
  end
end

return M
