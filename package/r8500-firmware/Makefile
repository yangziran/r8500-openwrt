include $(TOPDIR)/rules.mk

PKG_NAME:=r8500-firmware
PKG_VERSION:=1.0
PKG_RELEASE:=1
PKG_LICENSE:=Proprietary
PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/r8500-firmware
  SECTION:=firmware
  CATEGORY:=Firmware
  TITLE:=Netgear R8500 Broadcom 4366b/4366c wireless blobs
  DEPENDS:=+kmod-brcmfmac
endef

define Package/r8500-firmware/description
  Two board-specific firmware blobs for the three radios of the Netgear R8500
  (active-antenna design): brcmfmac4366b/4366c-pcie.netgear,r8500.bin.
  Verified contents of cooluc's final 24.10.2 image: there are NO NVRAM .txt,
  .clm_blob or .txcap_blob files. Extracted by extract_blobs.py (project root).

  brcmfmac looks up <chip>-pcie.netgear,r8500.<ext> first, so these files
  override the generic linux-firmware blobs without conflicting with them.
  NOT redistributable: you must supply the files yourself.
endef

define Build/Prepare
endef

define Build/Compile
endef

define Package/r8500-firmware/install
	$(INSTALL_DIR) $(1)/lib/firmware/brcm
	$(CP) ./files/lib/firmware/brcm/* $(1)/lib/firmware/brcm/
endef

$(eval $(call BuildPackage,r8500-firmware))
