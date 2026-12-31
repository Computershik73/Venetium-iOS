# Copyright 2026 The Venetium-iOS Authors. GPL-3.0 (see LICENSE).
export THEOS ?= $(HOME)/theos

# Venetium for iOS: theos packages the engine, which GN and ninja build in
# the Chromium tree (tools/build-all.sh): the app bundle, its signature, the
# .deb and the .ipa. Nothing is compiled here.
#
#     make package ipa                 the armv7 engine of ~/vi/src/out/armv7
#     make package ipa VI_OUT=...      another build directory
#
#     make package ipa VI_ARCH=arm64   the arm64 engine, for iOS 11 and later
#
# 9.3 is the SDK theos packages with (as Troubadour's); the oldest iOS is
# 5.0, which the engine is linked for (11.0 for arm64).
VI_ARCH ?= armv7
ifeq ($(VI_ARCH),arm64)
TARGET := iphone:16.5:11.0
else
TARGET := iphone:9.3:5.0
endif
ARCHS := $(VI_ARCH)

# dpkg-deb refuses a tree with mode 777, which WSL gives everything on the
# Windows disk; the package is put together on the Linux disk (Troubadour).
export THEOS_STAGING_DIR ?= /tmp/theos-venetium/_

VI_OUT ?= $(HOME)/vi/src/out/$(VI_ARCH)
# (What a jailbreak of iOS 11 and later wants to know of an app: one without a
# sandbox. See entitlements-arm64.plist.)
ifeq ($(VI_ARCH),arm64)
ENTITLEMENTS = entitlements-arm64.plist
else
ENTITLEMENTS = entitlements.plist
endif

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/null.mk

APP_DIR = $(THEOS_STAGING_DIR)/Applications/Venetium.app
# What installs a newer version, as root (engine/venetium_ios/installer): not in
# the bundle, which a jailbreak may keep on the user's partition, where no program
# becomes root.
HELPER_DIR = $(THEOS_STAGING_DIR)/usr/libexec/venetium

# The engine and what it reads at start: its resources (content_shell.pak:
# Blink's, the network error pages', the interface's strings) and ICU's data.
after-stage::
	@mkdir -p "$(APP_DIR)" "$(HELPER_DIR)"
	@cp "$(VI_OUT)/Venetium" "$(APP_DIR)/Venetium"
	@cp "$(VI_OUT)/anywhere/vi_install" "$(HELPER_DIR)/vi_install"
	@cp "$(VI_OUT)/content_shell.pak" "$(APP_DIR)/"
	@cp "$(VI_OUT)/icudtl.dat" "$(APP_DIR)/"
	@for f in snapshot_blob.bin; do \
	   [ -f "$(VI_OUT)/$$f" ] && cp "$(VI_OUT)/$$f" "$(APP_DIR)/"; true; \
	 done
	@python3 ../tools/info-plist.py $(VI_ARCH) Resources/Info.plist "$(APP_DIR)/Info.plist"
# The interface's translations (l10n, vi_strings.h): <language>.lproj.
	@python3 ../tools/build-l10n.py compile l10n "$(APP_DIR)"
