ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = BatteryCycleTime
BatteryCycleTime_FILES = Tweak.xm BatteryCharge.m BCHIDSensors.m
BatteryCycleTime_CFLAGS = -fobjc-arc
BatteryCycleTime_FRAMEWORKS = Foundation UIKit CoreFoundation IOKit CydiaSubstrate

BUNDLE_NAME = BatteryCycleTimeSettings
BatteryCycleTimeSettings_FILES = SettingsController.m ChargeUI.m BCTheme.m BatteryPower.m BatteryCharge.m BCHIDSensors.m
BatteryCycleTimeSettings_INSTALL_PATH = /Library/PreferenceBundles
BatteryCycleTimeSettings_FRAMEWORKS = Foundation UIKit IOKit
BatteryCycleTimeSettings_LIBRARIES = sqlite3
BatteryCycleTimeSettings_CFLAGS = -fobjc-arc -fno-autolink
BatteryCycleTimeSettings_LDFLAGS = -undefined dynamic_lookup
BatteryCycleTimeSettings_RESOURCE_DIRS = SettingsResources

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
