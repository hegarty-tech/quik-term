APP     = build/QuikTerm.app
BINARY  = .build/release/QuikTermMain
GHOSTTY = vendor/ghostty

.PHONY: ghostty build app run test clean icon

# Regenerates Resources/AppIcon.icns from the drawing code (run after
# changing Sources/QuikTermCore/App/AppIcon.swift).
icon:
	mkdir -p build
	swiftc -O scripts/appicon/main.swift Sources/QuikTermCore/App/AppIcon.swift -o build/appicon-gen
	rm -rf build/AppIcon.iconset
	build/appicon-gen build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
	rm -rf build/AppIcon.iconset build/appicon-gen

ghostty:
	./scripts/build-ghosttykit.sh

build:
	swift build -c release

test:
	swift test

app: build
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp $(BINARY) $(APP)/Contents/MacOS/QuikTerm
	# Named QuikTermCLI (not lowercase "quikterm") inside the bundle: the
	# default case-insensitive/case-preserving APFS volume treats
	# "QuikTerm" and "quikterm" as the SAME directory entry, so a
	# lowercase copy here would silently clobber the GUI binary above.
	# installCLI() in AppDelegate symlinks this to the externally-visible
	# lowercase `quikterm` name in /usr/local/bin, which is unaffected.
	cp .build/release/QuikTermCLI $(APP)/Contents/MacOS/QuikTermCLI
	cp .build/release/QuikTermRelay $(APP)/Contents/MacOS/QuikTermRelay
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp -R $(GHOSTTY)/zig-out/share/terminfo $(APP)/Contents/Resources/terminfo
	cp -R $(GHOSTTY)/zig-out/share/ghostty  $(APP)/Contents/Resources/ghostty
	cp -R Resources/remote $(APP)/Contents/Resources/remote
	codesign --force --sign - $(APP)/Contents/MacOS/QuikTermCLI
	codesign --force --sign - $(APP)/Contents/MacOS/QuikTermRelay
	codesign --force --sign - $(APP)

run: app
	$(APP)/Contents/MacOS/QuikTerm

clean:
	rm -rf .build build
