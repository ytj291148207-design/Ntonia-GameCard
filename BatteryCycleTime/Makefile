ARCHS = arm64 arm64e
TARGET = iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME ?= rootless
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = BatteryCycleTime
BatteryCycleTime_FILES = Tweak.xm
BatteryCycleTime_CFLAGS = -fobjc-arc
BatteryCycleTime_FRAMEWORKS = Foundation UIKit CoreFoundation CydiaSubstrate

include $(THEOS_MAKE_PATH)/tweak.mk
