#!/bin/sh
# Shared helper: enable every radio and give each band a default SSID.
# Sourced by 99-r8500-defaults (uci-defaults) and 99-r8500-wifi (hotplug).

r8500_wifi_enable() {
	[ -s /etc/config/wireless ] || /sbin/wifi config
	[ -s /etc/config/wireless ] || return 1

	local s b i=0
	for s in $(uci show wireless 2>/dev/null | sed -n 's/^wireless\.\([^.]*\)=wifi-device$/\1/p'); do
		uci -q set "wireless.$s.disabled=0"
		b=$(uci -q get "wireless.$s.band")
		case "$b" in
			2g)     uci -q set "wireless.default_$s.ssid=R8500" ;;
			5g|6g)  i=$((i+1)); uci -q set "wireless.default_$s.ssid=R8500-5G-$i" ;;
		esac
		# encryption stays "none" (open). Set a password in LuCI after first boot.
		# 25.12 的 mac80211.uc 生成器对没有板级默认的机型把 wifi-iface 写成
		# disabled=1（不广播开放 AP 的安全默认）。这里既然显式启用了射频，
		# AP 也要一并启用，否则三个射频空跑（v1 出厂实测踩到）。
		uci -q set "wireless.default_$s.disabled=0"
	done
	uci commit wireless
	return 0
}
