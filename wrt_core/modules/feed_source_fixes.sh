#!/usr/bin/env bash
# install_feeds 前的 feed 工作树修正。

remove_unwanted_packages() {
    # 移除将由 custom_feed 接管或会产生冲突的上游包。
    local luci_packages=(
        "luci-app-passwall" "luci-app-ddns-go" "luci-app-rclone" "luci-app-ssr-plus"
        "luci-app-vssr" "luci-app-daed" "luci-app-dae" "luci-app-alist" "luci-app-homeproxy"
        "luci-app-haproxy-tcp" "luci-app-openclash" "luci-app-mihomo" "luci-app-appfilter"
        "luci-app-msd_lite" "luci-app-unblockneteasemusic" "luci-app-adguardhome"
    )
    local packages_net=(
        "haproxy" "xray-core" "xray-plugin" "dns2socks" "alist" "hysteria"
        "mosdns" "adguardhome" "ddns-go" "naiveproxy" "shadowsocks-rust"
        "sing-box" "v2ray-core" "v2ray-geodata" "v2ray-plugin" "tuic-client"
        "chinadns-ng" "ipt2socks" "tcping" "trojan-plus" "simple-obfs" "shadowsocksr-libev"
        "dae" "daed" "mihomo" "geoview" "open-app-filter" "msd_lite"
    )
    local packages_utils=(
        "cups"
    )
    for pkg in "${luci_packages[@]}"; do
        if [[ -d ./feeds/luci/applications/$pkg ]]; then
            \rm -rf ./feeds/luci/applications/$pkg
        fi
        if [[ -d ./feeds/luci/themes/$pkg ]]; then
            \rm -rf ./feeds/luci/themes/$pkg
        fi
    done

    for pkg in "${packages_net[@]}"; do
        if [[ -d ./feeds/packages/net/$pkg ]]; then
            \rm -rf ./feeds/packages/net/$pkg
        fi
    done

    for pkg in "${packages_utils[@]}"; do
        if [[ -d ./feeds/packages/utils/$pkg ]]; then
            \rm -rf ./feeds/packages/utils/$pkg
        fi
    done

    if [[ -d ./package/istore ]]; then
        \rm -rf ./package/istore
    fi

    if [ -d "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults" ]; then
        find "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults/" -type f -name "99*.sh" -exec rm -f {} +
    fi
}


update_homeproxy() {
    local repo_url="https://github.com/immortalwrt/homeproxy.git"
    local target_dir="$(get_custom_feed_worktree_dir)/luci-app-homeproxy"

    if [ -d "$target_dir" ]; then
        echo "正在更新 homeproxy..."
        rm -rf "$target_dir"
        if ! git_retry clone --depth 1 "$repo_url" "$target_dir"; then
            echo "错误：从 $repo_url 克隆 homeproxy 仓库失败" >&2
            exit 1
        fi
    fi
}


