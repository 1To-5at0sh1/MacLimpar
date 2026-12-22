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
- **Zero \`rm -rf\` Trash-Only Safety**: Every removal enters the unified Preview Pool first and moves strictly to macOS Trash (with automatic root \`uid:gid\` return, rogue \`chflags uchg/schg\` self-lock clearing, and 1-click Undo Ledger).
- **SQLite Scan Persistence & $\Delta$ Diff Tracking**: Instant hydration of previous scan results on launch, Checkup History timeline, and \`🆕 New\` / \`📈 +Size\` re-scan delta badges.
- **macOS 27.3 \`System & App Protection Override\` & TCC Ghost Auditor**: Read-only \`TCC.db\` + \`systemextensionsctl\` + \`Launchd\` audit with 1-click Freeze (\`launchctl bootout + disable\`), \`tccutil reset\`, and a 3-step live Full Disk Access verifier.
- **Dual-Layer XNU Memory Pressure HUD & 2-Slot Background Task Queue**: Live Mach telemetry (outer RAM capacity ring + inner rising liquid-wave XNU memory pressure sphere) and tab-independent background scanning.
- **Zero-Xcode Local Build**: Compiled natively on Apple Silicon using only macOS Command Line Tools (1.5 GB).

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
