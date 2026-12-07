#!/bin/bash
#
# 重新构建「Safari 数据导出器.app」
# 用法：./build.sh
#

set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="Safari数据导出器"
APP="${APP_NAME}.app"
BIN="SafariDataExporter"

echo "→ 清理旧构建"
rm -rf "$APP" build
mkdir -p build "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "→ 编译 Swift 源码（Universal）"
# 优先使用 Command Line Tools（不依赖 Xcode 许可）
if [[ -d /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
export MACOSX_DEPLOYMENT_TARGET=13.0
swiftc \
  -O -target arm64-apple-macos13.0 \
  -framework SwiftUI \
  -framework AppKit \
  -lsqlite3 \
  -o "build/${BIN}-arm64" \
  src/main.swift src/Models.swift src/SafariData.swift src/Library.swift src/Exporters.swift src/UI.swift src/BookmarksView.swift

swiftc \
  -O -target x86_64-apple-macos13.0 \
  -framework SwiftUI \
  -framework AppKit \
  -lsqlite3 \
  -o "build/${BIN}-x86_64" \
  src/main.swift src/Models.swift src/SafariData.swift src/Library.swift src/Exporters.swift src/UI.swift src/BookmarksView.swift

lipo -create "build/${BIN}-arm64" "build/${BIN}-x86_64" -output "build/$BIN"

echo "→ 组装 App Bundle"
cp "build/$BIN" "$APP/Contents/MacOS/$BIN"

if [[ -f "resources/AppIcon.icns" ]]; then
  cp "resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleDisplayName</key>
	<string>Safari 数据导出器</string>
	<key>CFBundleName</key>
	<string>Safari 数据导出器</string>
	<key>CFBundleExecutable</key>
	<string>SafariDataExporter</string>
	<key>CFBundleIdentifier</key>
	<string>com.leo.safaridataexporter</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>LSMinimumSystemVersion</key>
	<string>13.0</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSHumanReadableCopyright</key>
	<string>本地工具 · 数据不上传</string>
	<key>NSSupportsAutomaticTermination</key>
	<false/>
	<key>NSSupportsSuddenTermination</key>
	<false/>
</dict>
</plist>
PLIST

echo "→ 代码签名（ad-hoc）"
codesign --force --sign - --deep "$APP"

echo "→ 校验"
codesign --verify --verbose=2 "$APP" 2>&1 | head -3
plutil -lint "$APP/Contents/Info.plist"
lipo -archs "$APP/Contents/MacOS/$BIN"

echo "✅ 构建完成：$(pwd)/$APP"
