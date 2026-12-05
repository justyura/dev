-- ai：调用本机 Magpie 网关的模型。translate.lua 用它，以后 explain.lua 的第 2 步也用它。
--
-- Magpie 在 127.0.0.1:3425 提供 OpenAI 兼容的接口，这里就是用 curl 发一个 JSON、收一个 JSON。
-- 没有 SDK，也没有别的插件。Magpie 没开的时候会收到「连接被拒绝」：先打开 Magpie（magpie tray）。
--
-- 两种接口，请求和回答的格式不一样：
--   chat      POST /v1/chat/completions  老格式。{ messages = {...} } → choices[1].message.content
--   responses POST /v1/responses         新格式。{ instructions, input } → output[].content[].text
-- 为什么要两种：关掉「思考」的参数在不同接口上效果不同（实测）：
--   DeepSeek 官方：两种接口都能关
--   Command Code：只有 responses 接口的 reasoning.effort = "none" 能关，chat 接口上会被忽略

local M = {}

M.base = "http://127.0.0.1:3425/v1"
-- 本机网关用的占位 key（和 Claude Magpie 的设置一样）；需要时用环境变量 MAGPIE_KEY 覆盖
M.key = vim.env.MAGPIE_KEY or "magpie"

-- 模型 ID 的开头是 Magpie 里的提供商（计费走哪个账户）。可用的模型：magpie models
--   "deepseek/deepseek-flash"                          DeepSeek 官方，api = "chat" 或 "responses" 都行
--   "commandcode/deepseek/deepseek-v4.1-flash-fast"    Command Code 账户，api 必须是 "responses"
--   "kimi/kimi-for-coding-highspeed"                   Kimi 账户，关不掉思考，慢一些
M.model = "commandcode/deepseek/deepseek-v4.1-flash-fast"
M.api = "responses"

-- 把同一份 messages 变成两种接口各自要的请求体
local function build_body(api, model, messages)
  if api == "chat" then
    return "/chat/completions",
      {
        model = model,
        messages = messages,
        reasoning_effort = "none",
        temperature = 0.2,
      }
  end
  -- responses：system 消息放进 instructions，其余的放进 input
  local instructions, input = {}, {}
  for _, m in ipairs(messages) do
    if m.role == "system" then
      instructions[#instructions + 1] = m.content
    else
      input[#input + 1] = { role = m.role, content = m.content }
    end
  end
  return "/responses",
    {
      model = model,
      instructions = table.concat(instructions, "\n\n"),
      input = input,
      reasoning = { effort = "none" },
    }
end

-- 从两种回答里取出文字
local function extract_text(api, data)
  if api == "chat" then
    local choice = data.choices and data.choices[1]
    return choice and choice.message and choice.message.content or ""
  end
  -- responses 的 output 是一个列表：可能有 reasoning、message 等几种项，只要 message 里的文字
  local parts = {}
  for _, item in ipairs(data.output or {}) do
    if item.type == "message" then
      for _, c in ipairs(item.content or {}) do
        if c.type == "output_text" and c.text then
          parts[#parts + 1] = c.text
        end
      end
    end
  end
  return table.concat(parts)
end

-- 发一次请求。messages 是 { { role = "system"/"user", content = "..." }, ... }。
-- 回调 cb(text, err)：成功时 text 是模型的回答，失败时 text 为 nil、err 是原因。
-- opts 可以临时换 model / api（不改上面的默认值）。
--
-- vim.system 是异步的：curl 在后台跑，Neovim 不会卡住。
-- 但它的回调运行在「事件循环之外」，那里不能调用大部分 vim.api（会报 E5560），
-- 所以用 vim.schedule 把回调推回主循环里再执行。
function M.chat(messages, cb, opts)
  opts = opts or {}
  local api = opts.api or M.api
  local path, body = build_body(api, opts.model or M.model, messages)

  vim.system({
    "curl", "-sS", "--max-time", "120",
    M.base .. path,
    "-H", "Authorization: Bearer " .. M.key,
    "-H", "Content-Type: application/json",
    "--data-binary", "@-", -- 请求体从 stdin 读，避免内容太长或带引号时命令行出问题
  }, { stdin = vim.json.encode(body), text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        return cb(nil, "curl 失败：" .. vim.trim(res.stderr or ""))
      end
      local ok, data = pcall(vim.json.decode, res.stdout)
      if not ok or type(data) ~= "table" then
        return cb(nil, "返回的不是 JSON：" .. (res.stdout or ""):sub(1, 200))
      end
      if data.error and data.error ~= vim.NIL then
        return cb(nil, "模型报错：" .. vim.inspect(data.error))
      end
      cb(extract_text(api, data))
    end)
  end)
end

return M
