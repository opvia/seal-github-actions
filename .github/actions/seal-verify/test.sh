#!/usr/bin/env bash
set -euo pipefail

# Self-contained end-to-end tests for `.github/actions/seal-verify/run.sh`.
# Exercises real `seal-verify` Rust binary (passed via SEAL_VERIFY_BIN env var):
#   1. emit-ci failed attempt -> writes signed verdict=fail receipt bound to pr.head.sha & exits non-zero
#   2. emit-ci retry attempt -> causally supersedes failed receipt -> verdict=pass, outputs populated
#   3. verify-chain -> passes with pinned public key, fails without pinned key, fails on tampered receipt
#   4. verify-zip -> verifies Decision ZIP with MANIFEST.sha256 + embedded receipt, rejects tampered ZIP
#   5. security guards -> rejects non-HTTPS seal_verify_url, rejects missing/bad SHA-256, rejects non-HTTPS seal_api_base_url, rejects bad head_sha

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUN_SH="$SCRIPT_DIR/run.sh"
BIN="${SEAL_VERIFY_BIN:-$(command -v seal-verify || true)}"

if [[ -z "$BIN" || ! -x "$BIN" ]]; then
  echo "Error: set SEAL_VERIFY_BIN to a compiled seal-verify binary to run this suite." >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ARTIFACT="$TMP/build-evidence.txt"
printf 'seal-gxp-build-artifact-v1\n' > "$ARTIFACT"

STATE_DIR="$TMP/state"
GH_OUT_1="$TMP/gh-out-1.txt"
GH_OUT_2="$TMP/gh-out-2.txt"
R1_PATH="$TMP/receipt-1.json"
R2_PATH="$TMP/receipt-2.json"
PUB_PATH="$TMP/producer-pub.pem"
HEAD_SHA="111122223333444455556666777788889999aaaa"

echo "[1/6] emit-ci failed attempt preserves signed receipt before failing step..."
RC=0
GITHUB_OUTPUT="$GH_OUT_1" \
INPUT_MODE="emit-ci" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_REPOSITORY="opvia/edge" \
INPUT_HEAD_SHA="$HEAD_SHA" \
INPUT_PR_NUMBER="309" \
INPUT_RUN_ID="987654" \
INPUT_SPEC_VERSION="1.3.29" \
INPUT_STATE_DIR="$STATE_DIR" \
INPUT_OUTPUT_PATH="$R1_PATH" \
INPUT_PUBLIC_KEY_OUT="$PUB_PATH" \
INPUT_CHECKS=$'unit-tests=pass\nclippy=fail' \
INPUT_ARTIFACTS="$ARTIFACT" \
INPUT_FAIL_ON_VERDICT="true" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?

test "$RC" -ne 0 || { echo "FAIL: expected non-zero exit on verdict=fail"; exit 1; }
test -s "$R1_PATH" || { echo "FAIL: receipt-1.json was not written"; exit 1; }
test -s "$PUB_PATH" || { echo "FAIL: producer-pub.pem was not exported"; exit 1; }

R1_SHA="$(grep '^receipt_sha256=' "$GH_OUT_1" | cut -d= -f2)"
R1_VERDICT="$(grep '^verdict=' "$GH_OUT_1" | cut -d= -f2)"
R1_COMMIT="$(grep '^verified_commit_sha=' "$GH_OUT_1" | cut -d= -f2)"
test "$R1_VERDICT" = "fail" || { echo "FAIL: expected verdict=fail, got $R1_VERDICT"; exit 1; }
test "$R1_COMMIT" = "$HEAD_SHA" || { echo "FAIL: head_sha mismatch"; exit 1; }
test "${#R1_SHA}" -eq 64 || { echo "FAIL: invalid receipt_sha256 $R1_SHA"; exit 1; }

echo "[2/6] emit-ci retry supersedes failed receipt cleanly..."
GITHUB_OUTPUT="$GH_OUT_2" \
INPUT_MODE="emit-ci" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_REPOSITORY="opvia/edge" \
INPUT_HEAD_SHA="$HEAD_SHA" \
INPUT_PR_NUMBER="309" \
INPUT_RUN_ID="987655" \
INPUT_SPEC_VERSION="1.3.29" \
INPUT_STATE_DIR="$STATE_DIR" \
INPUT_OUTPUT_PATH="$R2_PATH" \
INPUT_PUBLIC_KEY_OUT="$PUB_PATH" \
INPUT_CHECKS=$'unit-tests=pass\nclippy=pass' \
INPUT_ARTIFACTS="$ARTIFACT" \
INPUT_SUPERSEDES="$R1_SHA" \
INPUT_FAIL_ON_VERDICT="true" \
  bash "$RUN_SH" >/dev/null

R2_VERDICT="$(grep '^verdict=' "$GH_OUT_2" | cut -d= -f2)"
test "$R2_VERDICT" = "pass" || { echo "FAIL: expected verdict=pass, got $R2_VERDICT"; exit 1; }

echo "[3/6] verify-chain passes with pinned public key and rejects tampering/unpinned..."
INPUT_MODE="verify-chain" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_VERIFY_FILES="${R1_PATH},${R2_PATH}" \
INPUT_TRUSTED_PUBLIC_KEY="$PUB_PATH" \
  bash "$RUN_SH" >/dev/null

# Unpinned verification MUST fail closed
RC=0
INPUT_MODE="verify-receipt" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_VERIFY_FILES="$R2_PATH" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: unpinned verify-receipt should fail closed"; exit 1; }

# Tampered receipt MUST fail closed
TAMPERED="$TMP/tampered.json"
sed 's/"1.3.29"/"9.9.9-forged"/' "$R2_PATH" > "$TAMPERED"
RC=0
INPUT_MODE="verify-receipt" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_VERIFY_FILES="$TAMPERED" \
INPUT_TRUSTED_PUBLIC_KEY="$PUB_PATH" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: tampered receipt was accepted"; exit 1; }

