TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = SFCookie
SFCookie_FILES = SFCookie.m
SFCookie_CFLAGS = -fobjc-arc
SFCookie_FRAMEWORKS = UIKit Foundation WebKit

include $(THEOS_MAKE_PATH)/tweak.mk
