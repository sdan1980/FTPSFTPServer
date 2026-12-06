#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="FTPSFTPServer"
DISPLAY_NAME_XML="FTP &amp; SFTP Server"
BUNDLE_ID="com.github.ftpsftpserver"
VERSION="1.4.1"

cd "$ROOT_DIR"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# 1. 生成原生 macOS 应用图标 AppIcon.icns（如尚不存在）
ICON_ICNS="$ROOT_DIR/Resources/AppIcon.icns"
if [ ! -f "$ICON_ICNS" ]; then
    echo "==> 正在生成原生应用图标 AppIcon.icns..."
    mkdir -p "$ROOT_DIR/Resources" "$ROOT_DIR/.build"
    swiftc "$ROOT_DIR/scripts/generate-icon.swift" -o "$ROOT_DIR/.build/generate-icon" -framework AppKit -framework ImageIO
    "$ROOT_DIR/.build/generate-icon" "$ICON_ICNS"
    rm -f "$ROOT_DIR/.build/generate-icon"
fi
cp "$ICON_ICNS" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

# 复制多语言本地化资源（*.lproj/InfoPlist.strings）
for lproj in "$ROOT_DIR"/Resources/*.lproj; do
    if [ -d "$lproj" ]; then
        cp -R "$lproj" "$APP_BUNDLE/Contents/Resources/"
    fi
done

ARCH="$(uname -m)"
TARGET="${ARCH}-apple-macosx11.0"

# 2. 编译 Release 可执行文件
if xcrun --sdk macosx --find xctest >/dev/null 2>&1; then
    echo "==> 检测到完整 Xcode 工具链，使用 swift build (Release) 编译..."
    swift build -c release --product FTPSFTPServer
    swift build -c release --product PortBinder
    BIN_DIR="$(swift build -c release --show-bin-path)"
    cp "$BIN_DIR/FTPSFTPServer" "$APP_BUNDLE/Contents/MacOS/FTPSFTPServer"
    cp "$BIN_DIR/PortBinder" "$APP_BUNDLE/Contents/MacOS/PortBinder"
else
    echo "==> 检测到纯 Command Line Tools 环境，使用 swiftc (-O, ${TARGET}) 原生编译..."
    BUILD_DIR="$ROOT_DIR/.build/release-direct"
    rm -rf "$BUILD_DIR"
    mkdir -p "$BUILD_DIR"

    swiftc -O -target "$TARGET" \
        -emit-library -emit-module -module-name ServerCore \
        -emit-module-path "$BUILD_DIR/ServerCore.swiftmodule" \
        -o "$BUILD_DIR/libServerCore.dylib" \
        -Xlinker -install_name -Xlinker @rpath/libServerCore.dylib \
        Sources/ServerCore/*.swift \
        -framework IOKit -framework SystemConfiguration -framework Network -framework CryptoKit

    swiftc -O -target "$TARGET" \
        Sources/PortBinder/main.swift \
        -o "$BUILD_DIR/PortBinder"

    swiftc -O -target "$TARGET" \
        -I "$BUILD_DIR" -L "$BUILD_DIR" -lServerCore \
        -Xlinker -rpath -Xlinker @executable_path \
        Sources/FTPSFTPServerApp/*.swift \
        -o "$BUILD_DIR/FTPSFTPServer" \
        -framework AppKit -framework SwiftUI -framework CoreImage

    cp "$BUILD_DIR/FTPSFTPServer" "$APP_BUNDLE/Contents/MacOS/FTPSFTPServer"
    cp "$BUILD_DIR/PortBinder" "$APP_BUNDLE/Contents/MacOS/PortBinder"
    cp "$BUILD_DIR/libServerCore.dylib" "$APP_BUNDLE/Contents/MacOS/libServerCore.dylib"
fi

chmod +x "$APP_BUNDLE/Contents/MacOS/FTPSFTPServer" "$APP_BUNDLE/Contents/MacOS/PortBinder"

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>zh-Hans</string>
        <string>en</string>
    </array>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${DISPLAY_NAME_XML}</string>
    <key>CFBundleDisplayName</key>
    <string>${DISPLAY_NAME_XML}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>6</string>
    <key>LSMinimumSystemVersion</key>
    <string>11.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Used to provide FTP / SFTP file sharing and Bonjour service discovery on your local network.</string>
</dict>
</plist>
EOF

# Ad-hoc 签名（开源本地构建可用，无需付费开发者证书）
if command -v codesign >/dev/null 2>&1; then
    codesign --force --deep --sign - "$APP_BUNDLE" 2>/dev/null || true
fi

echo "==> 打包完成：$APP_BUNDLE"
ls -lh "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
