#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
APP_NAME="MacLimpar"
BUNDLE_ID="org.maclimpar.app"
VERSION="1.4.0"
APP_DIR="dist/${APP_NAME}.app"
INSTALL_DIR="/Applications/${APP_NAME}.app"

echo "==> [1/5] Building ${APP_NAME} v${VERSION} (Release, Native Apple Silicon arm64)..."
swift build -c release --arch arm64

BIN_PATH="$(swift build -c release --arch arm64 --show-bin-path)/${APP_NAME}"
if [ ! -f "${BIN_PATH}" ]; then
  echo "ERROR: Compiled binary not found at ${BIN_PATH}"
  exit 1
fi

echo "==> [2/5] Assembling ${APP_DIR} bundle hierarchy..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS"
mkdir -p "${APP_DIR}/Contents/Resources/MoleSeed"

cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"
chmod +x "${APP_DIR}/Contents/MacOS/${APP_NAME}"

if [ -d "Resources/MoleSeed" ]; then
  cp -R Resources/MoleSeed/* "${APP_DIR}/Contents/Resources/MoleSeed/" 2>/dev/null || true
fi

echo "==> [3/5] Compiling Retina AppIcon.icns from Resources/AppIcon.png..."
if [ -f "Resources/AppIcon.png" ]; then
  cp "Resources/AppIcon.png" "${APP_DIR}/Contents/Resources/AppIcon.png"
  ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "${ICONSET_DIR}"
  sips -z 16 16     "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_16x16.png"      >/dev/null 2>&1
  sips -z 32 32     "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_16x16@2x.png"   >/dev/null 2>&1
  sips -z 32 32     "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_32x32.png"      >/dev/null 2>&1
  sips -z 64 64     "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_32x32@2x.png"   >/dev/null 2>&1
  sips -z 128 128   "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_128x128.png"    >/dev/null 2>&1
  sips -z 256 256   "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_128x128@2x.png" >/dev/null 2>&1
  sips -z 256 256   "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_256x256.png"    >/dev/null 2>&1
  sips -z 512 512   "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_256x256@2x.png" >/dev/null 2>&1
  sips -z 512 512   "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_512x512.png"    >/dev/null 2>&1
  sips -z 1024 1024 "Resources/AppIcon.png" --out "${ICONSET_DIR}/icon_512x512@2x.png" >/dev/null 2>&1
  iconutil -c icns "${ICONSET_DIR}" -o "${APP_DIR}/Contents/Resources/AppIcon.icns" || true
  rm -rf "$(dirname "${ICONSET_DIR}")"
fi

echo "==> [4/5] Writing Info.plist..."
cat > "${APP_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>11</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSArchitecturePriority</key>
    <array>
        <string>arm64</string>
    </array>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>MacLimpar 仅在您手动确认清理或冻结系统级启动项时，使用单次管理员授权移入废纸篓。</string>
</dict>
</plist>
EOF

echo "==> [5/5] Code signing & installing canonical bundle to /Applications/${APP_NAME}.app..."
DEV_CERT="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application|Mac Developer/ {print $2; exit}' || true)"
if [ -n "${DEV_CERT}" ]; then
  echo "    Using stable Keychain certificate: ${DEV_CERT}"
  codesign --force --deep --sign "${DEV_CERT}" "${APP_DIR}"
else
  codesign --force --deep --identifier "${BUNDLE_ID}" --sign - "${APP_DIR}"
fi
touch "${APP_DIR}"

if [ -w "/Applications" ]; then
  rm -rf "${INSTALL_DIR}"
  cp -R "${APP_DIR}" "${INSTALL_DIR}"
  xattr -cr "${INSTALL_DIR}" 2>/dev/null || true
  touch "${INSTALL_DIR}"
  echo "✅ Installed canonical bundle: ${INSTALL_DIR} (v${VERSION})"
else
  echo "✅ Built native arm64 bundle: ${APP_DIR} (v${VERSION})"
fi
