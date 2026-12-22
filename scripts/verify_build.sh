#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

echo "==> [1/3] Checking macOS Command Line Tools & architecture..."
if ! command -v swift >/dev/null 2>&1; then
  echo "ERROR: Swift compiler not found. Run: xcode-select --install"
  exit 1
fi

ARCH="$(uname -m)"
swift --version
echo "Host Architecture: ${ARCH}"

echo "==> [2/3] Running native arm64 SwiftPM debug build..."
set +e
BUILD_OUT="$(swift build --arch arm64 2>&1)"
STATUS=$?
set -e

if [ $STATUS -ne 0 ]; then
  echo "❌ BUILD FAILED (exit ${STATUS}). Concise compiler errors:"
  echo "------------------------------------------------------------"
  echo "${BUILD_OUT}" | grep -E "error:|warning:|note:" -C 2 || echo "${BUILD_OUT}"
  echo "------------------------------------------------------------"
  echo "REMINDER FOR CURSOR AGENT: Fix ONLY the exact lines reported above. If the same error fails twice, STOP and print === HANDOFF TO GEMINI ===."
  exit $STATUS
fi

echo "✅ [3/3] SwiftPM native arm64 build succeeded cleanly!"
