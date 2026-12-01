TARGET := iphone:clang:latest:12.0
ARCHS = arm64

# 直接产出 IPA（TrollStore 用），而不是 .deb
PACKAGE_FORMAT = ipa

include $(THEOS)/makefiles/common.mk

# 内部编译名保持 OTAAgent（用户不可见，改它容易引发云编译失败）；
# 桌面图标显示名由 Resources/Info.plist 的 CFBundleDisplayName 设为「小旺数码」。
# Sources/*.m 为通配符，新增的 OTALicense.m 会自动参与编译。
APPLICATION_NAME = OTAAgent

OTAAgent_FILES = $(wildcard Sources/*.m)
OTAAgent_FRAMEWORKS = UIKit Foundation
OTAAgent_ARC = yes
# ldid 伪签并附带 entitlements（TrollStore 安装时保留这些权限）
OTAAgent_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/application.mk
