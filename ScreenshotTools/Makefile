ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = ScreenshotServicesService SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ScreenshotTools
ScreenshotTools_FILES = Tweak.xm Overlay.m SquarePreview.m FrameConfig.c FrameDocument.m STFrame.m FrameSnapshot.c
ScreenshotTools_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
ScreenshotTools_LIBRARIES = z
ScreenshotTools_FRAMEWORKS = Foundation UIKit CoreGraphics QuartzCore Photos CoreImage ImageIO CydiaSubstrate

BUNDLE_NAME = ScreenshotToolsSettings ScreenshotToolsCC
ScreenshotToolsSettings_FILES = Settings/Settings.m Settings/FrameLibrary.m Settings/FrameEditor.m Settings/FrameZip.c FrameConfig.c FrameDocument.m STFrame.m FrameSnapshot.c
ScreenshotToolsSettings_INSTALL_PATH = /Library/PreferenceBundles
ScreenshotToolsSettings_RESOURCE_DIRS = Settings/Resources
ScreenshotToolsSettings_CFLAGS = -fobjc-arc -fno-autolink
# Preferences is already loaded by the Settings host; the CI SDK lacks its link stub.
ScreenshotToolsSettings_LDFLAGS = -undefined dynamic_lookup
ScreenshotToolsSettings_FRAMEWORKS = Foundation UIKit CoreFoundation CoreGraphics QuartzCore CoreImage ImageIO UniformTypeIdentifiers
ScreenshotToolsSettings_LIBRARIES = archive z
ScreenshotToolsSettings_INSTALL = 1

ScreenshotToolsCC_BUNDLE_NAME = ScreenshotToolsCC
ScreenshotToolsCC_FILES = ControlCenter/Module.m
ScreenshotToolsCC_INSTALL_PATH = /Library/ControlCenter/Bundles
ScreenshotToolsCC_RESOURCE_DIRS = ControlCenter/Resources
ScreenshotToolsCC_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
ScreenshotToolsCC_FRAMEWORKS = Foundation UIKit CoreFoundation
ScreenshotToolsCC_LDFLAGS = -undefined dynamic_lookup
ScreenshotToolsCC_INSTALL = 1

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk
