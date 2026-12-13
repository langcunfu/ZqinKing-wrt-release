#!/usr/bin/env bash
# 服务包与运行时默认配置修正。

update_adguardhome() {
    local adguardhome_dir="$(get_custom_feed_package_dir)/luci-app-adguardhome"
    local repo_url="https://github.com/ZqinKing/luci-app-adguardhome.git"

    echo "正在更新 luci-app-adguardhome..."
    rm -rf "$adguardhome_dir" 2>/dev/null

    if ! git_retry clone --depth 1 "$repo_url" "$adguardhome_dir"; then
        echo "错误：从 $repo_url 克隆 luci-app-adguardhome 仓库失败" >&2
        exit 1
    fi

    fix_adguardhome_core_arch "$adguardhome_dir"
}

# 插件自带的在线更新核心脚本用 `opkg info kernel` 的 Architecture 判断架构,
# 拿到的是 OpenWrt 风格名字 (aarch64_generic / aarch64_cortex-a53 /
# arm_cortex-a7_neon-vfpv4 ...), 而脚本的 case 只写了 aarch64|arm64,
# 除 x86_64 外全部落进 `*` 分支报 "不支持的架构"。同时 arm/mipsel/mips64
# 映射到的资产名也和上游实际发布的 armv7/armv6/mipsle_softfloat 不符。
# 这里统一归一化为 AdGuardHome 与 upx 各自的资产命名。
fix_adguardhome_core_arch() {
    local dir="$1"
    local f="$dir/root/usr/share/AdGuardHome/update_core.sh"

    [ -f "$f" ] || return 0
    if grep -q 'adguardhome-core-arch-fix' "$f" 2>/dev/null; then
        return 0
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "  [AdGuardHome] 缺少 python3, 跳过核心更新架构修正" >&2
        return 0
    fi

    if python3 - "$f" <<'PY'
import re
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as fp:
    src = fp.read()

get_arch = '''get_arch(){
	# adguardhome-core-arch-fix: 把 OpenWrt 架构名归一化成上游资产命名
	local a
	a="$(opkg info kernel 2>/dev/null | grep Architecture | awk '{print $2}')"
	[ -z "$a" ] && a="$(apk info --architecture 2>/dev/null)"
	[ -z "$a" ] && a="$(uname -m)"

	case "$a" in
	aarch64*|arm64*)         a="arm64";;
	riscv64*)                a="riscv64";;
	armeb*)                  a="armeb";;
	arm_arm1176*)            a="armv6";;
	arm_arm926*)             a="armv5";;
	arm*)                    a="armv7";;
	mips64el*|mips64le*)     a="mips64le";;
	mips64*)                 a="mips64";;
	mipsel*|mipsle*)         a="mipsle";;
	mips*)                   a="mips";;
	x86_64*|amd64*)          a="amd64";;
	i386*|i486*|i586*|i686*|x86) a="386";;
	esac
	echo "$a"
}
'''

detect_arch = '''detect_arch(){
	Arch="$(get_arch)"

	case "$Arch" in
	386)      Arch="386";;
	amd64)    Arch="amd64";;
	arm64)    Arch="arm64";;
	armv5)    Arch="armv5";;
	armv6)    Arch="armv6";;
	armv7)    Arch="armv7";;
	mips)     Arch="mips_softfloat";;
	mipsle)   Arch="mipsle_softfloat";;
	mips64)   Arch="mips64_softfloat";;
	mips64le) Arch="mips64le_softfloat";;
	riscv64)  Arch="riscv64";;
	*)
		echo "错误：不支持的架构：$Arch"
		cleanup 1
		;;
	esac
}
'''

upx_arch = '''	case "$Archt_upx" in
	i386|i686|x86|386)   Arch="i386";;
	x86_64|x86-64|amd64) Arch="amd64";;
	mipsel|mipsle)       Arch="mipsel";;
	mips64el|mips64le)   Arch="mipsel";;
	mips64|mips)         Arch="mips";;
	arm|armv5*|armv6*|armv7*|armv8*) Arch="arm";;
	aarch64*|arm64*)     Arch="arm64";;
	*)
		echo "upx：不支持的架构 $Archt_upx"
		return 1
		;;
	esac'''

for name, repl in (("get_arch", get_arch), ("detect_arch", detect_arch)):
    pat = re.compile(r'^' + name + r'\(\)\{.*?^\}\s*$', re.S | re.M)
    src, count = pat.subn(lambda m: repl, src, count=1)
    if count != 1:
        sys.exit("未能替换 %s()" % name)

pat_upx = re.compile(r'case "\$Archt_upx" in.*?esac', re.S)
src, count = pat_upx.subn(upx_arch, src, count=1)
if count != 1:
    sys.exit("未能替换 upx 架构判断")

with open(path, "w", encoding="utf-8") as fp:
    fp.write(src)
PY
    then
        echo "  已修正 AdGuardHome 核心更新的架构识别 (aarch64_generic 等)"
    else
        echo "  [AdGuardHome] 架构修正失败, 在线更新核心仍会报不支持架构" >&2
    fi
}


