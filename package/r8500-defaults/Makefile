include $(TOPDIR)/rules.mk

PKG_NAME:=r8500-defaults
PKG_VERSION:=1.0
PKG_RELEASE:=25
PKG_LICENSE:=GPL-2.0
PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/r8500-defaults
  SECTION:=base
  CATEGORY:=Base system
  TITLE:=R8500 first-boot defaults (zh_CN, Wi-Fi on, LAN guard)
endef

define Package/r8500-defaults/description
  Applies once at first boot (uci-defaults), then deletes itself:
    * LuCI default language -> zh_cn (translations come from
      CONFIG_LUCI_LANG_zh_Hans in r8500.seed)
    * distro package feeds switched to the mirror baked in by build.sh
      (MIRROR=cn -> mirrors.tuna.tsinghua.edu.cn, MIRROR=official -> upstream)
    * LAN moved to 192.168.2.1, so an ONT at 192.168.1.x no longer shares
      the subnet
    * all three Wi-Fi radios enabled (open network, SSID R8500 /
      R8500-5G-1 / R8500-5G-2)

  Hotplug helpers stay resident:
    * /etc/hotplug.d/iface/90-r8500-ipguard - on the first WAN ifup, if the
      upstream gateway lives in the same /24 as LAN (e.g. upstream is also
      192.168.2.x), LAN moves to the next preset (192.168.30.1). Runs once,
      flagged by /etc/.r8500-ipguard.
    * /etc/hotplug.d/ieee80211/99-r8500-wifi - fallback that enables the
      radios if /etc/config/wireless was not generated yet when the
      uci-defaults script ran. Flagged by /etc/.r8500-wifi-on.
    * /etc/hotplug.d/iface/98-r8500-wandiag - read-only connectivity check
      20s after every WAN ifup (gateway/public ping, first-hop TCP, DNS,
      traceroute, WAN-port capture); result in /tmp/r8500-wandiag.log.
    * /etc/hotplug.d/iface/99-r8500-ipv6mode - when wan6 comes up, picks the LAN
      IPv6 mode from the upstream: delegated prefix present -> server; no prefix
      but the router itself reaches IPv6 -> relay (NDP proxy); neither -> ULA
      only so clients never try a black-holed IPv6. See README.

  Optional services ship "installed, not autostarted, not running": DDNS, KMS
  (vlmcsd), passwall/xray/haproxy, ZeroTier, appfilter (oaf), UPnP, nlbwmon,
  ksmbd, USB printer, socat, airconnect, wsdd2, eqos, smartdns, autoreboot.
  Only mosdns and (with the user's own config) frpc run; everything else is
  enabled on demand in System -> Startup.

  Disk support: block-mount (Mount Points page + boot-time automount) plus
  ext4/exfat/ntfs3/btrfs/vfat kernel modules and USB storage (UAS included).

  Online upgrade: when build.sh is given OTA_URL, luci-app-ota is added and
  /etc/uci-defaults/99-r8500-defaults points it at that manifest
  (fw-<branch>.json, see docs/发布与在线升级方案.md). /etc/r8500-release
  carries BUILD_DATE / R8500_RELEASE / R8500_BRANCH / R8500_VARIANT, written
  by build.sh for every build; the OTA client compares BUILD_DATE with the
  manifest's build_date, so this file must never be kept across sysupgrade.
endef

define Build/Prepare
endef

define Build/Compile
endef

define Package/r8500-defaults/install
	$(INSTALL_DIR) $(1)/etc
	$(INSTALL_DATA) ./files/etc/r8500-release $(1)/etc/
	$(INSTALL_DIR) $(1)/etc/uci-defaults
	$(INSTALL_BIN) ./files/etc/uci-defaults/99-r8500-defaults $(1)/etc/uci-defaults/
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/etc/init.d/r8500-usb-power $(1)/etc/init.d/
	$(INSTALL_DIR) $(1)/etc/hotplug.d/usb
	$(INSTALL_BIN) ./files/etc/hotplug.d/usb/99-r8500-usb-led $(1)/etc/hotplug.d/usb/
	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_BIN) ./files/etc/hotplug.d/iface/90-r8500-ipguard $(1)/etc/hotplug.d/iface/
	$(INSTALL_BIN) ./files/etc/hotplug.d/iface/95-frpc-on-wan $(1)/etc/hotplug.d/iface/
	$(INSTALL_BIN) ./files/etc/hotplug.d/iface/98-r8500-wandiag $(1)/etc/hotplug.d/iface/
	$(INSTALL_BIN) ./files/etc/hotplug.d/iface/99-r8500-ipv6mode $(1)/etc/hotplug.d/iface/
	$(INSTALL_DIR) $(1)/etc/hotplug.d/ieee80211
	$(INSTALL_BIN) ./files/etc/hotplug.d/ieee80211/99-r8500-wifi $(1)/etc/hotplug.d/ieee80211/
	$(INSTALL_DIR) $(1)/etc/sysctl.d
	$(INSTALL_DATA) ./files/etc/sysctl.d/*.conf $(1)/etc/sysctl.d/
	$(INSTALL_DIR) $(1)/etc/dnsmasq.d
	$(INSTALL_DATA) ./files/etc/dnsmasq.d/r8500-fallback.conf $(1)/etc/dnsmasq.d/
	$(INSTALL_DIR) $(1)/etc/nginx/conf.d
	$(INSTALL_DATA) ./files/etc/nginx/conf.d/00-r8500-http.conf $(1)/etc/nginx/conf.d/
	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d
	$(INSTALL_DATA) ./files/usr/share/luci/menu.d/zzz-r8500-menu.json $(1)/usr/share/luci/menu.d/
	$(INSTALL_DIR) $(1)/lib
	$(INSTALL_DATA) ./files/lib/r8500-wifi.sh $(1)/lib/
	$(INSTALL_DIR) $(1)/lib/upgrade/keep.d
	$(INSTALL_DATA) ./files/lib/upgrade/keep.d/r8500-defaults $(1)/lib/upgrade/keep.d/
endef

$(eval $(call BuildPackage,r8500-defaults))
