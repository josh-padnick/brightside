APP := build/Brightside.app
INSTALL_DIR ?= /Applications

.PHONY: all app test lint format run install uninstall icon clean

SWIFT_SOURCES := Sources Tests scripts Package.swift

all: lint test app

app:
	./scripts/build-app.sh

test:
	swift test

lint:
	swift format lint --strict -r $(SWIFT_SOURCES)

format:
	swift format format -i -r $(SWIFT_SOURCES)

# Quit any running copy, then launch the freshly built app.
run: app
	-osascript -e 'quit app id "app.brightside.Brightside"' 2>/dev/null
	open "$(APP)"

install: test app
	-osascript -e 'quit app id "app.brightside.Brightside"' 2>/dev/null
	rm -rf "$(INSTALL_DIR)/Brightside.app"
	ditto "$(APP)" "$(INSTALL_DIR)/Brightside.app"
	open "$(INSTALL_DIR)/Brightside.app"

uninstall:
	-osascript -e 'quit app id "app.brightside.Brightside"' 2>/dev/null
	rm -rf "$(INSTALL_DIR)/Brightside.app"

# Regenerates the app icon, and the copy the README shows, from scripts/make-icon.swift.
icon:
	rm -rf build/AppIcon.iconset
	swift scripts/make-icon.swift build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
	cp build/AppIcon.iconset/icon_256x256@2x.png Resources/AppIcon.png

clean:
	rm -rf .build build