set_custom_task() {
    local sh_dir="$BUILD_DIR/package/base-files/files/etc/init.d"
    cat <<'EOF' >"$sh_dir/custom_task"
#!/bin/sh /etc/rc.common
START=99

boot() {
    sed -i '/drop_caches/d' /etc/crontabs/root
    echo "15 3 * * * sync && echo 3 > /proc/sys/vm/drop_caches" >>/etc/crontabs/root

    sed -i '/wireguard_watchdog/d' /etc/crontabs/root

    local wg_ifname=$(wg show | awk '/interface/ {print $2}')

    if [ -n "$wg_ifname" ]; then
        echo "*/15 * * * * /usr/bin/wireguard_watchdog" >>/etc/crontabs/root
        uci set system.@system[0].cronloglevel='9'
        uci commit system
        /etc/init.d/cron restart
    fi

    crontab /etc/crontabs/root
}
EOF
    chmod +x "$sh_dir/custom_task"
}


install_opkg_distfeeds() {
    local emortal_def_dir="$BUILD_DIR/package/emortal/default-settings"
    local distfeeds_conf="$emortal_def_dir/files/99-distfeeds.conf"

    if [ -d "$emortal_def_dir" ] && [ ! -f "$distfeeds_conf" ]; then
        cat <<'EOF' >"$distfeeds_conf"
src/gz openwrt_base https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/base/
src/gz openwrt_luci https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/luci/
src/gz openwrt_packages https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/packages/
src/gz openwrt_routing https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/routing/
src/gz openwrt_telephony https://downloads.immortalwrt.org/releases/24.10-SNAPSHOT/packages/aarch64_cortex-a53/telephony/
EOF

        sed -i "/define Package\/default-settings\/install/a\\
\\t\$(INSTALL_DIR) \$(1)/etc\\n\
\t\$(INSTALL_DATA) ./files/99-distfeeds.conf \$(1)/etc/99-distfeeds.conf\n" $emortal_def_dir/Makefile

        sed -i "/exit 0/i\\
[ -f \'/etc/99-distfeeds.conf\' ] && mv \'/etc/99-distfeeds.conf\' \'/etc/opkg/distfeeds.conf\'\n\
sed -ri \'/check_signature/s@^[^#]@#&@\' /etc/opkg.conf\n" $emortal_def_dir/files/99-default-settings
    fi
}


update_script_priority() {
    local qca_drv_path="$BUILD_DIR/package/feeds/nss_packages/qca-nss-drv/files/qca-nss-drv.init"
    if [ -d "${qca_drv_path%/*}" ] && [ -f "$qca_drv_path" ]; then
        sed -i 's/START=.*/START=88/g' "$qca_drv_path"
    fi

    local pbuf_path="$BUILD_DIR/package/kernel/mac80211/files/qca-nss-pbuf.init"
    if [ -d "${pbuf_path%/*}" ] && [ -f "$pbuf_path" ]; then
        sed -i 's/START=.*/START=89/g' "$pbuf_path"
    fi

    local mosdns_path="$(get_custom_feed_package_dir)/luci-app-mosdns/root/etc/init.d/mosdns"
    if [ -d "${mosdns_path%/*}" ] && [ -f "$mosdns_path" ]; then
        sed -i 's/START=.*/START=94/g' "$mosdns_path"
    fi
}


update_geoip() {
    local geodata_path="$(get_custom_feed_package_dir)/v2ray-geodata/Makefile"
    if [ -d "${geodata_path%/*}" ] && [ -f "$geodata_path" ]; then
        local GEOIP_VER=$(awk -F"=" '/GEOIP_VER:=/ {print $NF}' $geodata_path | grep -oE "[0-9]{1,}")
        if [ -n "$GEOIP_VER" ]; then
            local base_url="https://github.com/v2fly/geoip/releases/download/${GEOIP_VER}"
            local old_SHA256
            if ! old_SHA256=$(wget_retry -qO- "$base_url/geoip.dat.sha256sum" | awk '{print $1}'); then
                echo "错误：从 $base_url/geoip.dat.sha256sum 获取旧的 geoip.dat 校验和失败" >&2
                return 1
            fi
            local new_SHA256
            if ! new_SHA256=$(wget_retry -qO- "$base_url/geoip-only-cn-private.dat.sha256sum" | awk '{print $1}'); then
                echo "错误：从 $base_url/geoip-only-cn-private.dat.sha256sum 获取新的 geoip-only-cn-private.dat 校验和失败" >&2
                return 1
            fi
            if [ -n "$old_SHA256" ] && [ -n "$new_SHA256" ]; then
                if grep -q "$old_SHA256" "$geodata_path"; then
                    sed -i "s|=geoip.dat|=geoip-only-cn-private.dat|g" "$geodata_path"
                    sed -i "s/$old_SHA256/$new_SHA256/g" "$geodata_path"
                fi
            fi
        fi
    fi
}


fix_easytier_lua() {
    local file_path="$(get_custom_feed_package_dir)/luci-app-easytier/luasrc/model/cbi/easytier.lua"
    if [ -f "$file_path" ]; then
        sed -i 's/util.pcdata/xml.pcdata/g' "$file_path"
    fi
}


fix_openssl_ktls() {
    local config_in="$BUILD_DIR/package/libs/openssl/Config.in"
    if [ -f "$config_in" ]; then
        echo "正在更新 OpenSSL kTLS 配置..."
        sed -i 's/select PACKAGE_kmod-tls/depends on PACKAGE_kmod-tls/g' "$config_in"
        sed -i '/depends on PACKAGE_kmod-tls/a\\tdefault y if PACKAGE_kmod-tls' "$config_in"
    fi
}


fix_opkg_check() {
    local patch_file="$BASE_PATH/patches/001-fix-provides-version-parsing.patch"
    local opkg_dir="$BUILD_DIR/package/system/opkg"
    if [ -f "$patch_file" ]; then
        install -Dm644 "$patch_file" "$opkg_dir/patches/001-fix-provides-version-parsing.patch"
    fi
}


netfilter_kmod_clash_include_fixed() {
    local include_netfilter_mk="$1"

    grep -q 'CONFIG_IP_NF_IPTABLES_LEGACY, $(P_V4)ip_tables, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP6_NF_IPTABLES_LEGACY, $(P_V6)ip6_tables, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP_NF_IPTABLES_LEGACY, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, ge 6.12' "$include_netfilter_mk" && \
        grep -q 'CONFIG_IP6_NF_IPTABLES_LEGACY, ip6t_icmp6, ge 6.12' "$include_netfilter_mk"
}


fix_netfilter_kmod_clash() {
    local include_netfilter_mk="$BUILD_DIR/include/netfilter.mk"
    local netfilter_mk="$BUILD_DIR/package/kernel/linux/modules/netfilter.mk"

    if [ ! -f "$include_netfilter_mk" ]; then
        echo "Netfilter include file not found: $include_netfilter_mk" >&2
        return 1
    fi

    if [ ! -f "$netfilter_mk" ]; then
        echo "Netfilter makefile not found: $netfilter_mk" >&2
        return 1
    fi

    if netfilter_kmod_clash_include_fixed "$include_netfilter_mk" && \
       grep -q 'DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables' "$netfilter_mk"; then
        echo "Netfilter kmod clash workaround already applied"
        return 0
    fi

    if grep -q '$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables),))' "$include_netfilter_mk"; then
        echo "Updating NF_IPT mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables),))@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables, lt 6.12),))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP_NF_IPTABLES, $(P_V4)ip_tables, lt 6\.12)/a$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT,CONFIG_IP_NF_IPTABLES_LEGACY, $(P_V4)ip_tables, ge 6.12),))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET)))' "$include_netfilter_mk"; then
        echo "Updating IPT_CORE userland mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET)))@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, lt 6.12)))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP_NF_IPTABLES, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, lt 6\.12))/a$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_CORE,CONFIG_IP_NF_IPTABLES_LEGACY, xt_standard ipt_icmp xt_tcp xt_udp xt_comment xt_set xt_SET, ge 6.12)))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables),))' "$include_netfilter_mk"; then
        echo "Updating NF_IPT6 mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables),))@$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables, lt 6.12),))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP6_NF_IPTABLES, $(P_V6)ip6_tables, lt 6\.12)/a$(eval $(if $(NF_KMOD),$(call nf_add,NF_IPT6,CONFIG_IP6_NF_IPTABLES_LEGACY, $(P_V6)ip6_tables, ge 6.12),))' "$include_netfilter_mk"
    fi

    if grep -q '$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6)))' "$include_netfilter_mk"; then
        echo "Updating IPT_IPV6 userland mapping for Linux 6.12/6.18..."
        sed -i 's@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6)))@$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES, ip6t_icmp6, lt 6.12)))@' "$include_netfilter_mk"
        sed -i '/CONFIG_IP6_NF_IPTABLES, ip6t_icmp6, lt 6\.12))/a$(eval $(if $(NF_KMOD),,$(call nf_add,IPT_IPV6,CONFIG_IP6_NF_IPTABLES_LEGACY, ip6t_icmp6, ge 6.12)))' "$include_netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+!LINUX_6_12:kmod-iptables' "$netfilter_mk"; then
        echo "Applying netfilter kmod clash workaround for Linux 6.12/6.18..."
        sed -i 's/DEPENDS:=+!LINUX_6_12:kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+kmod-iptables' "$netfilter_mk"; then
        echo "Applying netfilter kmod clash workaround for Linux 6.12/6.18..."
        sed -i 's/DEPENDS:=+kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+(!LINUX_6_12&&!LINUX_6_18):kmod-iptables' "$netfilter_mk"; then
        echo "Normalizing netfilter kmod clash workaround expression..."
        sed -i 's/DEPENDS:=+(!LINUX_6_12\&\&!LINUX_6_18):kmod-iptables/DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables/' "$netfilter_mk"
    fi

    if grep -q 'DEPENDS:=+(!(LINUX_6_12||LINUX_6_18)):kmod-iptables' "$netfilter_mk"; then
        if netfilter_kmod_clash_include_fixed "$include_netfilter_mk"; then
            return 0
        fi

        echo "Netfilter include clash workaround target not found in $include_netfilter_mk" >&2
        return 1
    fi

    if netfilter_kmod_clash_include_fixed "$include_netfilter_mk"; then
        echo "Netfilter kmod-iptables dependency target not present; include workaround already applied"
        return 0
    fi

    echo "Netfilter kmod clash workaround target not found in $netfilter_mk" >&2
    return 1
}


# owrt 分支把 nf_conntrack_bridge 拆成独立包 kmod-nf-conntrack-bridge, 并在
# firewall4 的 DEPENDS 里加了 +kmod-nf-conntrack-bridge, 但 include/netfilter.mk
# 里旧的 NFT_BRIDGE 归属没删: nf_conntrack_bridge.ko 同时被 kmod-nft-bridge
# (NFT_BRIDGE 组) 和 kmod-nf-conntrack-bridge (FILES) 认领, 安装阶段 opkg 报
# check_data_file_clashes: .../lib/modules/x/nf_conntrack_bridge.ko
# 已由 kmod-nf-conntrack-bridge 提供, 导致 package/install 失败 (Error 255)。
# 处理: 从 NFT_BRIDGE 组移除该模块, 由独立包提供 (其自带 AutoProbe)。
fix_nf_conntrack_bridge_dup() {
    local include_netfilter_mk="$BUILD_DIR/include/netfilter.mk"
    local netfilter_mk="$BUILD_DIR/package/kernel/linux/modules/netfilter.mk"
    local firewall4_mk="$BUILD_DIR/package/network/config/firewall4/Makefile"

    [ -f "$include_netfilter_mk" ] || return 0
    [ -f "$netfilter_mk" ] || return 0

    # 没有独立 kmod 包 (如 main 分支) 时保持原样, 否则会让 nf_conntrack_bridge.ko 没人打包
    if ! grep -q '^define KernelPackage/nf-conntrack-bridge' "$netfilter_mk"; then
        return 0
    fi

    # 没有包依赖独立 kmod 时也不会同时安装, 不存在 clash, 不动
    if [ -f "$firewall4_mk" ] && ! grep -q '+kmod-nf-conntrack-bridge' "$firewall4_mk"; then
        return 0
    fi

    if grep -q 'nf_add,NFT_BRIDGE,CONFIG_NF_CONNTRACK_BRIDGE' "$include_netfilter_mk"; then
        sed -i '/nf_add,NFT_BRIDGE,CONFIG_NF_CONNTRACK_BRIDGE/d' "$include_netfilter_mk"
        echo "已修复 nf_conntrack_bridge.ko 归属冲突: 从 NFT_BRIDGE 移除, 保留独立 kmod-nf-conntrack-bridge"
    else
        echo "nf_conntrack_bridge.ko 归属冲突已修复 (跳过)"
    fi
}


install_pbr_cmcc() {
    local pbr_pkg_dir="$BUILD_DIR/package/feeds/packages/pbr"
    local pbr_dir="$pbr_pkg_dir/files/usr/share/pbr"
    local pbr_conf="$pbr_pkg_dir/files/etc/config/pbr"
    local pbr_makefile="$pbr_pkg_dir/Makefile"

    if [ -d "$pbr_pkg_dir" ]; then
        echo "正在安装 PBR CMCC 配置文件..."
        install -Dm644 "$BASE_PATH/patches/pbr.user.cmcc" "$pbr_dir/pbr.user.cmcc"
        install -Dm644 "$BASE_PATH/patches/pbr.user.cmcc6" "$pbr_dir/pbr.user.cmcc6"

        if [ -f "$pbr_makefile" ]; then
            if ! grep -q "pbr.user.cmcc" "$pbr_makefile"; then
                echo "正在修改 PBR Makefile 添加安装规则..."
                sed -i '/pbr.user.netflix.*\$(1)/a\
	$(INSTALL_DATA) ./files/usr/share/pbr/pbr.user.cmcc $(1)/usr/share/pbr/pbr.user.cmcc\
	$(INSTALL_DATA) ./files/usr/share/pbr/pbr.user.cmcc6 $(1)/usr/share/pbr/pbr.user.cmcc6' "$pbr_makefile"
            fi
        fi
    fi

    if [ -f "$pbr_conf" ]; then
        if ! grep -q "pbr.user.cmcc" "$pbr_conf"; then
            echo "正在添加 PBR CMCC 配置条目..."
            sed -i "/option path '\/usr\/share\/pbr\/pbr.user.netflix'/,/option enabled '0'/{
                /option enabled '0'/a\\
\\
config include\\
	option path '/usr/share/pbr/pbr.user.cmcc'\\
	option enabled '0'\\
\\
config include\\
	option path '/usr/share/pbr/pbr.user.cmcc6'\\
	option enabled '0'
            }" "$pbr_conf"
        fi
    fi
}