update_lucky() {
    local lucky_repo_url="https://github.com/gdy666/luci-app-lucky.git"
    local target_custom_feed_dir="$(get_custom_feed_worktree_dir)"
    local lucky_dir="$target_custom_feed_dir/lucky"
    local luci_app_lucky_dir="$target_custom_feed_dir/luci-app-lucky"

    if [ ! -d "$lucky_dir" ] || [ ! -d "$luci_app_lucky_dir" ]; then
        echo "Warning: $lucky_dir 或 $luci_app_lucky_dir 不存在，跳过 lucky 源代码更新。" >&2
    else
        local tmp_dir
        tmp_dir=$(mktemp -d)

        echo "正在从 $lucky_repo_url 稀疏检出 luci-app-lucky 和 lucky..."

        if ! git_retry clone --depth 1 --filter=blob:none --no-checkout "$lucky_repo_url" "$tmp_dir"; then
            echo "错误：从 $lucky_repo_url 克隆仓库失败" >&2
            rm -rf "$tmp_dir"
            return 0
        fi

        pushd "$tmp_dir" >/dev/null
        git_retry sparse-checkout init --cone
        git_retry sparse-checkout set luci-app-lucky lucky || {
            echo "错误：稀疏检出 luci-app-lucky 或 lucky 失败" >&2
            popd >/dev/null
            rm -rf "$tmp_dir"
            return 0
        }
        git_retry checkout --quiet

        \cp -rf "$tmp_dir/luci-app-lucky/." "$luci_app_lucky_dir/"
        \cp -rf "$tmp_dir/lucky/." "$lucky_dir/"

        popd >/dev/null
        rm -rf "$tmp_dir"
        echo "luci-app-lucky 和 lucky 源代码更新完成。"
    fi

    local lucky_conf="$(get_custom_feed_worktree_dir)/lucky/files/luckyuci"
    if [ -f "$lucky_conf" ]; then
        sed -i "s/option enabled '1'/option enabled '0'/g" "$lucky_conf"
        sed -i "s/option logger '1'/option logger '0'/g" "$lucky_conf"
    fi

    # lucky 不在仓库保存二进制: 编译时动态探测 wanji 渠道 (release.66666.host)
    # 最新版本, 改写 Makefile 的 PKG_VERSION/PKG_SOURCE/PKG_SOURCE_URL,
    # 由 OpenWrt 标准下载机制从 wanji 源拉取最新预编译二进制。
    # 注意: wanji 根目录返回 HTML 文件服务页 (href=\"./vX.Y.Z/\"), 不能用纯文本行匹配。
    local makefile_path="$(get_custom_feed_worktree_dir)/lucky/Makefile"
    if [ ! -f "$makefile_path" ]; then
        echo "Warning: lucky Makefile not found. Skipping." >&2
        return 0
    fi

    # 版本目录名 (v3.10.0beta) 与包内实际文件名 (3.10.0_wanji/lucky_3.10.0_...)
    # 不一定一致, 预发布版会丢掉 beta 后缀, 因此 base 需要从版本目录列表里取。
    local latest="" latest_base=""
    local root_html versions ordered ver base candidate_ok
    root_html=$(curl -fsS --max-time 25 "https://release.66666.host/" 2>/dev/null)
    versions=$(printf '%s\n' "$root_html" | grep -oE 'href="\.?/?v[0-9][A-Za-z0-9._+-]*/"' | grep -oE 'v[0-9][A-Za-z0-9._+-]*' | sed 's/^v//' | sort -u)
    # 稳定版优先 (纯数字+点), 预发布版 (beta/rc/alpha) 排在其后作为兜底。
    ordered=$(
        printf '%s\n' "$versions" | grep -E '^[0-9]+(\.[0-9]+)+$' | sort -V -r
        printf '%s\n' "$versions" | grep -vE '^[0-9]+(\.[0-9]+)+$' | sort -V -r
    )
    ordered=$(printf '%s\n' "$ordered" | sed '/^$/d' | head -n 8)

    for ver in $ordered; do
        base=""
        base=$(curl -fsS --max-time 20 "https://release.66666.host/v$ver/" 2>/dev/null \
            | grep -oE 'href="\./[^"]+_wanji/"' | sed 's/.*\.\///; s/_wanji\/"$//' | head -n 1)
        [ -n "$base" ] || base="$ver"
        # 两个架构都必须在源上真实存在, 否则 make 下载阶段会 404 中断编译。
        candidate_ok=1
        for arch in arm64 x86_64; do
            if ! curl -fsI --max-time 20 \
                "https://release.66666.host/v$ver/${base}_wanji/lucky_${base}_Linux_${arch}_wanji.tar.gz" >/dev/null 2>&1; then
                candidate_ok=0
                break
            fi
        done
        if [ "$candidate_ok" = "1" ]; then
            latest="$ver"
            latest_base="$base"
            break
        fi
        echo "  wanji v$ver (base=$base) 二进制不可用, 尝试更低版本..."
    done

    if [ -z "$latest" ]; then
        echo "Warning: 探测 lucky wanji 最新版本失败, 回退本地 3.4.1 包兜底。"
        latest="3.4.1"
        latest_base="3.4.1"
    fi

    echo "正在更新 lucky Makefile 指向 wanji 版本 v$latest (包名 base=$latest_base)..."
    sed -i \
        -e "s/^PKG_VERSION:=.*/PKG_VERSION:=$latest/" \
        -e "s/^PKG_SOURCE:=.*/PKG_SOURCE:=lucky_${latest_base}_Linux_\$(LUCKY_ARCH)_wanji.tar.gz/" \
        -e "s#^PKG_SOURCE_URL:=.*#PKG_SOURCE_URL:=https://release.66666.host/v${latest}/${latest_base}_wanji#" \
        "$makefile_path"
    sed -i '/^PKG_HASH:=/d' "$makefile_path"
    sed -i "/^PKG_SOURCE_URL:=/a PKG_HASH:=skip" "$makefile_path"
    echo "lucky Makefile 更新完成 (wanji v$latest)。"

    if [ "$latest" = "3.4.1" ]; then
        # 探测失败回退: 将本地 3.4.1 包预置到 DL_DIR, make 发现已有同名文件则跳过下载。
        # 两个架构包都放, 由 make 按 $(LUCKY_ARCH) 展开后自行选中对应文件。
        local dl_dir="$BUILD_DIR/dl"
        mkdir -p "$dl_dir"
        if \cp -f "$SCRIPT_DIR"/patches/lucky_3.4.1_Linux_*_wanji.tar.gz "$dl_dir/" 2>/dev/null; then
            echo "本地 lucky 3.4.1 包已预置到 $dl_dir (下载兜底生效)。"
        else
            echo "Warning: 未找到本地 lucky 3.4.1 包 ($SCRIPT_DIR/patches/lucky_3.4.1_Linux_*_wanji.tar.gz)。" >&2
        fi
    fi
}


