# SPDX-License-Identifier: GPL-3.0-only

include $(TOPDIR)/rules.mk

PKG_NAME:=honk
PKG_VERSION:=0.1.0-beta.14
PKG_RELEASE:=1

PKG_LICENSE:=GPL-3.0-only
PKG_MAINTAINER:=atpd-project

include $(INCLUDE_DIR)/package.mk

define Package/honk
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Web Servers/Proxies
  TITLE:=honk eBPF transparent proxy gateway
  URL:=https://github.com/atpd-project/honk
  DEPENDS:=+ca-bundle +kmod-nft-queue +kmod-nft-tproxy +kmod-nft-socket
endef

define Package/honk/description
  honk is a high-performance Rust eBPF transparent proxy engine
  (static musl binary with embedded eBPF, jemalloc, Clash & Native API).
endef

define Package/honk/conffiles
/etc/honk/config.dae
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	@if [ ! -f "$(CURDIR)/files/honk-core" ]; then \
		echo "ERROR: $(CURDIR)/files/honk-core not found (should be produced by build-honk job)" >&2; \
		exit 1; \
	fi
	cp $(CURDIR)/files/honk-core $(PKG_BUILD_DIR)/honk-core
	chmod +x $(PKG_BUILD_DIR)/honk-core
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/honk/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/honk-core $(1)/usr/bin/honk-core
	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) $(CURDIR)/files/honk.init $(1)/etc/init.d/honk
	$(INSTALL_DIR) $(1)/etc/honk
	$(INSTALL_CONF) $(CURDIR)/files/config.dae $(1)/etc/honk/config.dae
endef

$(eval $(call BuildPackage,honk))
