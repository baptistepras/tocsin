# Tocsin build entry points. Only the Xcode Command Line Tools are needed.

SWIFT  ?= swift
CONFIG ?= debug

# With the Command Line Tools alone, SwiftPM does not find Swift Testing on its
# own: point the compiler and the linker at the CLT copy. Xcode needs nothing.
DEVELOPER_DIR := $(shell xcode-select -p 2>/dev/null)
CLT_FRAMEWORKS := $(DEVELOPER_DIR)/Library/Developer/Frameworks
ifneq ($(wildcard $(CLT_FRAMEWORKS)/Testing.framework),)
TEST_FLAGS := -Xswiftc -F -Xswiftc "$(CLT_FRAMEWORKS)" \
              -Xlinker -rpath -Xlinker "$(CLT_FRAMEWORKS)"
endif

.PHONY: build test clean

# Compile every target (CONFIG=release for an optimized build).
build:
	$(SWIFT) build --configuration $(CONFIG)

# Unit tests (Swift Testing).
test:
	$(SWIFT) test $(TEST_FLAGS)

# Remove build products.
clean:
	$(SWIFT) package clean
	rm -rf .build build dist
