TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = FilzaApplySandboxExt

# --- Tweak + sandbox escape ---
FilzaApplySandboxExt_FILES = Tweak.m sandbox_escape.m apfs_own.m

# --- kexploit ---
FilzaApplySandboxExt_FILES += kexploit/kexploit_opa334.m kexploit/krw.m kexploit/kutils.m kexploit/offsets.m kexploit/vnode.m

# --- utils ---
FilzaApplySandboxExt_FILES += utils/file.c utils/hexdump.c utils/process.c

# --- kpf ---
FilzaApplySandboxExt_FILES += kpf/patchfinder.m

# --- XPF ---
FilzaApplySandboxExt_FILES += XPF/src/xpf.c XPF/src/common.c XPF/src/decompress.c XPF/src/bad_recovery.c XPF/src/non_ppl.c XPF/src/ppl.c

# --- ChOma ---
FilzaApplySandboxExt_FILES += XPF/external/ChOma/src/arm64.c XPF/external/ChOma/src/Base64.c XPF/external/ChOma/src/BufferedStream.c XPF/external/ChOma/src/CodeDirectory.c XPF/external/ChOma/src/CSBlob.c XPF/external/ChOma/src/DER.c XPF/external/ChOma/src/DyldSharedCache.c XPF/external/ChOma/src/Entitlements.c XPF/external/ChOma/src/Fat.c XPF/external/ChOma/src/FileStream.c XPF/external/ChOma/src/Host.c XPF/external/ChOma/src/MachO.c XPF/external/ChOma/src/MachOLoadCommand.c XPF/external/ChOma/src/MemoryStream.c XPF/external/ChOma/src/PatchFinder.c XPF/external/ChOma/src/PatchFinder_arm64.c XPF/external/ChOma/src/Util.c

# --- Terminus (iOS 27.0 - 27.2.1): ANE kernel r/w, patchfinder, tokens ---
TERMINUS_OBJC = terminus_bridge.m \
    terminus/krw/krw.m terminus/krw/krw_api.m terminus/krw/transport.m \
    terminus/krw/hwx_layout.m terminus/krw/target_profile.m \
    terminus/krw/libkrw_conformance.m terminus/krw/sandbox_token.m \
    terminus/third_party/libgrabkernel2/src/appledb.m \
    terminus/third_party/libgrabkernel2/src/grabkernel.m \
    terminus/third_party/libgrabkernel2/src/utils.m \
    terminus/third_party/partial/src/partial.m
FilzaApplySandboxExt_FILES += $(TERMINUS_OBJC) \
    terminus/kaslr/kaslr_slide.c terminus/kaslr/leak.c terminus/kpf/kpf.c

TERMINUS_INCLUDES = -I$(PWD)/terminus/krw -I$(PWD)/terminus/kaslr -I$(PWD)/terminus/kpf \
    -I$(PWD)/terminus/third_party/libgrabkernel2/include \
    -I$(PWD)/terminus/third_party/partial/include \
    -Dgrab_kernelcache=terminus_grab_kernelcache
# Terminus is written for ARC; the rest of the tweak is not.
$(foreach f,$(TERMINUS_OBJC),$(eval $(f)_CFLAGS = -fobjc-arc $(TERMINUS_INCLUDES)))
terminus/kaslr/kaslr_slide.c_CFLAGS = $(TERMINUS_INCLUDES)
terminus/kaslr/leak.c_CFLAGS = $(TERMINUS_INCLUDES)
terminus/kpf/kpf.c_CFLAGS = $(TERMINUS_INCLUDES)

# The HWX carriers travel inside the dylib (segment __HWX), so the injected
# tweak needs no bundle resources.
TERMINUS_HWX = read read_h12 read_h13 write_max write_exact6 zero zero_h12 zero_h13 zero_h18
FilzaApplySandboxExt_LDFLAGS += $(foreach t,$(TERMINUS_HWX),-Wl,-sectcreate,__HWX,__$(t),$(PWD)/terminus/resources/$(t)_template.hwx)
FilzaApplySandboxExt_LDFLAGS += -lcompression

# --- Flags ---
FilzaApplySandboxExt_CFLAGS = -I$(PWD) -I$(PWD)/XPF/src -I$(PWD)/XPF/external/ChOma/include \
    -Wno-unused-function -Wno-unused-variable -Wno-unused-but-set-variable \
    -Wno-incompatible-pointer-types -Wno-incompatible-pointer-types-discards-qualifiers \
    -Wno-deprecated-declarations -Wno-nonportable-include-path -Wno-format

FilzaApplySandboxExt_CCFLAGS = $(FilzaApplySandboxExt_CFLAGS)
FilzaApplySandboxExt_OBJCFLAGS = $(FilzaApplySandboxExt_CFLAGS)
FilzaApplySandboxExt_OBJCCFLAGS = $(FilzaApplySandboxExt_CFLAGS)

FilzaApplySandboxExt_FRAMEWORKS = UIKit Foundation IOKit CoreFoundation
FilzaApplySandboxExt_PRIVATE_FRAMEWORKS = IOSurface
FilzaApplySandboxExt_LIBRARIES = z sandbox

FilzaApplySandboxExt_INSTALL_TARGET_PROCESSES = Filza

include $(THEOS_MAKE_PATH)/tweak.mk
