# dev

English | [中文](README.zh-CN.md)

My development environment: config files, install scripts, and a few small tools.
Based on [ThePrimeagen/dev](https://github.com/ThePrimeagen/dev), adapted for both macOS and Arch Linux.

## Layout

```
env/.config/<app>/          config for nvim, tmux, tmux-sessionizer
                            (macOS only: scripts, ghostty, karabiner, skhd, yabai)
env/.local/bin/             my own commands: tmux-sessionizer, go2pdf
env/.zshrc .zshenv .zprofile
runs/                       install scripts, one per job: brew (macOS), pacman (Arch), things (macOS), yabai-sudoers (macOS: re-run after upgrading yabai)
dev-env                     copies env/ into the home directory
run                         runs every script in runs/
```

## Usage

```bash
./dev-env --dry   # preview: lists each file that would be changed (改), added (新) or deleted (删)
./dev-env         # apply the config
./run --dry       # preview what would be installed
./run brew        # run only the scripts whose name contains "brew"
```

## How it works

Edit config in this repo, then run `./dev-env`. The copies under `~/.config` get overwritten on the next run, so changes made there are lost.

`dev-env` replaces only the directories it manages. Anything else in `~/.config` is left alone. Files in `~/.local/bin` are copied one by one, because other tools install things there too.

Secrets are not in the repo. zsh reads them from `~/.zsh_secrets` (mode 600) via `.zshenv`. Tokens that belong to a specific app stay in that app's own `~/.config` directory, which `dev-env` doesn't touch.

To sync another machine: `git push` here, then `git pull && ./dev-env` there.

### Profiles

- `desktop` manages everything. This is the Mac.
- `server` manages only nvim, tmux, tmux-sessionizer and `~/.local/bin`, and leaves zsh and the desktop setup alone. Used on the Arch box and the mini.

Set the profile per machine in `~/.config/dev-env.local`, e.g. `DEV_PROFILE=server`. Without it, macOS defaults to `desktop` and Linux to `server`.

## New machine

```bash
git clone git@github.com:justyura/dev.git ~/personal/dev && cd ~/personal/dev
./run && ./dev-env
# then copy ~/.zsh_secrets over from the old machine
```

`runs/things` builds ThingsKeys from `~/personal/things`, so clone that repo first if you want it.
