THEOS_PACKAGE_SCHEME = roothide
TARGET := iphone:clang:16.5:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = VeilShotPrefs

VeilShotPrefs_FILES = VSRootListController.m
VeilShotPrefs_FRAMEWORKS = UIKit Foundation CoreFoundation
VeilShotPrefs_PRIVATE_FRAMEWORKS = Preferences
VeilShotPrefs_INSTALL_PATH = /Library/PreferenceBundles
VeilShotPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/bundle.mk
