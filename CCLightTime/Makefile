export THEOS_PACKAGE_SCHEME = rootless
export THEOS_PACKAGE_DIR = build

# iOS 16.0–17.3.1 目标：16.5 SDK、deployment target 15.0（向下兼容 15.x）。
TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CCLightTimeModule
CCLightTimeModule_BUNDLE_EXTENSION = bundle
CCLightTimeModule_FILES = CCSleepSwitcherModule.m
CCLightTimeModule_RESOURCE_DIRS = Resources
CCLightTimeModule_FRAMEWORKS = UIKit CoreGraphics QuartzCore
CCLightTimeModule_INSTALL_PATH = /Library/ControlCenter/Bundles
CCLightTimeModule_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR)/ci/include
# iOS 16+ 的 SpringBoard 只接受带 chained fixups 的 bundle；显式打开，
# 避免不同 Xcode/ld64 默认值差异导致 arm64e 加载失败。
CCLightTimeModule_LDFLAGS = -Wl,-fixup_chains
# The pinned SDK provides this stub. ManagedConfiguration is opened on demand.
CCLightTimeModule_PRIVATE_FRAMEWORKS = ControlCenterUIKit

include $(THEOS_MAKE_PATH)/bundle.mk

include $(THEOS_MAKE_PATH)/aggregate.mk
