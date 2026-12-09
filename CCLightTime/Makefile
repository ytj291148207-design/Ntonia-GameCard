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
# 不链接 ControlCenterUIKit：模块只用到协议/消息转发，运行时由 SpringBoard 提供；
# 这样 CCSupport 在「设置」进程里 load 本 bundle 时不会把 CCUI 框架拖进去。
# ManagedConfiguration 也是按需 dlopen。

include $(THEOS_MAKE_PATH)/bundle.mk

# 设置页：CCSupport 读取模块 Info.plist 里的 CCSPreferencesRootListController，
# 在「设置 → 控制中心」点模块时 push 这个类。只在 com.apple.Preferences 里注入，
# 这样 SpringBoard 侧不需要加载 Preferences.framework。
TWEAK_NAME = CCLightTimePrefs
CCLightTimePrefs_FILES = CCLightTimePrefs.m
CCLightTimePrefs_INSTALL_PATH = /Library/MobileSubstrate/DynamicLibraries
CCLightTimePrefs_FRAMEWORKS = UIKit Foundation
CCLightTimePrefs_CFLAGS = -fobjc-arc
# iOS 16/17 只认 chained fixups；PSListController/PSSpecifier 来自 Preferences.framework，
# 运行时才解析，动态查找即可。
CCLightTimePrefs_LDFLAGS = -Wl,-fixup_chains -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/tweak.mk

include $(THEOS_MAKE_PATH)/aggregate.mk
