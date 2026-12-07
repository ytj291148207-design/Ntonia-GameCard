# 两个架构都编：macOS 上的 clang 能产出 arm64e 需要的 versioned/PAC ABI。
# 在 Linux 上本地编要手动 `make ARCHS=arm64`——那边的 clang 只产 0x02 子类型，
# 装进 A12+ 的 SpringBoard 会 SIGBUS。
ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = BatteryCycleTime
BatteryCycleTime_FILES = Tweak.xm BatteryCharge.m BCHIDSensors.m
BatteryCycleTime_CFLAGS = -fobjc-arc
BatteryCycleTime_FRAMEWORKS = Foundation UIKit CoreFoundation IOKit CydiaSubstrate

# BUNDLE_NAME 是空格分隔的列表，两个 bundle 要写在同一个赋值里，
# 分开写两次的话后一次会把前一次的实例列表整个覆盖掉。
BUNDLE_NAME = BatteryCycleTimeSettings BatteryCycleTimeCC

BatteryCycleTimeSettings_FILES = SettingsController.m ChargeUI.m BCTheme.m BatteryPower.m BatteryCharge.m BCHIDSensors.m
BatteryCycleTimeSettings_INSTALL_PATH = /Library/PreferenceBundles
BatteryCycleTimeSettings_FRAMEWORKS = Foundation UIKit IOKit
BatteryCycleTimeSettings_LIBRARIES = sqlite3
BatteryCycleTimeSettings_CFLAGS = -fobjc-arc -fno-autolink
BatteryCycleTimeSettings_LDFLAGS = -undefined dynamic_lookup
BatteryCycleTimeSettings_RESOURCE_DIRS = SettingsResources

# 控制中心模块：装进 /Library/ControlCenter/Bundles，由 ControlCenter 按
# Info.plist 的 NSPrincipalClass 加载。rootless 下会自动落到 /var/jb 下。
# BCCModuleSettingsController 是 CC 模块的设置页（CCSPreferencesRootListController），
# 也编进这个 bundle，与 BCCPanel.m 共用 -undefined dynamic_lookup 解析 Preferences。
BatteryCycleTimeCC_FILES = BCCModule.m BCCPanel.m BCCModuleSettingsController.m
BatteryCycleTimeCC_INSTALL_PATH = /Library/ControlCenter/Bundles
BatteryCycleTimeCC_FRAMEWORKS = Foundation UIKit QuartzCore
BatteryCycleTimeCC_CFLAGS = -fobjc-arc -fno-autolink
BatteryCycleTimeCC_LDFLAGS = -undefined dynamic_lookup
BatteryCycleTimeCC_RESOURCE_DIRS = CCResources

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
