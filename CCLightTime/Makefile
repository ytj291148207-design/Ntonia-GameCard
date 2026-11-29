export THEOS_PACKAGE_SCHEME = rootless
export THEOS_PACKAGE_DIR = build

TARGET := iphone:clang:16.5:15.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = CCLightTimeModule
CCLightTimeModule_BUNDLE_EXTENSION = bundle
CCLightTimeModule_FILES = CCSleepSwitcherModule.m
CCLightTimeModule_RESOURCE_DIRS = Resources
CCLightTimeModule_FRAMEWORKS = UIKit CoreGraphics
CCLightTimeModule_PRIVATE_FRAMEWORKS = ControlCenterUIKit ManagedConfiguration
CCLightTimeModule_INSTALL_PATH = /Library/ControlCenter/Bundles
CCLightTimeModule_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/bundle.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