fix_pbr_ip_forward() {
    local pbr_pkg_dir="$BUILD_DIR/package/feeds/packages/pbr"
    local pbr_init_script="$pbr_pkg_dir/files/etc/init.d/pbr"

    if [ ! -d "$pbr_pkg_dir" ]; then
        echo "PBR package directory not found: $pbr_pkg_dir"
        return 1
    fi

    if [ ! -f "$pbr_init_script" ]; then
        echo "PBR init script not found: $pbr_init_script"
        return 1
    fi

    # 已包含 enabled 判断时无需重复修正。
    if grep -q '\[ -n "$enabled" \] && \[ -n "$strict_enforcement" \]' "$pbr_init_script"; then
        echo "PBR IP Forward fix already applied"
        return 0
    fi

    # 上游代码已变化时直接跳过。
    if ! grep -q '\[ -n "$strict_enforcement" \] && \[ "$(cat /proc/sys/net/ipv4/ip_forward)"' "$pbr_init_script"; then
        echo "PBR IP Forward: 未找到需要修复的代码，可能上游已修复或此版本无此问题"
        return 0
    fi

    echo "正在应用 PBR IP Forward 修复..."
    # strict_enforcement 生效前先确认 pbr 已启用。
    sed -i 's/\[ -n "\$strict_enforcement" \] && \[ "\$(cat \/proc\/sys\/net\/ipv4\/ip_forward)"/\[ -n "\$enabled" \] \&\& \[ -n "\$strict_enforcement" \] \&\& \[ "\$(cat \/proc\/sys\/net\/ipv4\/ip_forward)"/' "$pbr_init_script"

    if grep -q '\[ -n "$enabled" \] && \[ -n "$strict_enforcement" \]' "$pbr_init_script"; then
        echo "PBR IP Forward 修复应用成功"
        return 0
    else
        echo "修复应用失败：未找到预期的修复内容"
        return 1
    fi
}

