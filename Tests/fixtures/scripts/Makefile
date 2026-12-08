# Build helpers

BUILD_DIR := build
VERSION := $(shell git describe --tags)
PYTHON ?= python3
REMOTE = origin

.PHONY: all build clean deploy test

all: build test

build: $(BUILD_DIR)/app
	@echo "built $(VERSION)"

$(BUILD_DIR)/%: src/%.c
	$(CC) -o $@ $<

test:
	$(PYTHON) -m pytest

clean:
	-$(RM) -r $(BUILD_DIR)

deploy: all
	git push $(REMOTE) main
	git tag v1 \
	  && git push --tags

ifeq ($(OS),Windows_NT)
wipe:
	rmdir /s build
else
wipe:
	rm -rf $(HOME)/cache
endif

prices: CURRENCY = EUR
cost: ; echo $$PATH $(CURRENCY)

include config.mk
-include missing.mk
