# zsh 配置。只用 zsh 自带的功能，加上最后三个插件。所有机器共用这一份。

# 插件从 GitHub 拉到这里（见 runs/zsh），所有系统都一样
plugins=~/.local/share/zsh

# ── 历史 ──
HISTFILE=~/.zsh_history
HISTSIZE=10000
SAVEHIST=10000
setopt HIST_IGNORE_ALL_DUPS   # 有重复命令时，删掉旧的那条
setopt HIST_REDUCE_BLANKS     # 去掉命令里多余的空格

# ── 按键 ──
bindkey -v                            # vi 键位
bindkey '^?' backward-delete-char     # 退格：能删掉进入插入模式之前打的字
# ↑ / ↓：只翻以当前输入开头的历史（输入 git 再按 ↑，只翻 git 开头的）
bindkey '^[[A' history-beginning-search-backward
bindkey '^[[B' history-beginning-search-forward
# Ctrl-a f：在 tmux 外也能像 tmux 里一样选项目
bindkey -s '^af' 'tmux-sessionizer\n'

# ── 补全 ──
# ~/.zfunc 放自己写的补全（比如 list 命令的）；zsh-completions 是更多命令的补全
fpath=(~/.zfunc $plugins/zsh-completions/src $fpath)
autoload -Uz compinit
compinit
zstyle ':completion:*' menu select                   # Tab 后可以用方向键选
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Z}'  # 小写也能补全出大写

# ── 提示符：当前目录 + git 分支 ──
autoload -Uz vcs_info
zstyle ':vcs_info:git:*' formats ' (%b)'   # %b 是分支名
precmd() { vcs_info }                      # 每次显示提示符前，查一下当前分支
setopt PROMPT_SUBST
PROMPT='%~${vcs_info_msg_0_} %# '          # %~ 是当前目录

# ── 环境变量 ──
export LANG=en_US.UTF-8
export EDITOR=nvim
export MANPAGER="nvim +Man!"   # man 用 nvim 打开

# ── PATH：在这些目录里找命令 ──
export PATH="$HOME/.local/bin:$PATH"
export PATH="$HOME/go/bin:$PATH"
export PATH="$HOME/.kimi-code/bin:$PATH"
export PATH="$HOME/.opencode/bin:$PATH"
export PATH="/Applications/calibre.app/Contents/MacOS:$PATH"
export PATH="/Applications/Surge.app/Contents/Applications:$PATH"

# ── 别名 ──
alias vim="nvim"
# ls 显示颜色（文件夹、可执行文件等用不同颜色）：Mac 和 Linux 的 ls 开法不一样
export CLICOLOR=1
[ "$(uname)" = Linux ] && alias ls="ls --color=auto"
alias ll="ls -lh"
alias t="taskwarrior-tui"
alias typora="open -a Typora"
# brew 装的 zathura 找不到自己的插件，要指明位置；Arch 上不用
[ "$(uname)" = Darwin ] && alias zathura="zathura --plugins-dir /opt/homebrew/lib/zathura"
alias api='curl https://openrouter.ai/api/v1/credits -H "Authorization: Bearer $OPENROUTER_API_KEY"'
alias deepl='curl https://api.deepl.com/v2/usage -H "Authorization: DeepL-Auth-Key $DEEPL_API_KEY" | jq'

# ── 函数 ──
# y：用 yazi 浏览文件，退出后终端停在 yazi 最后所在的目录
y() {
  local tmp=$(mktemp)
  yazi "$@" --cwd-file="$tmp"
  cd "$(cat "$tmp")"
  rm "$tmp"
}

# pg 名字：在 ~/playground 建一个带日期的实验目录，并在 tmux 里打开
pg() {
  if [ -z "$1" ]; then
    echo "用法: pg 名字"
    return 1
  fi
  local dir=~/playground/$(date +%m%d)-$1
  mkdir -p "$dir"
  git -C "$dir" init -q
  tmux-sessionizer "$dir"
}

# ── 插件 ──
source <(fzf --zsh)   # Ctrl-r 模糊搜历史，Ctrl-t 模糊选文件
source $plugins/zsh-autosuggestions/zsh-autosuggestions.zsh          # 灰字提示历史命令，按 → 接受
source $plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh  # 语法高亮，必须放在最后
