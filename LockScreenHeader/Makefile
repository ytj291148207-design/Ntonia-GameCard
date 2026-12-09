ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME ?= rootless
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LockScreenHeader
LockScreenHeader_FILES = Tweak.xm
LockScreenHeader_CFLAGS = -fobjc-arc
LockScreenHeader_FRAMEWORKS = Foundation UIKit CoreFoundation CydiaSubstrate

BUNDLE_NAME = LockScreenHeaderSettings
LockScreenHeaderSettings_FILES = SettingsController.m
LockScreenHeaderSettings_INSTALL_PATH = /Library/PreferenceBundles
LockScreenHeaderSettings_FRAMEWORKS = Foundation UIKit
LockScreenHeaderSettings_CFLAGS = -fobjc-arc -fno-autolink
LockScreenHeaderSettings_LDFLAGS = -undefined dynamic_lookup
LockScreenHeaderSettings_RESOURCE_DIRS = SettingsResources

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
