TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TOOL_NAME = aic
aic_FILES = main.m
aic_CFLAGS = -fobjc-arc
aic_FRAMEWORKS = Foundation CoreGraphics ImageIO UIKit AVFoundation AudioToolbox CoreMedia
aic_CODESIGN_FLAGS = -Sent.plist
aic_INSTALL_PATH = /usr/bin

include $(THEOS_MAKE_PATH)/tool.mk