fix_quectel_cm() {
    local makefile_path="$BUILD_DIR/package/feeds/packages/quectel-cm/Makefile"
    local cmake_patch_path="$BUILD_DIR/package/feeds/packages/quectel-cm/patches/020-cmake.patch"

    if [ -f "$makefile_path" ]; then
        echo "正在修复 quectel-cm Makefile..."

        sed -i '/^PKG_SOURCE:=/d' "$makefile_path"
        sed -i '/^PKG_SOURCE_URL:=@IMMORTALWRT/d' "$makefile_path"
        sed -i '/^PKG_HASH:=/d' "$makefile_path"

        sed -i '/^PKG_RELEASE:=/a\
\
PKG_SOURCE_PROTO:=git\
PKG_SOURCE_URL:=https://github.com/Carton32/quectel-CM.git\
PKG_SOURCE_VERSION:=$(PKG_VERSION)\
PKG_MIRROR_HASH:=skip' "$makefile_path"

        sed -i 's/^PKG_RELEASE:=2$/PKG_RELEASE:=3/' "$makefile_path"

        echo "quectel-cm Makefile 修复完成。"
    fi

    if [ -f "$cmake_patch_path" ]; then
        sed -i 's/-cmake_minimum_required(VERSION 2\.4)$/-cmake_minimum_required(VERSION 2.4) /' "$cmake_patch_path"
        sed -i 's/project(quectel-CM)$/project(quectel-CM) /' "$cmake_patch_path"
    fi
}