echo "[4/6] verify-zip verifies Decision ZIP with MANIFEST.sha256 and embedded receipts..."
ZIP_OK="$TMP/decision-ok.zip"
ZIP_BAD="$TMP/decision-bad.zip"
python3 - "$ZIP_OK" "$ZIP_BAD" "$R1_PATH" "$R2_PATH" "$ARTIFACT" <<'PY'
import hashlib, sys, zipfile
zip_ok, zip_bad, r1, r2, art = sys.argv[1:6]
files = {
    "evidence/build-evidence.txt": open(art, "rb").read(),
    "receipts/01-attempt.json": open(r1, "rb").read(),
    "receipts/02-attempt.json": open(r2, "rb").read(),
}
manifest = "".join(f"{hashlib.sha256(data).hexdigest()}  {name}\n" for name, data in sorted(files.items()))
with zipfile.ZipFile(zip_ok, "w", zipfile.ZIP_DEFLATED) as z:
    for name, data in files.items():
        z.writestr(name, data)
    z.writestr("MANIFEST.sha256", manifest)
with zipfile.ZipFile(zip_bad, "w", zipfile.ZIP_DEFLATED) as z:
    for name, data in files.items():
        z.writestr(name, data)
    z.writestr("MANIFEST.sha256", manifest)
    z.writestr("sneaky-unmanifested.txt", b"injected")
PY

INPUT_MODE="verify-zip" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_VERIFY_FILES="$ZIP_OK" \
INPUT_TRUSTED_PUBLIC_KEY="$PUB_PATH" \
INPUT_REQUIRE_RECEIPTS="true" \
  bash "$RUN_SH" >/dev/null

RC=0
INPUT_MODE="verify-zip" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_VERIFY_FILES="$ZIP_BAD" \
INPUT_TRUSTED_PUBLIC_KEY="$PUB_PATH" \
INPUT_REQUIRE_RECEIPTS="true" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: Decision ZIP with unmanifested file was accepted"; exit 1; }

echo "[5/6] security guards reject insecure URLs, missing SHA-256, and invalid head_sha..."
RC=0
INPUT_SEAL_VERIFY_URL="http://insecure.example/seal-verify" \
INPUT_SEAL_VERIFY_SHA256="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: accepted http:// seal_verify_url"; exit 1; }

RC=0
INPUT_SEAL_VERIFY_URL="https://example.com/seal-verify" \
INPUT_SEAL_VERIFY_SHA256="not-a-sha" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: accepted invalid seal_verify_sha256"; exit 1; }

RC=0
INPUT_MODE="emit-ci" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_REPOSITORY="opvia/edge" \
INPUT_HEAD_SHA="not-a-commit-sha" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: accepted invalid head_sha"; exit 1; }

RC=0
INPUT_MODE="emit-ci" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_REPOSITORY="opvia/edge" \
INPUT_HEAD_SHA="$HEAD_SHA" \
INPUT_STATE_DIR="$STATE_DIR" \
INPUT_OUTPUT_PATH="$TMP/r3.json" \
INPUT_CHECKS="lint=pass" \
INPUT_SEAL_API_BASE_URL="http://backend.seal.run/api" \
INPUT_SEAL_API_TOKEN="tok_test" \
  bash "$RUN_SH" >/dev/null 2>&1 || RC=$?
test "$RC" -ne 0 || { echo "FAIL: accepted http:// seal_api_base_url"; exit 1; }

echo "[6/6] receipt_signing_key_json secret is masked, signs with exact keyId, and is wiped on exit..."
SECRET_DIR="$TMP/secret-state"
mkdir -p "$SECRET_DIR"
KEY_JSON_OUT="$("$BIN" keygen --state "$SECRET_DIR")"
EXPECTED_KEY_ID="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["keyId"])' "$KEY_JSON_OUT")"
SIGNING_KEY_JSON="$(cat "$SECRET_DIR/receipt-signing-key.json")"
EPHEMERAL_STATE="$TMP/ephemeral-state"
GH_OUT_3="$TMP/gh-out-3.txt"
MASK_LOG="$TMP/mask.log"

GITHUB_OUTPUT="$GH_OUT_3" \
INPUT_MODE="emit-ci" \
INPUT_SEAL_VERIFY_BIN="$BIN" \
INPUT_REPOSITORY="opvia/edge" \
INPUT_HEAD_SHA="$HEAD_SHA" \
INPUT_SPEC_VERSION="1.3.29" \
INPUT_STATE_DIR="$EPHEMERAL_STATE" \
INPUT_RECEIPT_SIGNING_KEY_JSON="$SIGNING_KEY_JSON" \
INPUT_OUTPUT_PATH="$TMP/r-secret.json" \
INPUT_PUBLIC_KEY_OUT="$TMP/pub-secret.pem" \
INPUT_CHECKS="build=pass" \
  bash "$RUN_SH" >"$MASK_LOG"

grep -q '::add-mask::' "$MASK_LOG" || { echo "FAIL: signing key secret was not masked"; exit 1; }
ACTUAL_KEY_ID="$(grep '^key_id=' "$GH_OUT_3" | cut -d= -f2)"
test "$ACTUAL_KEY_ID" = "$EXPECTED_KEY_ID" || { echo "FAIL: key_id mismatch ($ACTUAL_KEY_ID != $EXPECTED_KEY_ID)"; exit 1; }
test ! -f "$EPHEMERAL_STATE/receipt-signing-key.json" || { echo "FAIL: ephemeral signing key file was not deleted on exit"; exit 1; }

echo "ALL seal-verify GitHub Action tests PASSED!"
