ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = ScreenshotServicesService

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ScreenshotTools
ScreenshotTools_FILES = Tweak.xm
ScreenshotTools_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
ScreenshotTools_FRAMEWORKS = Foundation UIKit PhotosUI CoreGraphics QuartzCore ImageIO CydiaSubstrate

include $(THEOS_MAKE_PATH)/tweak.mk
