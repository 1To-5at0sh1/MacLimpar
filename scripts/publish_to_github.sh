#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

REPO_SLUG="1To-5at0sh1/MacLimpar"
REMOTE_HTTPS="https://github.com/${REPO_SLUG}.git"
VERSION="${1:-$(awk -F'"' '/^VERSION=/ {print $2; exit}' scripts/build_app.sh)}"
TAG="v${VERSION}"
REPO_DESC="Native Apple Silicon (arm64) macOS cleaner, deep uninstaller, stealth Launchd & Protection Override auditor, and SimHash deduplicator. Trash-only safety (zero rm -rf), builds with CLT (no Xcode)."

echo "==> [1/4] Verifying & compiling native arm64 Release artifacts locally..."
./scripts/verify_build.sh
./scripts/build_app.sh
./scripts/build_dmg.sh --skip-build "${VERSION}"

echo "==> [2/4] Initializing Git repository & preparing commit (${TAG})..."
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh auth setup-git >/dev/null 2>&1 || true
fi

if [ ! -d ".git" ]; then
  git init -b main
fi

git branch -M main

if git remote get-url origin >/dev/null 2>&1; then
  echo "    Using existing remote origin: $(git remote get-url origin)"
else
  git remote add origin "${REMOTE_HTTPS}"
fi

git add -A
if ! git diff --cached --quiet; then
  git commit -m "Release MacLimpar ${TAG} — Native Apple Silicon (arm64)"
else
  echo "    Working tree clean; reusing latest commit."
fi

git tag -fa "${TAG}" -m "MacLimpar ${TAG} (Native Apple Silicon arm64)"

echo "==> [3/4] Pushing main branch & tag ${TAG} to GitHub (${REPO_SLUG})..."
git push -u origin main
git push origin "refs/tags/${TAG}" --force

echo "==> [4/4] Configuring GitHub metadata & publishing local arm64 Release (${TAG})..."
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  gh repo edit "${REPO_SLUG}" \
    --description "${REPO_DESC}" \
    --add-topic "macos,apple-silicon,swift,swiftui,mac-cleaner,uninstaller,launchd,tcc,deduplication,arm64" >/dev/null 2>&1 || true

  NOTES_FILE="$(mktemp)"
  cat > "${NOTES_FILE}" <<EOF
## MacLimpar ${TAG} — Native Apple Silicon (\`arm64\`)

**MacLimpar** (*"Limpar"* — Portuguese for *"to clean"*) is a 100% native Apple Silicon (\`arm64\`, zero Rosetta) macOS 14.0+ cleaner, deep uninstaller, stealth \`Launchd\` & \`System & App Protection Override\` auditor, and \`SimHash\` / Apple Vision deduplicator.

### Highlights in ${TAG}
- **Unified Cleanup Shopping Cart & Post-Trash Summary Dialog**: Check items across Caches, Multi-App Uninstaller, Startup \`.plist\` configs, Dedup, and Disk Analyzer into the bottom expandable Cleanup Cart; after checkout to macOS Trash, a summary dialog confirms freed items/size with 1-click **Open Trash** & **Undo Ledger** shortcuts.
- **Stop & Freeze Live Background Processes + Protection Override Audit**: \`停止並休眠 (Stop & Freeze)\` immediately terminates active stealth background PIDs (\`SIGTERM\` + \`launchctl bootout + disable\`) without deleting software, while checking the left \`[☑]\` checkbox unloads and moves \`.plist\` startup configs to Trash.
- **Crash-Free Instant Multi-App Uninstaller & Single-Canonical App Bundle**: Zero-latency synchronous app checkbox toggling, crisp minimalist headers with context-aware bottom cart tips, and clean \`/tmp\` staging so macOS never indexes duplicate \`MacLimpar.app\` copies.
- **SQLite Scan Persistence, $\Delta$ History & Dual-Layer XNU Memory Pressure HUD**: Instant launch hydration, Checkup History with Last Checkup relative timestamp, and live Mach telemetry.

### First-Launch Gatekeeper Note (Local Unsigned / Ad-Hoc Build)
After dragging **MacLimpar.app** into \`/Applications\`, if macOS Gatekeeper warns about an unnotarized developer signature, run once in Terminal:
\`\`\`zsh
xattr -cr /Applications/MacLimpar.app && open /Applications/MacLimpar.app
\`\`\`

### SHA-256 Checksums
\`\`\`text
$(cat dist/SHA256SUMS.txt)
\`\`\`
EOF

  DMG_FILE="dist/MacLimpar-${VERSION}-arm64.dmg"
  ZIP_FILE="dist/MacLimpar-${VERSION}-arm64.zip"
  SUM_FILE="dist/SHA256SUMS.txt"

  if gh release view "${TAG}" --repo "${REPO_SLUG}" >/dev/null 2>&1; then
    gh release upload "${TAG}" "${DMG_FILE}" "${ZIP_FILE}" "${SUM_FILE}" --repo "${REPO_SLUG}" --clobber
    gh release edit "${TAG}" --repo "${REPO_SLUG}" --title "MacLimpar ${TAG} — Native Apple Silicon (arm64)" --notes-file "${NOTES_FILE}"
  else
    gh release create "${TAG}" "${DMG_FILE}" "${ZIP_FILE}" "${SUM_FILE}" \
      --repo "${REPO_SLUG}" \
      --title "MacLimpar ${TAG} — Native Apple Silicon (arm64)" \
      --notes-file "${NOTES_FILE}"
  fi

  rm -f "${NOTES_FILE}"
  echo "🎉 Published source + Release ${TAG} to https://github.com/${REPO_SLUG}/releases/tag/${TAG}"
else
  echo "⚠️ Git push succeeded! Note: GitHub CLI (gh) is not installed or logged in yet."
  echo "   To upload the Release via CLI, run: brew install gh && gh auth login && ./scripts/publish_to_github.sh ${VERSION}"
  open dist
fi