# The ad blocker's lists (tools/build-filters.sh), when they were built.
	@if [ -f "$(VI_OUT)/venetium_filters/filters.indexed" ]; then \
	   mkdir -p "$(APP_DIR)/filters" && \
	   cp "$(VI_OUT)/venetium_filters/filters.indexed" \
	      "$(VI_OUT)/venetium_filters/version.txt" \
	      "$(VI_OUT)/venetium_filters/LICENSE.txt" "$(APP_DIR)/filters/"; \
	 else echo "no ad blocker lists: tools/build-filters.sh"; fi
	@cp Resources/*.png "$(APP_DIR)/" 2>/dev/null || true
# The GL programs that pages are drawn with (tools/gl-programs.py).
	@[ $(VI_ARCH) = arm64 ] || cp Resources/programs-*.bin "$(APP_DIR)/" 2>/dev/null || true
# iOS 5 and 6 show an icon from /Applications as its file is: round corners and
# the shadow are in it (tools/make-icons.py).
	@[ $(VI_ARCH) = arm64 ] || cp Icons-rounded/*.png "$(APP_DIR)/"
# Rights: WSL gives everything 777, which LaunchServices refuses to register
# from iOS 7 on, silently (Troubadour's Makefile has the whole story).
	@find "$(THEOS_STAGING_DIR)" -type d -exec chmod 755 {} +
	@find "$(THEOS_STAGING_DIR)" -type f -exec chmod 644 {} +
	@chmod 755 "$(APP_DIR)/Venetium"
	@"$(THEOS)/toolchain/linux/iphone/bin/ldid" -Cadhoc \
	   -Iru.computershik.venetium.install -Sinstaller.plist \
	   "$(HELPER_DIR)/vi_install"
# (Setuid; the package's files are root's, dpkg-deb's --root-owner-group or
# fakeroot, and postinst says so again.)
	@chmod 4755 "$(HELPER_DIR)/vi_install"
# The signature: both digests (SHA-1 for iOS 5 to 10, SHA-256 from 11), an
# ad hoc one under the bundle's own name, with the entitlements a jailbroken
# device's JIT needs (dynamic-codesigning).
	@"$(THEOS)/toolchain/linux/iphone/bin/ldid" -Cadhoc -Iru.computershik.venetium \
	   -S$(ENTITLEMENTS) "$(APP_DIR)/Venetium"
	@echo "Venetium.app: $$(du -sh "$(APP_DIR)" | cut -f1)"

before-package::
	@chmod 755 "$(THEOS_STAGING_DIR)/DEBIAN"
	@python3 ../tools/info-plist.py --control $(VI_ARCH) "$(THEOS_STAGING_DIR)/DEBIAN/control"
# (The 64-bit app is larger.)
	@[ $(VI_ARCH) != arm64 ] || sed -i 's/^NEED_KB=150000$$/NEED_KB=185000/' "$(THEOS_STAGING_DIR)/DEBIAN/preinst"
	@for script in preinst postinst; do \
	   [ -f "$(THEOS_STAGING_DIR)/DEBIAN/$$script" ] && \
	     chmod 755 "$(THEOS_STAGING_DIR)/DEBIAN/$$script"; \
	 done; true
	@[ -f "$(THEOS_STAGING_DIR)/DEBIAN/control" ] && \
	   chmod 644 "$(THEOS_STAGING_DIR)/DEBIAN/control"; true

# Payload/Venetium.app in a zip, named after the .deb just made.
ipa:: package
	@rm -rf $(THEOS_STAGING_DIR)-ipa
	@mkdir -p $(THEOS_STAGING_DIR)-ipa/Payload
	@cp -r "$(APP_DIR)" $(THEOS_STAGING_DIR)-ipa/Payload/
# (Those of an .ipa it cuts to shape itself.)
	@cp Resources/Icon*.png $(THEOS_STAGING_DIR)-ipa/Payload/Venetium.app/
	@stem=`ls -t packages/*.deb | head -1 | xargs -n1 basename | sed 's/_iphoneos-arm.deb$$//'`; \
	 cd $(THEOS_STAGING_DIR)-ipa && zip -qry $(CURDIR)/packages/$$stem.ipa Payload; \
	 echo "packages/$$stem.ipa"

# For TrollStore (iOS 14.0 to 16.6.1, 16.7 RC and 17.0, no jailbreak): the same
# arm64 app under a name of its own, with rights that TrollStore can give. What
# installs updates of a .deb is not in it. A .tipa is an .ipa by another name.
# (Put together in a new directory each time; one that is there is not replaced.)
tipa:: stage
	@[ $(VI_ARCH) = arm64 ] || { echo "VI_ARCH=arm64 only"; exit 1; }
	@version=`sed -n 's/^Version: //p' control`; \
	 out="$(CURDIR)/packages-arm64/ru.computershik.venetium_$${version}_ios14-TrollStore.tipa"; \
	 [ ! -e "$$out" ] || { echo "$$out is there already"; exit 1; }; \
	 new=`mktemp -d /tmp/venetium-tipa.XXXXXX` && mkdir "$$new/Payload" && \
	 cp -r "$(APP_DIR)" "$$new/Payload/" && app="$$new/Payload/Venetium.app" && \
	 python3 ../tools/info-plist.py arm64-trollstore Resources/Info.plist "$$app/Info.plist" && \
	 chmod 644 "$$app/Info.plist" && \
	 "$(THEOS)/toolchain/linux/iphone/bin/ldid" -Cadhoc \
	   -Iru.computershik.venetium.trollstore -Sentitlements-trollstore.plist \
	   "$$app/Venetium" && \
	 cd "$$new" && zip -qry "$$out" Payload && ls -la "$$out"
