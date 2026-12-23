#!/usr/bin/env bash
set -euo pipefail

# Ensures a permanent Code Signing identity exists in the user's Login Keychain so macOS TCC
# binds Full Disk Access / App Management to `identifier "org.maclimpar.app" and certificate leaf = H"..."`
# instead of an ephemeral ad-hoc binary `cdhash` that breaks permissions on every rebuild!
# Outputs ONLY the unambiguous 40-char SHA-1 certificate fingerprint (or official Apple cert name) on stdout.

CERT_CN="MacLimpar Local Signer"
VAULT_DIR="${HOME}/.config/maclimpar-signing"
P12_BACKUP="${VAULT_DIR}/maclimpar_local_signer.p12"
PASS_BACKUP="${VAULT_DIR}/maclimpar_local_signer.pass"

LOGIN_KC="$(security default-keychain -d user 2>/dev/null | tr -d ' "\n' || true)"
if [ -z "${LOGIN_KC}" ] || [ ! -f "${LOGIN_KC}" ]; then
  LOGIN_KC="${HOME}/Library/Keychains/login.keychain-db"
fi

# 1. Prefer official Apple Developer certificate if present & valid
APPLE_SHA1="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development|Developer ID Application|Mac Developer/ { for (i=1; i<=NF; i++) if ($i ~ /^[0-9A-Fa-f]{40}$/) { print $i; exit } }' || true)"
if [ -n "${APPLE_SHA1}" ]; then
  echo "${APPLE_SHA1}"
  exit 0
fi

find_local_signer_sha1() {
  # Note: omit `-v` because self-signed certificates carry CSSMERR_TP_NOT_TRUSTED, which `codesign` & `tccd` accept cleanly as a stable certificate leaf anchor!
  security find-identity -p codesigning "${LOGIN_KC}" 2>/dev/null | awk -v cn="\"${CERT_CN}\"" '$0 ~ cn { for (i=1; i<=NF; i++) if ($i ~ /^[0-9A-Fa-f]{40}$/) { print $i; exit } }' || true
}

EXISTING_SHA1="$(find_local_signer_sha1)"
if [ -n "${EXISTING_SHA1}" ]; then
  echo "${EXISTING_SHA1}"
  exit 0
fi

mkdir -p "${VAULT_DIR}"
chmod 700 "${VAULT_DIR}"

# 2. Restore from private local backup (~/.config/maclimpar-signing, outside Git) if previously created
if [ -f "${P12_BACKUP}" ] && [ -f "${PASS_BACKUP}" ]; then
  SAVED_PASS="$(cat "${PASS_BACKUP}")"
  security import "${P12_BACKUP}" -k "${LOGIN_KC}" -P "${SAVED_PASS}" -T /usr/bin/codesign >/dev/null 2>&1 || true
  RESTORED_SHA1="$(find_local_signer_sha1)"
  if [ -n "${RESTORED_SHA1}" ]; then
    echo "${RESTORED_SHA1}"
    exit 0
  fi
fi

# 3. Generate a fresh 10-year RSA-2048 Code Signing certificate using Apple's built-in /usr/bin/openssl (LibreSSL)
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

GEN_PASS="ml_$(/usr/bin/openssl rand -hex 12)"

cat > "${WORK_DIR}/codesign.cnf" <<EOF
[req]
default_bits = 2048
default_md = sha256
distinguished_name = req_dn
x509_extensions = v3_codesign
prompt = no

[req_dn]
CN = ${CERT_CN}
O = MacLimpar Open Source

[v3_codesign]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "${WORK_DIR}/codesign.cnf" \
  -keyout "${WORK_DIR}/signer.key" \
  -out "${WORK_DIR}/signer.crt" >/dev/null 2>&1

/usr/bin/openssl pkcs12 -export \
  -inkey "${WORK_DIR}/signer.key" \
  -in "${WORK_DIR}/signer.crt" \
  -name "${CERT_CN}" \
  -out "${P12_BACKUP}" \
  -passout "pass:${GEN_PASS}" >/dev/null 2>&1

printf '%s' "${GEN_PASS}" > "${PASS_BACKUP}"
chmod 600 "${P12_BACKUP}" "${PASS_BACKUP}"

security import "${P12_BACKUP}" -k "${LOGIN_KC}" -P "${GEN_PASS}" -T /usr/bin/codesign >/dev/null 2>&1 || true

NEW_SHA1="$(find_local_signer_sha1)"
if [ -n "${NEW_SHA1}" ]; then
  echo "${NEW_SHA1}"
  exit 0
fi

exit 1