set_nginx_default_config() {
    local nginx_config_path="$BUILD_DIR/feeds/packages/net/nginx-util/files/nginx.config"
    if [ -f "$nginx_config_path" ]; then
        cat >"$nginx_config_path" <<EOF
config main 'global'
        option uci_enable 'true'

config server '_lan'
        list listen '443 ssl default_server'
        list listen '[::]:443 ssl default_server'
        option server_name '_lan'
        list include 'restrict_locally'
        list include 'conf.d/*.locations'
        option uci_manage_ssl 'self-signed'
        option ssl_certificate '/etc/nginx/conf.d/_lan.crt'
        option ssl_certificate_key '/etc/nginx/conf.d/_lan.key'
        option ssl_session_cache 'shared:SSL:32k'
        option ssl_session_timeout '64m'
        option access_log 'off; # logd openwrt'

config server 'http_only'
        list listen '80'
        list listen '[::]:80'
        option server_name 'http_only'
        list include 'conf.d/*.locations'
        option access_log 'off; # logd openwrt'
EOF
    fi

    local nginx_template="$BUILD_DIR/feeds/packages/net/nginx-util/files/uci.conf.template"
    if [ -f "$nginx_template" ]; then
        if ! grep -q "client_body_in_file_only clean;" "$nginx_template"; then
            sed -i "/client_max_body_size 128M;/a\\
\tclient_body_in_file_only clean;\\
\tclient_body_temp_path /mnt/tmp;" "$nginx_template"
        fi
    fi

    local luci_support_script="$BUILD_DIR/feeds/packages/net/nginx/files-luci-support/60_nginx-luci-support"

    if [ -f "$luci_support_script" ]; then
        if ! grep -q "client_body_in_file_only off;" "$luci_support_script"; then
            echo "正在为 Nginx ubus location 配置应用修复..."
            sed -i "/ubus_parallel_req 2;/a\\        client_body_in_file_only off;\\n        client_max_body_size 1M;" "$luci_support_script"
        fi
    fi
}


