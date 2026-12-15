TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e
# Rootless by default; "make package FINALPACKAGE=1 ROOTFUL=1" builds the rootful package.
ifneq ($(ROOTFUL),1)
THEOS_PACKAGE_SCHEME = rootless
endif

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AgenticiDeviceControl
AgenticiDeviceControl_FILES = Tweak.x
AgenticiDeviceControl_CFLAGS = -fobjc-arc
AgenticiDeviceControl_FRAMEWORKS = UIKit AVFoundation CoreVideo CoreMedia QuartzCore CoreImage ImageIO

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += cli
include $(THEOS_MAKE_PATH)/aggregate.mk

after-install::
	install.exec "aic respring 2>/dev/null || respring 2>/dev/null || sbreload"
