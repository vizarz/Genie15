ARCHS = arm64 arm64e

TARGET := iphone:clang:latest:15.0

THEOS_PACKAGE_SCHEME = rootless

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Genie15

Genie15_FILES = Tweak.xm \
                GNGenieAnimator.m \
                GNIconPreview.m \
                GNMeshAnimator.m \
                GNNativeMesh.m \
                GNSystemAnimator.m

Genie15_CFLAGS = -fobjc-arc

Genie15_FRAMEWORKS = UIKit \
                     Foundation \
                     QuartzCore \
                     CoreGraphics \
                     SpriteKit

include $(THEOS_MAKE_PATH)/tweak.mk