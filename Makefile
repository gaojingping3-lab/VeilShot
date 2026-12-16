THEOS_PACKAGE_SCHEME = roothide
TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard Preferences

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = VeilShot

VeilShot_FILES = Tweak.x
VeilShot_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function
VeilShot_FRAMEWORKS = UIKit Foundation CoreFoundation CoreGraphics QuartzCore Vision

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += VeilShotPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk
