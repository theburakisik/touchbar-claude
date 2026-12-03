# Command Line Tools only (no Xcode): Swift Testing needs these framework paths. With Xcode selected
# (`xcode-select -p` inside Xcode.app) they are not needed and not added.
F := /Library/Developer/CommandLineTools/Library/Developer/Frameworks
L := /Library/Developer/CommandLineTools/Library/Developer/usr/lib
ifneq ($(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)),)
TEST_FLAGS := -Xswiftc -F -Xswiftc $(F) -Xlinker -F -Xlinker $(F) -Xlinker -rpath -Xlinker $(F) -Xlinker -rpath -Xlinker $(L)
endif

BIN := .build/release

.PHONY: build test run app open-app stop hooks-snippet install-hooks-dry-run install-statusline-dry-run uninstall-dry-run clean

build:
	swift build -c release

test:
	swift test $(TEST_FLAGS)

# Shows Claude state on the Touch Bar until Ctrl-C.
run: build
	$(BIN)/touchbar-claude

# A small .app so macOS permissions (Accessibility, Automation) have something stable to attach to.
# Ad-hoc signed: macOS ties the grant to this exact build's code hash, so after a rebuild the old
# Accessibility entry no longer applies (it may still look switched on). Remove it with "-" in
# System Settings > Privacy & Security > Accessibility and allow the new build again.
# With a real signing identity the grant survives rebuilds (requirement = identifier + certificate):
# `make open-app SIGN="<identity>"`, where <identity> is a name or SHA-1 hash from
# `security find-identity -v -p codesigning` (for example your Apple Development certificate, or a
# self-signed code signing certificate made in Keychain Access). Valid until that certificate is renewed.
SIGN ?= -
APP := build/TouchBarClaude.app
app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp $(BIN)/touchbar-claude $(APP)/Contents/MacOS/touchbar-claude
	codesign --force --sign "$(SIGN)" --identifier dev.touchbar-claude $(APP)
	codesign --verify --strict $(APP) && echo "built $(APP)"

open-app: app
	open $(APP)

# Hands the Touch Bar back and quits the app (SIGTERM is handled).
stop:
	-pkill -TERM -x touchbar-claude

# A settings file with only our hooks, for `claude --settings <file>`.
hooks-snippet: build
	@$(BIN)/touchbar-claude-hook print-settings

# Shows only the hook entries install would add to ~/.claude/settings.json. Writes nothing.
install-hooks-dry-run: build
	$(BIN)/touchbar-claude-hook install

# Shows statusLine.command in ~/.claude/settings.json before and after putting the status line capture
# in front of it. Writes nothing.
install-statusline-dry-run: build
	$(BIN)/touchbar-claude-hook install-statusline

# Shows only the hook entries and statusLine.command uninstall would change in ~/.claude/settings.json.
# Writes nothing.
uninstall-dry-run: build
	$(BIN)/touchbar-claude-hook uninstall

clean:
	swift package clean
