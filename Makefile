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

.PHONY: build test bench embed app icon install uninstall clean

# Compile every target (CONFIG=release for an optimized build).
build: embed
	$(SWIFT) build --configuration $(CONFIG)

# Unit tests (Swift Testing), including the corpus in Tests/corpus (one "expected_level" per case).
test: embed
	$(SWIFT) test $(TEST_FLAGS)
	@printf 'Corpus: %s cases in %s files\n' \
		"$$(cat Tests/corpus/*.json | grep -o '"expected_level"' | wc -l | tr -d ' ')" \
		"$$(ls Tests/corpus/*.json | wc -l | tr -d ' ')"

# Release timings: script inspection on typical scripts (SPEC 5.11: under 10 ms each), then the hook
# on non-red events, one process per event as Claude Code runs it (SPEC 13: p95 under 30 ms).
bench: embed
	$(SWIFT) build --configuration release --product tocsin-bench
	$(SWIFT) build --configuration release --product tocsin-hook
	python3 scripts/bench_inspect.py .build/release/tocsin-bench
	python3 scripts/bench_hook.py .build/release/tocsin-hook

# Assemble build/Tocsin.app from the release build, with the hook inside, and sign it ad hoc.
app: embed
	$(SWIFT) build --configuration release --product Tocsin
	$(SWIFT) build --configuration release --product tocsin-hook
	sh scripts/make_app.sh .build/release/Tocsin .build/release/tocsin-hook

# Draw the app icon again (Resources/AppIcon.icns is committed, so this is only needed after changing it).
icon:
	python3 scripts/make_icon.py

# Copy the release hook into Application Support, self-test it, add its entries to ~/.claude/settings.json (with a
# backup and a printed diff), then copy Tocsin.app to ~/Applications. Read the README's emergency exit section first.
install: app
	sh scripts/install.sh .build/release/tocsin-hook build/Tocsin.app

# Remove the hook entries first, then the login item, the app, its preferences and Application Support/Tocsin
# (KEEP_LOGS=1 keeps the journals).
KEEP_LOGS ?= 0
uninstall:
	KEEP_LOGS=$(KEEP_LOGS) sh scripts/uninstall.sh

# Regenerate the Swift copy of Data/*.json compiled into TocsinCore.
embed:
	@scripts/embed-data.sh

# Remove build products.
clean:
	$(SWIFT) package clean
	rm -rf .build build dist
