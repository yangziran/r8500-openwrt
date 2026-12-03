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
	done
	uci commit wireless
	return 0
}