remove_attendedsysupgrade() {
    find "$BUILD_DIR/feeds/luci/collections" -name "Makefile" | while read -r makefile; do
        if grep -q "luci-app-attendedsysupgrade" "$makefile"; then
            sed -i "/luci-app-attendedsysupgrade/d" "$makefile"
            echo "Removed luci-app-attendedsysupgrade from $makefile"
        fi
    done
}


fix_mkpkg_format_invalid() {
    local custom_feed_worktree_dir
    custom_feed_worktree_dir=$(get_custom_feed_worktree_dir)

    if [[ $BUILD_DIR =~ "imm-nss" ]]; then
        if [ -f "$custom_feed_worktree_dir/v2ray-geodata/Makefile" ]; then
            sed -i 's/VER)-\$(PKG_RELEASE)/VER)-r\$(PKG_RELEASE)/g' "$custom_feed_worktree_dir/v2ray-geodata/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-lib-taskd/Makefile" ]; then
            sed -i 's/>=1\.0\.3-1/>=1\.0\.3-r1/g' "$custom_feed_worktree_dir/luci-lib-taskd/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-openclash/Makefile" ]; then
            sed -i 's/PKG_RELEASE:=beta/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-openclash/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-quickstart/Makefile" ]; then
            sed -i 's/PKG_VERSION:=0\.8\.16-1/PKG_VERSION:=0\.8\.16/g' "$custom_feed_worktree_dir/luci-app-quickstart/Makefile"
            sed -i 's/PKG_RELEASE:=$/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-quickstart/Makefile"
        fi
        if [ -f "$custom_feed_worktree_dir/luci-app-store/Makefile" ]; then
            sed -i 's/PKG_VERSION:=0\.1\.27-1/PKG_VERSION:=0\.1\.27/g' "$custom_feed_worktree_dir/luci-app-store/Makefile"
            sed -i 's/PKG_RELEASE:=$/PKG_RELEASE:=1/g' "$custom_feed_worktree_dir/luci-app-store/Makefile"
        fi
    fi
}


update_tcping() {
    local tcping_path="$(get_custom_feed_worktree_dir)/tcping/Makefile"
    local url="https://raw.githubusercontent.com/Openwrt-Passwall/openwrt-passwall-packages/refs/heads/main/tcping/Makefile"

    if [ -d "$(dirname "$tcping_path")" ]; then
        echo "正在更新 tcping Makefile..."
        if ! curl_retry -fsSL -o "$tcping_path" "$url"; then
            echo "错误：从 $url 下载 tcping Makefile 失败" >&2
            exit 1
        fi
    fi
}


apply_passwall_tweaks() {
    local chnlist_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/root/usr/share/passwall/rules/chnlist"
    if [ -f "$chnlist_path" ]; then
        >"$chnlist_path"
    fi

    local xray_util_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/luasrc/passwall/util_xray.lua"
    if [ -f "$xray_util_path" ]; then
        sed -i 's/maxRTT = "1s"/maxRTT = "2s"/g' "$xray_util_path"
        sed -i 's/sampling = 3/sampling = 5/g' "$xray_util_path"
    fi
}


