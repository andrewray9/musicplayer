TARGET := iphone:clang:latest:12.0
ARCHS = arm64
include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = JBPlayer
JBPlayer_FILES = main.m
JBPlayer_FRAMEWORKS = UIKit AVFoundation MediaPlayer Accelerate
JBPlayer_CFLAGS = -fobjc-arc
JBPlayer_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/application.mk
