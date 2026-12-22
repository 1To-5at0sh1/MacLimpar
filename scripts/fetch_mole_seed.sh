#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
SEED_DIR="Resources/MoleSeed"
mkdir -p "${SEED_DIR}"

echo "==> Fetching latest official tw93/Mole CLI seed into ${SEED_DIR}..."
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

curl -fsSL "https://api.github.com/repos/tw93/Mole/releases/latest" -o "${TMP_DIR}/release.json"
TAG="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["tag_name"])' "${TMP_DIR}/release.json")"
TARBALL_URL="https://github.com/tw93/Mole/archive/refs/tags/${TAG}.tar.gz"

echo "==> Downloading tw93/Mole ${TAG}..."
curl -fsSL "${TARBALL_URL}" -o "${TMP_DIR}/mole.tar.gz"
tar -xzf "${TMP_DIR}/mole.tar.gz" -C "${TMP_DIR}"

EXTRACTED="$(find "${TMP_DIR}" -maxdepth 1 -type d -name "Mole-*" | head -n 1)"
cp -R "${EXTRACTED}/"* "${SEED_DIR}/"

# Download prebuilt arm64 Go binaries (analyze & status) if published in release assets
ANALYZE_URL="https://github.com/tw93/Mole/releases/download/${TAG}/analyze-darwin-arm64"
STATUS_URL="https://github.com/tw93/Mole/releases/download/${TAG}/status-darwin-arm64"
mkdir -p "${SEED_DIR}/bin"
curl -fsSL "${ANALYZE_URL}" -o "${SEED_DIR}/bin/analyze-go" && chmod +x "${SEED_DIR}/bin/analyze-go" || true
curl -fsSL "${STATUS_URL}" -o "${SEED_DIR}/bin/status-go" && chmod +x "${SEED_DIR}/bin/status-go" || true
chmod +x "${SEED_DIR}/mole" || true
echo "${TAG}" > "${SEED_DIR}/SEED_VERSION"

echo "✅ Mole Seed ${TAG} staged in ${SEED_DIR}"