update_mosdns_deconfig() {
    local mosdns_conf="$(get_custom_feed_worktree_dir)/luci-app-mosdns/root/etc/config/mosdns"
    if [ -d "${mosdns_conf%/*}" ] && [ -f "$mosdns_conf" ]; then
        sed -i 's/8000/300/g' "$mosdns_conf"
        sed -i 's/5335/5336/g' "$mosdns_conf"
    fi
}


fix_quickstart() {
    local file_path="$(get_custom_feed_worktree_dir)/luci-app-quickstart/luasrc/controller/istore_backend.lua"
    local makefile_path="$(get_custom_feed_worktree_dir)/quickstart/Makefile"
    local url="https://gist.githubusercontent.com/puteulanus/1c180fae6bccd25e57eb6d30b7aa28aa/raw/istore_backend.lua"
    if [ -f "$file_path" ]; then
        # quickstart 0.18.0 起后端 LuCI HTTP API 从 TCP 3038 迁到 Unix socket
        # /var/run/quickstart/http.sock, 配套前端也已改用 nixio.socketunix。
        # 上面的 gist 是老的 TCP 3038 版本 (ISTOREOS_PORT = 3038), 覆盖过去会让
        # 所有接口读取失败 (首页全部"暂不可用"), 仅在老前端上才使用。
        if grep -q 'http\.sock' "$file_path"; then
            echo "quickstart 前端已使用 Unix socket 控制器, 跳过旧 TCP 控制器覆盖"
        else
            echo "正在修复 quickstart (旧 TCP 控制器)..."
            if ! curl_retry -fsSL -o "$file_path" "$url"; then
                echo "错误：从 $url 下载 istore_backend.lua 失败" >&2
                exit 1
            fi
        fi
    fi

#    if [ -f "$makefile_path" ]; then
#        echo "正在移除 quickstart 非必要存储依赖..."
#        sed -i \
#            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+smartmontools-drivedb//g' \
#            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+smartmontools//g' \
#            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+mdadm//g' \
#            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+parted//g' \
#            -e '/^[[:space:]]*DEPENDS:=/,/^[[:space:]]*URL:=/ s/[[:space:]]*+e2fsprogs//g' \
#            "$makefile_path"
#    fi
}


fix_quickstart_oaf_entry() {
    # quickstart 的"家长控制"入口跳到 /cgi-bin/luci/admin/services/appfilter,
    # 而 luci-app-oaf 的 LuCI 菜单是 /admin/services/oaf (oaf.lua:
    # entry({"admin","services","oaf"}, firstchild(), ...)), 原地址不存在, 点开空白。
    # 这里改到 OAF 首页; 同时去掉"未装则跳过跳转"的前置条件, 并让首页启动器里的
    # OAF 图块直接打开 OAF, 不再走 app-meta-oaf 商店安装流程。
    local js="$(get_custom_feed_worktree_dir)/luci-app-quickstart/htdocs/luci-static/quickstart/app.js"
    [ -f "$js" ] || return 0
    grep -q 'admin/services/appfilter' "$js" || return 0

    sed -i 's|&&window\.location\.assign("/cgi-bin/luci/admin/services/appfilter")|;window.location.assign("/cgi-bin/luci/admin/services/oaf")|g' "$js"
    sed -i 's|{id:"oaf",zh:"家长控制",en:"Parental controls",detail:"应用过滤",detailEn:"App filtering",glyph:"shield",path:"",kind:"app"|{id:"oaf",zh:"家长控制",en:"Parental controls",detail:"应用过滤",detailEn:"App filtering",glyph:"shield",path:"/cgi-bin/luci/admin/services/oaf",kind:"builtin"|g' "$js"
    echo "已把 quickstart 家长控制入口改为打开 OAF 插件"
}


