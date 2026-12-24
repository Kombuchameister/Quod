#!/bin/zsh
# Builds dist/Quod.app. Needs the Xcode command line tools.
set -euo pipefail
cd "${0:A:h}"
swift build -c release --product Quod
APP="dist/Quod.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Quod "$APP/Contents/MacOS/Quod"
cp Sources/QuodCore/Resources/* LICENSE THIRD-PARTY.md Assets/AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Quod</string>
<key>CFBundleExecutable</key><string>Quod</string>
<key>CFBundleIdentifier</key><string>io.github.kombuchameister.quod</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Philipp Frey</string>
</dict></plist>
PLIST
# With an Apple Development identity, macOS keeps Quod's permissions from build to build. Without one they must be given again.
ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development:[^"]*\)".*/\1/p' | head -1)}"
codesign --force --sign "${ID:--}" "$APP"
codesign --verify --strict "$APP"
echo "Built $PWD/$APP"
