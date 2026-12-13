#!/bin/sh
# 首次启动: 默认启用 ttyd。
# ttyd 的默认配置里没有 enable 项, 也没有 rc.d 启动链接, 新刷固件后
# LuCI「系统 → 终端」与 quickstart「应用工具 → 终端」都是空白/固件不支持。
[ -x /etc/init.d/ttyd ] || exit 0
uci -q get ttyd.@ttyd[0] >/dev/null 2>&1 || exit 0

uci -q set ttyd.@ttyd[0].enable='1'
uci -q commit ttyd
/etc/init.d/ttyd enable >/dev/null 2>&1
/etc/init.d/ttyd restart >/dev/null 2>&1

exit 0
