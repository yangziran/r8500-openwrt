#!/bin/sh
# Shared helper: enable every radio and give each band a default SSID.
# Sourced by 99-r8500-defaults (uci-defaults) and 99-r8500-wifi (hotplug).

r8500_wifi_enable() {
	[ -s /etc/config/wireless ] || /sbin/wifi config
	[ -s /etc/config/wireless ] || return 1

	local s b i=0
	for s in $(uci show wireless 2>/dev/null | sed -n 's/^wireless\.\([^.]*\)=wifi-device$/\1/p'); do
		uci -q set "wireless.$s.disabled=0"
		# 监管国 CN：本固件面向国内环境（2026-12 实测 CN/AU 功率零差异——CLM
		# blob 全域 20dBm 封顶——CN 最合规，且 5.8G 段法定功率余量最大）。
		uci -q set "wireless.$s.country=CN"
		# 覆盖优先：cell_density=3 低密度档 = 功率/覆盖最大档。
		uci -q set "wireless.$s.cell_density=3"
		b=$(uci -q get "wireless.$s.band")
		case "$b" in
		2g)
			uci -q set "wireless.default_$s.ssid=R8500"
			# 密集住宅 2.4G 用 20MHz 更稳：40MHz 与邻居互相踩踏，远端
			# 有效吞吐反而差（2026-12 实测扫描后定型）。
			uci -q set "wireless.$s.htmode=HT20"
			uci -q delete "wireless.$s.noscan"
			;;
		5g|6g)
			i=$((i+1)); uci -q set "wireless.default_$s.ssid=R8500-5G-$i"
			# 本机射频固件上限 VHT80（无 160MHz），显式写出，防止生成器
			# 在个别版本回退 HT40。
			uci -q set "wireless.$s.htmode=VHT80"
			;;
		esac
		# encryption stays "none" (open). Set a password in LuCI after first boot.
		# 25.12 的 mac80211.uc 生成器对没有板级默认的机型把 wifi-iface 写成
		# disabled=1（不广播开放 AP 的安全默认）。这里既然显式启用了射频，
		# AP 也要一并启用，否则三个射频空跑（v1 出厂实测踩到）。
		uci -q set "wireless.default_$s.disabled=0"
		# 802.11k/v：合并 SSID 与 DAWN band steering 的基础（k=邻居报告，
		# v=网络辅助漫游；v 需要 full 版 wpad 的 WNM，seed 已换 wpad-mbedtls）。
		uci -q set "wireless.default_$s.ieee80211k=1"
		uci -q set "wireless.default_$s.bss_transition=1"
	done
	# 三频 LED：6.12 的 netdev 触发器用 link/tx/rx 布尔属性（没有 mode 文件）。
	# link=1 → 射频在就常亮；tx/rx=1 → 有数据流时闪烁；射频关闭 carrier down → 灭。
	# 注意：重设 device_name 会把这三个标志清零，所以只在首次绑定后设置标志。
	for spec in "2ghz phy1-ap0" "5ghz-1 phy2-ap0" "5ghz-2 phy0-ap0"; do
		set -- $spec
		l="/sys/class/leds/bcm53xx:white:$1"
		[ -e "$l/link" ] || continue
		if [ "$(cat "$l/device_name" 2>/dev/null)" != "$2" ]; then
			echo netdev > "$l/trigger" 2>/dev/null
			echo "$2" > "$l/device_name" 2>/dev/null
		fi
		echo 1 > "$l/link" 2>/dev/null
		echo 1 > "$l/tx" 2>/dev/null
		echo 1 > "$l/rx" 2>/dev/null
	done
	uci commit wireless
	return 0
}
