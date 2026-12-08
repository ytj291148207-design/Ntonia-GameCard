ARCHS = arm64 arm64e

# Pin the bundled patched SDK: Xcode's latest public SDK has no Preferences.framework.
TARGET := iphone:clang:16.5:15.0
TARGET_OS_DEPLOYMENT_VERSION = 15.0

include $(THEOS)/makefiles/common.mk

# arm64e 上必须关闭 class_ro 指针签名，否则注入后每个进程都会崩。
LX_PTRAUTH_FLAG := -fno-ptrauth-objc-class-ro
LX_PTRAUTH_SUPPORTED := $(shell $(TARGET_CC) -target arm64e-apple-ios15.0 -x objective-c \
	-fsyntax-only $(LX_PTRAUTH_FLAG) /dev/null >/dev/null 2>&1 && echo yes)

ifeq ($(LX_PTRAUTH_SUPPORTED),yes)
LX_PTRAUTH_CFLAGS := $(LX_PTRAUTH_FLAG)
else ifeq ($(filter arm64e,$(ARCHS)),)
LX_PTRAUTH_CFLAGS :=
else
$(error $(LX_PTRAUTH_FLAG) is not accepted by $(TARGET_CC), but arm64e is in ARCHS. \
Build on macOS with Xcode's clang, which supports this flag.)
endif

BUNDLE_NAME = BetterCCVPN

BetterCCVPN_BUNDLE_EXTENSION = bundle
BetterCCVPN_RESOURCE_DIRS = Resources
BetterCCVPN_CFLAGS = -fobjc-arc -Iheaders -ISources $(LX_PTRAUTH_CFLAGS)
BetterCCVPN_FILES = $(wildcard Sources/*.m)
BetterCCVPN_FRAMEWORKS = UIKit Foundation QuartzCore CoreFoundation ImageIO
BetterCCVPN_PRIVATE_FRAMEWORKS = Preferences
BetterCCVPN_LDFLAGS = Frameworks/ControlCenterUIKit.tbd
BetterCCVPN_INSTALL_PATH = /Library/ControlCenter/Bundles/

include $(THEOS_MAKE_PATH)/bundle.mk
