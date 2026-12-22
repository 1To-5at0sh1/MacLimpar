#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="MacLimpar"
VERSION="$(awk -F'"' '/^VERSION=/ {print $2; exit}' scripts/build_app.sh)"
SKIP_BUILD=0

for arg in "$@"; do
  if [ "${arg}" = "--skip-build" ]; then
    SKIP_BUILD=1
  elif [[ "${arg}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    VERSION="${arg}"
  fi
done

if [ "${SKIP_BUILD}" -eq 0 ] || [ ! -d "dist/${APP_NAME}.app" ]; then
  ./scripts/build_app.sh
fi

APP_BUNDLE="dist/${APP_NAME}.app"
ZIP_OUT="dist/${APP_NAME}-${VERSION}-arm64.zip"
DMG_OUT="dist/${APP_NAME}-${VERSION}-arm64.dmg"
SUMS_OUT="dist/SHA256SUMS.txt"

echo "==> [1/3] Creating notarization/OTA-safe ZIP archive (${ZIP_OUT})..."
rm -f "${ZIP_OUT}"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "${APP_BUNDLE}" "${ZIP_OUT}"

echo "==> [2/3] Creating drag-to-Applications DMG image (${DMG_OUT})..."
rm -f "${DMG_OUT}"
STAGE_DIR="$(mktemp -d)/dmg_stage"
mkdir -p "${STAGE_DIR}"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"

/usr/bin/hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "${STAGE_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_OUT}" >/dev/null

rm -rf "$(dirname "${STAGE_DIR}")"

echo "==> [3/3] Computing SHA-256 checksums (${SUMS_OUT})..."
(
  cd dist
  /usr/bin/shasum -a 256 "$(basename "${DMG_OUT}")" "$(basename "${ZIP_OUT}")" > "$(basename "${SUMS_OUT}")"
)

cat "${SUMS_OUT}"
echo "✅ Release artifacts ready in dist/:"
ls -lh "${DMG_OUT}" "${ZIP_OUT}" "${SUMS_OUT}"
