# dev

[English](README.md) | 中文

我的开发环境：配置文件、安装脚本，以及几个自己写的小工具。
参考 [ThePrimeagen/dev](https://github.com/ThePrimeagen/dev)，改成了 macOS 和 Arch Linux 都能用。

## 目录

```
env/.config/<程序>/         nvim、tmux、tmux-sessionizer 的配置
                            （仅 macOS：scripts、ghostty、karabiner、skhd、yabai）
env/.local/bin/             自己的命令：tmux-sessionizer、go2pdf
env/.zshrc .zshenv .zprofile
runs/                       安装脚本，每个负责一件事：brew（macOS）、pacman（Arch）、things（macOS）、yabai-sudoers（macOS：升级 yabai 后再跑一次）
dev-env                     把 env/ 复制到家目录
run                         依次执行 runs/ 里的脚本
```

## 用法

```bash
./dev-env --dry   # 预览：逐个列出会改（改）、新增（新）、删掉（删）的文件
./dev-env         # 应用配置
./run --dry       # 预览会安装什么
./run brew        # 只执行名字里带 brew 的脚本
```

## 说明

配置在这个仓库里改，改完运行 `./dev-env`。`~/.config` 下的是复制出来的副本，下次运行时会被覆盖，在那里改的内容会丢。

`dev-env` 只替换它管理的目录，`~/.config` 里的其他内容不受影响。`~/.local/bin` 里的文件是逐个复制的，因为那里也有别的工具装的东西。

密钥不放进仓库。zsh 的密钥在 `~/.zsh_secrets`（权限 600），由 `.zshenv` 读取。各个程序自己的 token 留在它们各自的 `~/.config` 目录里，`dev-env` 不会动这些目录。

同步到其他机器：这边 `git push`，那边 `git pull && ./dev-env`。

### 两种模式

- `desktop`：管理全部内容，用在这台 Mac 上。
- `server`：只管 nvim、tmux、tmux-sessionizer 和 `~/.local/bin`，不动 zsh 和桌面相关的配置，用在 Arch 和 mini 上。

每台机器在 `~/.config/dev-env.local` 里设置模式，比如 `DEV_PROFILE=server`。没有设置时，macOS 默认 `desktop`，Linux 默认 `server`。

## 新机器

```bash
git clone git@github.com:justyura/dev.git ~/personal/dev && cd ~/personal/dev
./run && ./dev-env
# 然后从旧机器把 ~/.zsh_secrets 复制过来
```

`runs/things` 会从 `~/personal/things` 编译 ThingsKeys，需要的话先把那个仓库 clone 下来。
