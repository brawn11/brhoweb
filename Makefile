TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e
FINALPACKAGE := 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := BrhoWebTweak

BrhoWebTweak_FILES := Tweak.m
BrhoWebTweak_CFLAGS := -fobjc-arc -O2
BrhoWebTweak_FRAMEWORKS := UIKit Foundation WebKit

include $(THEOS_MAKE_PATH)/tweak.mk
