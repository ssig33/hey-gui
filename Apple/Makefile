.PHONY: generate build run install icon clean testflight testflight-iOS testflight-macOS

# Where `make install` copies the Release build.
APP_DIR ?= /Applications
APP := build/Build/Products/Release/HeyGUI.app

generate:
	xcodegen generate

build: generate
	xcodebuild -scheme HeyGUI -destination 'platform=macOS' -configuration Release -derivedDataPath build -allowProvisioningUpdates build

run: build
	open $(APP)

install: build
	rm -rf "$(APP_DIR)/HeyGUI.app"
	cp -R $(APP) "$(APP_DIR)/HeyGUI.app"

# The build number of a TestFlight upload. App Store Connect wants it to grow within a version.
BUILD_NUMBER := $(shell date +%Y%m%d.%H%M)

EXPORT_OPTIONS ?= ExportOptions.plist

# Archives the app for iOS and macOS and uploads both to TestFlight.
testflight: testflight-iOS testflight-macOS

# Archives for platform $(1) and exports it as ExportOptions.plist says. Export runs rsync,
# and fails with Homebrew's rsync on PATH, so /usr/bin goes first.
define archive_and_export
	rm -rf build/HeyGUI-$(1).xcarchive build/export/$(1)
	xcodebuild -scheme HeyGUI -destination 'generic/platform=$(1)' -archivePath build/HeyGUI-$(1).xcarchive -allowProvisioningUpdates CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) archive
	PATH=/usr/bin:$$PATH xcodebuild -exportArchive -archivePath build/HeyGUI-$(1).xcarchive -exportOptionsPlist $(EXPORT_OPTIONS) -exportPath build/export/$(1) -allowProvisioningUpdates
endef

testflight-iOS: generate
	$(call archive_and_export,iOS)

testflight-macOS: generate
	$(call archive_and_export,macOS)

# Regenerates the app icon PNGs.
icon:
	swift Scripts/make-icon.swift Resources/Assets.xcassets/AppIcon.appiconset

# Removes build and all of Xcode's DerivedData, including other projects'.
clean:
	rm -rf build
	rm -rf ~/Library/Developer/Xcode/DerivedData/*
