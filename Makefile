# ZJTKit — Theos 构建（iOS 注入版 dylib）
#
# 产物：.theos/obj/ZJTKit.dylib
# 用法：
#   make DEBUG=0        → 只出 dylib（注入用）
#   make package        → 打 .deb（越狱机直装）
#
export ARCHS = arm64 arm64e
export TARGET = iphone:clang:latest:14.0

TWEAK_NAME = ZJTKit
ZJTKit_FILES = Tweak.xm \
               Sources/ZJTConfig.m \
               Sources/ZJTFrame.m \
               Sources/ZJTRolling.m \
               Sources/ZJTDeviceManager.m
ZJTKit_FRAMEWORKS = Foundation UIKit CoreBluetooth
ZJTKit_CFLAGS = -fobjc-arc -I$(THEOS_PROJECT_DIR) -Isrc -Wno-deprecated-declarations -Wno-unused-variable -Wno-unused-const-variable

include $(THEOS)/makefiles/common.mk
include $(THEOS_MAKE_PATH)/tweak.mk