update_uwsgi_limit_as() {
    local cgi_io_ini="$BUILD_DIR/feeds/packages/net/uwsgi/files-luci-support/luci-cgi_io.ini"
    local webui_ini="$BUILD_DIR/feeds/packages/net/uwsgi/files-luci-support/luci-webui.ini"

    if [ -f "$cgi_io_ini" ]; then
        sed -i 's/^limit-as = .*/limit-as = 8192/g' "$cgi_io_ini"
    fi

    if [ -f "$webui_ini" ]; then
        sed -i 's/^limit-as = .*/limit-as = 8192/g' "$webui_ini"
    fi
}

# VIKINGYFY 上游 900-hostapd-update-muedca-params.patch 在 4 处无条件访问
# conf->he_mu_edca (hostapd/ctrl_iface.c、src/ap/drv_callbacks.c、src/ap/hostapd.c、
# src/ap/wmm.c), 未用 #ifdef CONFIG_IEEE80211AX 保护。11ax 设备编译时成员存在
# 不受影响; 无 11ax 的目标 (如 G18 Pro / MT7615 开源 WiFi) 会报
# "'struct hostapd_config' has no member named 'he_mu_edca'"。
# 修改版 900 补丁把 4 处访问包进 #ifdef, 对 11ax 设备行为零变化, 对所有设备生效。
fix_hostapd_muedca_900() {
    local patch_src="$SCRIPT_DIR/patches/hostapd_fix/900-hostapd-update-muedca-params.patch"
    local patch_dir="$BUILD_DIR/package/network/services/hostapd/patches"
    local patch_dst="$patch_dir/900-hostapd-update-muedca-params.patch"

    if [ ! -f "$patch_src" ]; then
        echo "错误: hostapd 900 补丁不存在: $patch_src" >&2
        return 1
    fi

    if [ ! -d "$patch_dir" ]; then
        echo "错误: hostapd patches 目录不存在: $patch_dir" >&2
        return 1
    fi

    # 只在源码树自带该补丁时才覆盖。owrt 分支既无此补丁, mt76 也不发
    # NL80211_CMD_UPDATE_HE_MUEDCA_PARAMS, 强行注入会因 hostapd 2026.11.06 上下文
    # 不同只能带 fuzz 落盘, 把 enum nl80211_commands 尾部锚点搅乱, 导致上游
    # 926-AP-MLD-follow-the-AP-Removal-Timer 的 nl80211_copy.h hunk 失败。
    if [ ! -f "$patch_dst" ]; then
        echo "hostapd 上游无 MU-EDCA 补丁, 本分支无该特性, 跳过注入 (900)"
        return 0
    fi

    echo "正在覆盖注入 hostapd MU-EDCA 补丁 (900, 已加 ifdef 保护)..."
    cp -f "$patch_src" "$patch_dst"

    if [ -f "$patch_dst" ]; then
        echo "hostapd 900 补丁覆盖成功: $(basename "$patch_dst")"
        return 0
    else
        echo "错误: hostapd 900 补丁覆盖失败" >&2
        return 1
    fi
}

