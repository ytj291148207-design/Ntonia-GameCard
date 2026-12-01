export THEOS_PACKAGE_SCHEME = rootless
export THEOS_PACKAGE_DIR = build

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
# The pinned SDK provides this stub. ManagedConfiguration is opened on demand.
CCLightTimeModule_PRIVATE_FRAMEWORKS = ControlCenterUIKit

include $(THEOS_MAKE_PATH)/bundle.mk

include $(THEOS_MAKE_PATH)/aggregate.mk