fix_quickstart_unishare_entry() {
    # "存储服务"卡片的"统一共享高级配置"指向 /cgi-bin/luci/admin/nas/unishare,
    # 那是 luci-app-unishare(iStoreOS 统一文件共享) 的页面, 本仓库固件没有该包,
    # 点开 404。改为打开已有的 luci-app-samba4 设置页 admin/services/samba4。
    # 关键: home-menu 里写的是 {label:...,href:"..."}, href 前不是 '{', 所以
    # 匹配串不能带 '{', 否则只会改到模板 ref (存储服务卡片的详情链接), 菜单项
    # 依旧指向 unishare。tips 里那处是 <a href="/cgi-bin/..."> 形式的文案,
    # 只在 features 含 unishare 时渲染, 本固件不出现, 无需处理。
    local js="$(get_custom_feed_worktree_dir)/luci-app-quickstart/htdocs/luci-static/quickstart/app.js"
    [ -f "$js" ] || return 0
    [ -d "$BUILD_DIR/feeds/luci/applications/luci-app-samba4" ] || return 0
    grep -q 'admin/nas/unishare' "$js" || return 0

    sed -i 's|href:"/cgi-bin/luci/admin/nas/unishare"|href:"/cgi-bin/luci/admin/services/samba4"|g' "$js"
    echo "已把 quickstart 统一共享入口指向 samba4 设置页"
}


fix_quickstart_argon_button() {
    # Argon 主题 base.css 对全局 button 设了 height:2.5rem / line-height:1.5rem,
    # 会把 quickstart 里的多行按钮(如"网络接口状态"接口列表)压成一行高度,
    # 文字互相重叠。在 quickstart 自己的样式表末尾追加更高优先级规则覆盖。
    [ "$THEME_SET" = "argon" ] || return 0
    local css="$(get_custom_feed_worktree_dir)/luci-app-quickstart/htdocs/luci-static/quickstart/style.css"
    [ -f "$css" ] || return 0
    grep -q 'quickstart-argon-button-fix' "$css" && return 0

    cat >> "$css" <<'CSS'

/* quickstart-argon-button-fix: 覆盖 Argon 主题 base.css 中全局 button 的
   height:2.5rem / line-height:1.5rem, 避免 quickstart 多行按钮内容重叠。
   弹窗经 Vue Teleport 挂到 body 上, 不在 #app 内, 需单独列出。 */
#app button,
#app .btn,
.network-dialog-shade button,
.network-dialog-body button,
.feature-overlay button {
    height: auto;
    line-height: 1.4;
    min-height: 0;
}
CSS
    echo "已为 quickstart 注入 Argon 按钮高度覆盖样式"
}


update_oaf_deconfig() {
    local conf_path="$(get_custom_feed_worktree_dir)/open-app-filter/files/appfilter.config"
    local uci_def="$(get_custom_feed_worktree_dir)/luci-app-oaf/root/etc/uci-defaults/94_feature_3.0"
    local disable_path="$(get_custom_feed_worktree_dir)/luci-app-oaf/root/etc/uci-defaults/99_disable_oaf"

    if [ -d "${conf_path%/*}" ] && [ -f "$conf_path" ]; then
        sed -i \
            -e "s/record_enable '1'/record_enable '0'/g" \
            -e "s/disable_hnat '1'/disable_hnat '0'/g" \
            -e "s/auto_load_engine '1'/auto_load_engine '0'/g" \
            "$conf_path"
    fi

    if [ -d "${uci_def%/*}" ] && [ -f "$uci_def" ]; then
        sed -i '/\(disable_hnat\|auto_load_engine\)/d' "$uci_def"

        cat >"$disable_path" <<-EOF
#!/bin/sh
[ "\$(uci get appfilter.global.enable 2>/dev/null)" = "0" ] && {
    /etc/init.d/appfilter disable
    /etc/init.d/appfilter stop
}
EOF
        chmod +x "$disable_path"
    fi
}


fix_easytier_mk() {
    local mk_path="$(get_custom_feed_worktree_dir)/luci-app-easytier/easytier/Makefile"
    if [ -f "$mk_path" ]; then
        sed -i 's/!@(mips||mipsel)/!TARGET_mips \&\& !TARGET_mipsel/g' "$mk_path"
    fi
}


remove_tweaked_packages() {
    local target_mk="$BUILD_DIR/include/target.mk"
    if [ -f "$target_mk" ]; then
        if grep -q "^DEFAULT_PACKAGES += \$(DEFAULT_PACKAGES.tweak)" "$target_mk"; then
            sed -i 's/DEFAULT_PACKAGES += $(DEFAULT_PACKAGES.tweak)/# DEFAULT_PACKAGES += $(DEFAULT_PACKAGES.tweak)/g' "$target_mk"
        fi
    fi
}