# luci-theme-argon (官方源 jerrykuku, LUCI_BASENAME=argon-config, v3.0.0) 与
# 上游 luci 的 luci-app-argon-config (26.293, 上游近期新增) 会产出同名翻译包
# luci-i18n-argon-config-zh-cn。opkg 版本排序 26.293 > v3.0.0, rootfs 安装时
# 选择 26.293 版, 其依赖 luci-app-argon-config 主包, 而该主包未被选择安装
# -> "cannot find dependency luci-app-argon-config" -> package/install
# Error 255 构建失败 (G68 run 39535281197 实证)。
#
# 已证事实 (G18 run 39517429254 固件 manifest 实证): theme 官方源 v3.0.0 的
# i18n (luci-i18n-argon-config-zh-cn v3.0.0) 只依赖 luci-theme-argon, 不依赖
# luci-app-argon-config 主包; G18 固件无 luci-app-argon-config 主包也装成功。
# 因此只需消除 26.293 覆盖源即可, 无需安装任何额外主包。
#
# 修复 (保留中文, 所有设备生效):
#   1) 删除上游 luci-app-argon-config 整个包目录。26.293 的 i18n/主包定义
#      一并消失, bin 不再产出 26.293 i18n, 不会覆盖 theme 的 v3.0.0;
#      feeds install -a -f 时唯一 luci-app-argon-config 定义来源 =
#      luci-theme-argon 内置 compat/ (即使被收集也无害, 固件不安装它)。
#   2) 保留 luci-theme-argon 的所有 argon-config.po (v3.0.0 中文翻译保留)。
#   3) touch theme 与 compat 的 Makefile, 强制 feeds 重扫。
# 结果: 所有设备的 luci-i18n-argon-config-zh-cn 稳定为 v3.0.0 (theme 版),
# 依赖 luci-theme-argon (已装), 编译成功且 argon 配置界面保持中文。
fix_argon_config_i18n_duplicate() {
    local app_dir="$BUILD_DIR/feeds/luci/applications/luci-app-argon-config"
    local theme_dir="$BUILD_DIR/feeds/luci/themes/luci-theme-argon"
    local compat_mk="$theme_dir/compat/luci-app-argon-config/Makefile"
    local changed=0

    # 1) 上游 luci-app-argon-config: 删除整个包目录 (26.293 定义与 i18n 产出源)。
    if [ -d "$app_dir" ]; then
        echo "正在移除上游 luci-app-argon-config 包目录 (消除 26.293 冲突源)..."
        rm -rf "$app_dir"
        changed=1
    fi

    # 2) touch theme Makefile 与 compat Makefile, 强制 feeds 重扫。
    if [ -f "$theme_dir/Makefile" ]; then
        touch "$theme_dir/Makefile"
        changed=1
    fi
    if [ -f "$compat_mk" ]; then
        touch "$compat_mk"
        changed=1
    fi

    if [ "$changed" -eq 1 ]; then
        echo "argon i18n 冲突修复完成: 上游 app 已移除, theme 中文翻译保留, compat 已 touch 触发重扫"
    else
        echo "argon i18n 冲突修复: 上游 app 不存在 (已修复或结构变化), 跳过"
    fi

    return 0
}
