#!/bin/zsh
cd "$(dirname "$0")"
swiftc -O main.swift -o canon-wifi-import || exit 1
A="카메라 뷰어.app"
mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
cp icon/AppIcon.icns "$A/Contents/Resources/AppIcon.icns"
swiftc -O viewer/main.swift -o "$A/Contents/MacOS/CanonViewer" || exit 1
cat > "$A/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>com.kyeokyeo.canon-viewer</string>
  <key>CFBundleName</key><string>카메라 뷰어</string>
  <key>CFBundleDisplayName</key><string>카메라 뷰어</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleExecutable</key><string>CanonViewer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSItemContentTypes</key><array><string>public.image</string></array>
  </dict></array>
</dict></plist>
PL
codesign --force -s - "$A" 2>/dev/null
echo "빌드 완료: canon-wifi-import, $A"
