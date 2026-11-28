#!/bin/sh
# Builds Sweep in release mode and wraps it in build/Sweep.app, ad-hoc signed.
set -eu

cd "$(dirname "$0")/.."
CONFIG="${CONFIG:-release}"
swift build -c "$CONFIG" --product Sweep

APP=build/Sweep.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build -c "$CONFIG" --show-bin-path)/Sweep" "$APP/Contents/MacOS/Sweep"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Sweep</string>
  <key>CFBundleIdentifier</key><string>local.sweep.app</string>
  <key>CFBundleName</key><string>Sweep</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key><string>Sweep looks for large and duplicate files on your Desktop.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>Sweep looks for large and duplicate files in Documents.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Sweep looks for duplicate files in Downloads.</string>
  <key>NSAppleEventsUsageDescription</key><string>Sweep asks for your administrator password to run maintenance tasks.</string>
  <key>NSAppDataUsageDescription</key><string>Sweep measures other apps' caches and downloads (such as Mail Downloads) to find junk and app leftovers. Nothing is removed without your review.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
