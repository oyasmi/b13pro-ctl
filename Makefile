PREFIX ?= $(HOME)/.local
BINDIR := $(PREFIX)/bin
VERSION ?= 1.1.0

BUILD_DIR := build
TARGET := $(BUILD_DIR)/b13pro-ctl
EMBEDDED_EDID_H := $(BUILD_DIR)/embedded_edid.h
SRC := src/main.m
EDID_SCRIPT := edid/generate_edid.py
EDID_FACTORY := edid/ICND_8001D0_factory.edid.bin
EDID_OPTIMIZED := edid/ICND_8001D0_b13pro_optimized.edid.bin

CC := clang
CFLAGS := -O2 -Wall -Wextra -fobjc-arc
FRAMEWORKS := -framework Foundation -framework CoreGraphics -framework IOKit

.PHONY: all build edid install uninstall clean help

all: build

build: $(TARGET)

$(EMBEDDED_EDID_H): $(EDID_OPTIMIZED)
	@mkdir -p "$(BUILD_DIR)"
	@{ \
		echo "/* Auto-generated from $(EDID_OPTIMIZED) — do not edit manually */"; \
		echo "#ifndef B13PRO_EMBEDDED_EDID_H"; \
		echo "#define B13PRO_EMBEDDED_EDID_H"; \
		echo "#include <stddef.h>"; \
		echo "#include <stdint.h>"; \
		echo "static const uint8_t kEmbeddedOptimizedEDID[] = {"; \
		xxd -i < "$(EDID_OPTIMIZED)"; \
		echo "};"; \
		echo "static const size_t kEmbeddedOptimizedEDIDLen = sizeof(kEmbeddedOptimizedEDID);"; \
		echo "#endif"; \
	} > "$@"

$(TARGET): $(SRC) $(EMBEDDED_EDID_H)
	@mkdir -p "$(BUILD_DIR)"
	$(CC) $(CFLAGS) -I"$(BUILD_DIR)" -DB13PRO_VERSION=\"$(VERSION)\" $(FRAMEWORKS) "$(SRC)" -o "$(TARGET)"
	@echo "Built: $(TARGET)"

edid: $(EDID_FACTORY) $(EDID_SCRIPT)
	python3 "$(EDID_SCRIPT)"

install: build
	install -d "$(DESTDIR)$(BINDIR)"
	install -m 755 "$(TARGET)" "$(DESTDIR)$(BINDIR)/b13pro-ctl"
	@echo "Installed: $(DESTDIR)$(BINDIR)/b13pro-ctl"

uninstall:
	rm -f "$(DESTDIR)$(BINDIR)/b13pro-ctl"
	@echo "Uninstalled: $(DESTDIR)$(BINDIR)/b13pro-ctl"

clean:
	rm -rf "$(BUILD_DIR)"

help:
	@echo "Targets:"
	@echo "  make [build]                   Compile standalone arm64 binary ($(TARGET))"
	@echo "  make edid                      Regenerate optimized EDID from factory dump"
	@echo "  make install [PREFIX=~/.local] Install b13pro-ctl into PREFIX/bin"
	@echo "  make uninstall [PREFIX=...]    Remove b13pro-ctl from PREFIX/bin"
	@echo "  make clean                     Remove build artifacts"
