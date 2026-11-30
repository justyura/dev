#!/bin/sh
# ⌥1 = Ghostty，⌥2 = Orion，⌥3 = Things：各自一个主窗口，始终处于 macOS 原生全屏（没有标题栏和红绿灯）。
# 原生全屏 Space 由 macOS 放在桌面列表末尾，yabai 无法挪动它，所以这里按应用找窗口所在的 Space 跳过去，
# 不依赖 Space 编号；⌥4..⌥0 的普通桌面编号也因此不受影响。
# 进全屏用辅助功能属性 AXFullScreen（不用 ctrl+cmd+f 快捷键：中文菜单 / 应用自定义快捷键下不可靠；
# yabai 的 --toggle native-fullscreen 在此系统上会阻塞）。
# 用法：focus_app.sh Ghostty|Orion|Things
set -u

# 同一时间只跑一个：yabai 卡住时，连按的快捷键不要排队堆积（卡住恢复后会一口气全部执行）。
# 超过 3 秒的锁视为上次被强杀留下的，回收。
lock="${TMPDIR:-/tmp}/focus_app.lock"
if ! mkdir "$lock" 2>/dev/null; then
    [ $(( $(date +%s) - $(stat -f %m "$lock" 2>/dev/null || echo 0) )) -gt 3 ] || exit 0
    rmdir "$lock" 2>/dev/null; mkdir "$lock" 2>/dev/null || exit 0
fi
trap 'rmdir "$lock" 2>/dev/null' EXIT

YABAI=/opt/homebrew/bin/yabai
JQ=/opt/homebrew/bin/jq
app=${1:?usage: focus_app.sh Ghostty\|Orion\|Things}
# app = yabai 里的应用名；proc = System Events 进程名 / open -a 用的名字（Things 两者不同）。
case "$app" in
    Ghostty|Orion) proc=$app ;;
    Things) proc=Things3 ;;
    *) exit 1 ;;
esac

# 应用的主窗口：优先已在原生全屏 Space 里的标准窗口，其次任意一个未最小化的标准窗口。
# Ghostty 的窗口级 is-native-fullscreen 不可靠，所以按所在 Space 判断。
main_window() {
    spaces=$($YABAI -m query --spaces)
    $YABAI -m query --windows | $JQ -r --arg app "$app" --argjson spaces "$spaces" '
        [$spaces[] | select(."is-native-fullscreen") | .index] as $fs
        | [.[] | select(.app == $app and .subrole == "AXStandardWindow" and ."is-minimized" == false)]
        | (map(select(.space as $s | $fs | index($s))) + .) | first | select(. != null)
        | "\(.id) \(.space) \(.space as $s | $fs | index($s) != null)"'
}

# 已有窗口时不 open -a：它会让 macOS 也开始切 Space，和下面 yabai 的切换撞车，结果落到桌面 1。
info=$(main_window)
[ -n "$info" ] || open -a "$proc" || exit 1
i=0
while [ -z "$info" ] && [ "$i" -lt 50 ]; do
    sleep 0.1
    info=$(main_window)
    i=$((i + 1))
done
[ -n "$info" ] || exit 1
# shellcheck disable=SC2086
set -- $info
wid=$1 space=$2 fullscreen=$3

current_space() { $YABAI -m query --spaces --space 2>/dev/null | $JQ -r '.index // empty'; }

# 切 Space 动画进行中，yabai 会拒绝："cannot focus space because mission-control is active."。
# 每 50ms 重试，最多约 0.6 秒。yabai 回复成功时动画往往还没播完，查询到的仍是旧 Space，
# 所以成功就信它，不要立刻再查一遍判断成败。
focused=false
[ "$(current_space)" = "$space" ] && focused=true
i=0
while [ "$focused" = false ] && [ "$i" -lt 12 ]; do
    $YABAI -m space --focus "$space" 2>/dev/null && { focused=true; break; }
    sleep 0.05
    i=$((i + 1))
done
# 只有 yabai 每次都明确失败（动画太久，或 SA 失效）才交给 macOS 自己切。
# 成功之后再 open -a 会和 yabai 的切换撞车：落到桌面 1，严重时 yabai 卡死好几分钟。
[ "$focused" = true ] || open -a "$proc"
$YABAI -m window --focus "$wid" 2>/dev/null || true

if [ "$fullscreen" != true ]; then
    # 聚焦后它就是该应用的 window 1。
    osascript -e "tell application \"System Events\" to tell process \"$proc\" to set value of attribute \"AXFullScreen\" of window 1 to true" >/dev/null 2>&1 || true
fi
