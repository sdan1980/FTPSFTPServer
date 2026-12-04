#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="FTPSFTPServer"
DISPLAY_NAME="FTP & SFTP Server"
VERSION="1.4.0"
ARCH="$(uname -m)"

cd "$ROOT_DIR"

# 先构建最新 .app
"$ROOT_DIR/scripts/build-app.sh"

APP_BUNDLE="$ROOT_DIR/dist/${APP_NAME}.app"
DMG_STAGING="$ROOT_DIR/.build/dmg-staging"
DMG_OUT="$ROOT_DIR/dist/${APP_NAME}-${VERSION}-${ARCH}.dmg"

cleanup() {
    rm -rf "$DMG_STAGING"
}
trap cleanup EXIT

rm -rf "$DMG_STAGING" "$DMG_OUT"
mkdir -p "$DMG_STAGING"

cp -R "$APP_BUNDLE" "$DMG_STAGING/${APP_NAME}.app"
ln -s /Applications "$DMG_STAGING/Applications"

echo "==> 正在创建压缩 DMG 安装镜像..."
hdiutil create \
    -volname "$DISPLAY_NAME" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DMG_OUT"

echo "==> DMG 构建完成：$DMG_OUT"
ls -lh "$DMG_OUT"
