APP     = build/QuikTerm.app
BINARY  = .build/release/QuikTermMain
GHOSTTY = vendor/ghostty

.PHONY: ghostty build app run test clean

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
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp -R $(GHOSTTY)/zig-out/share/terminfo $(APP)/Contents/Resources/terminfo
	cp -R $(GHOSTTY)/zig-out/share/ghostty  $(APP)/Contents/Resources/ghostty
	codesign --force --sign - $(APP)

run: app
	$(APP)/Contents/MacOS/QuikTerm

clean:
	rm -rf .build build
