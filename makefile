FRAMEWORK_PATH = -F/System/Library/PrivateFrameworks
FRAMEWORK      = -framework Carbon -framework Cocoa -framework CoreServices -framework CoreText -framework CoreVideo -framework SkyLight
CLI_FLAGS      =
VERSION        ?= 27.2.0
RELEASE_NAME   ?= yabai-ng
VERSION_PARTS  := $(subst ., ,$(VERSION))
VERSION_MAJOR  := $(word 1,$(VERSION_PARTS))
VERSION_MINOR  := $(word 2,$(VERSION_PARTS))
VERSION_PATCH  := $(word 3,$(VERSION_PARTS))
VERSION_FLAGS  = -DMAJOR=$(VERSION_MAJOR) -DMINOR=$(VERSION_MINOR) -DPATCH=$(VERSION_PATCH)
BUILD_FLAGS    = -std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
BUILD_PATH     = ./bin
DOC_PATH       = ./doc
SCRIPT_PATH    = ./scripts
ASSET_PATH     = ./assets
SMP_PATH       = ./examples
ARCH_PATH      = ./archive
DEV_BIN_DIR    ?= /opt/homebrew/bin
DEV_BIN        = $(DEV_BIN_DIR)/yabai
DEV_BUILD      = $(abspath $(BUILD_PATH)/yabai)
YABAI_CERT     ?= yabai-cert
OSAX_SRC       = ./src/osax/payload_bin.c ./src/osax/loader_bin.c
YABAI_SRC      = ./src/manifest.m $(OSAX_SRC)
OSAX_PATH      = ./src/osax
INFO_PLIST     = $(ASSET_PATH)/Info.plist
BAR_ASSETS     = $(ASSET_PATH)/indicator_bar
BAR_FONT       = $(BAR_ASSETS)/sketchybar-app-font.ttf
BAR_ALIASES    = $(BAR_ASSETS)/aliases.json
BAR_LICENSE    = $(BAR_ASSETS)/LICENSE
BAR_LINK_FLAGS = -sectcreate __TEXT __ind_bar_font $(BAR_FONT) \
	-sectcreate __TEXT __ind_bar_alias $(BAR_ALIASES) \
	-sectcreate __TEXT __ind_bar_lic $(BAR_LICENSE)
BINS           = $(BUILD_PATH)/yabai

.PHONY: all asan tsan install dev-setup man icon archive publish sign clean-build clean

all: clean-build $(BINS)

asan: BUILD_FLAGS=-std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -fsanitize=address,undefined -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
asan: clean-build $(BINS)

tsan: BUILD_FLAGS=-std=c11 -Wall -Wextra -g -O0 -fvisibility=hidden -fsanitize=thread,undefined -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
tsan: clean-build $(BINS)

install: BUILD_FLAGS=-std=c11 -Wall -Wextra -DNDEBUG -O3 -fvisibility=hidden -mmacosx-version-min=11.0 -fno-objc-arc -arch x86_64 -arch arm64 -sectcreate __TEXT __info_plist $(INFO_PLIST)
install: clean-build $(BINS)

dev-setup: install
	$(MAKE) sign
	test -d "$(DEV_BIN_DIR)"
	rm -f "$(DEV_BIN)"
	ln -s "$(DEV_BUILD)" "$(DEV_BIN)"
	test "$$(readlink "$(DEV_BIN)")" = "$(DEV_BUILD)"

$(OSAX_SRC): $(OSAX_PATH)/loader.m $(OSAX_PATH)/payload.m $(OSAX_PATH)/common.h $(OSAX_PATH)/arm64_payload.m $(OSAX_PATH)/x64_payload.m
	xcrun clang $(OSAX_PATH)/payload.m -shared -fPIC -O3 -mmacosx-version-min=11.0 -arch x86_64 -arch arm64e -o $(OSAX_PATH)/payload $(FRAMEWORK_PATH) -framework SkyLight -framework Foundation -framework Carbon
	xcrun clang $(OSAX_PATH)/loader.m -O3 -mmacosx-version-min=11.0 -arch x86_64 -arch arm64e -o $(OSAX_PATH)/loader -framework Cocoa
	xxd -i -a $(OSAX_PATH)/payload $(OSAX_PATH)/payload_bin.c
	xxd -i -a $(OSAX_PATH)/loader $(OSAX_PATH)/loader_bin.c
	rm -f $(OSAX_PATH)/payload
	rm -f $(OSAX_PATH)/loader

man:
	asciidoctor -b manpage $(DOC_PATH)/yabai.asciidoc -o $(DOC_PATH)/yabai.1

icon:
	python3 $(SCRIPT_PATH)/seticon.py $(ASSET_PATH)/icon/2x/icon-512px@2x.png $(BUILD_PATH)/yabai

publish:
	sed -i '' "s/^VERSION=.*/VERSION=\"$(VERSION)\"/" $(SCRIPT_PATH)/install.sh
	sed -i '' "s/^EXPECTED_HASH=.*/EXPECTED_HASH=\"$(shell shasum -a 256 $(BUILD_PATH)/$(RELEASE_NAME)-v$(VERSION).tar.gz | cut -d " " -f 1)\"/" $(SCRIPT_PATH)/install.sh

archive: man install sign
	rm -rf $(ARCH_PATH)
	mkdir -p $(ARCH_PATH)
	cp -r $(BUILD_PATH) $(ARCH_PATH)/
	cp -r $(DOC_PATH) $(ARCH_PATH)/
	cp -r $(SMP_PATH) $(ARCH_PATH)/
	cp $(BAR_LICENSE) $(ARCH_PATH)/doc/sketchybar-app-font.LICENSE
	test "$$($(BUILD_PATH)/yabai --version)" = "yabai-v$(VERSION)"
	tar -cvzf $(BUILD_PATH)/$(RELEASE_NAME)-v$(VERSION).tar.gz $(ARCH_PATH)
	rm -rf $(ARCH_PATH)

sign:
	codesign -fs "$(YABAI_CERT)" $(BUILD_PATH)/yabai

clean-build:
	rm -rf $(BUILD_PATH)

clean: clean-build
	rm -f $(OSAX_SRC)

$(BUILD_PATH)/yabai: $(YABAI_SRC) $(BAR_FONT) $(BAR_ALIASES) $(BAR_LICENSE)
	mkdir -p $(BUILD_PATH)
	xcrun clang $(YABAI_SRC) $(BUILD_FLAGS) $(VERSION_FLAGS) $(CLI_FLAGS) $(FRAMEWORK_PATH) $(FRAMEWORK) $(BAR_LINK_FLAGS) -o $@
