#!/usr/bin/env bash
set -euo pipefail

# Static Rust `seal-verify` action runner (zero Node.js / npm install required).
# Enforces SHA-256 pinning for downloaded binaries, strict `pr.head.sha` binding,
# causal `supersedes` receipt lineage, HTTPS-only receipt delivery, and secret cleanup.

TMP_WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/seal-verify-work.XXXXXX")"
EPHEMERAL_KEY_FILE=""

cleanup() {
  if [[ -n "$EPHEMERAL_KEY_FILE" && -f "$EPHEMERAL_KEY_FILE" ]]; then
    rm -f "$EPHEMERAL_KEY_FILE"
  fi
  rm -rf "$TMP_WORK"
}
trap cleanup EXIT

# Mask sensitive inputs immediately in GitHub Actions logs.
if [[ -n "${INPUT_SEAL_API_TOKEN:-}" ]]; then
  printf '::add-mask::%s\n' "$INPUT_SEAL_API_TOKEN"
fi
if [[ -n "${INPUT_RECEIPT_SIGNING_KEY_JSON:-}" ]]; then
  while IFS= read -r line; do
    [[ -n "$line" ]] && printf '::add-mask::%s\n' "$line"
  done <<< "$INPUT_RECEIPT_SIGNING_KEY_JSON"
fi

compute_sha256() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print tolower($1)}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print tolower($1)}'
  else
    echo "Error: neither sha256sum nor shasum is installed." >&2
    exit 1
  fi
}

json_field() {
  local json="$1"
  local key="$2"
  if command -v jq >/dev/null 2>&1; then
    jq -r --arg k "$key" '.[$k] // empty' <<< "$json"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); v=d.get(sys.argv[2]); print("" if v is None else v)' "$json" "$key"
  else
    echo "Error: neither jq nor python3 is installed to parse seal-verify JSON output." >&2
    exit 1
  fi
}

set_output() {
  local key="$1"
  local val="$2"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "$key" "$val" >> "$GITHUB_OUTPUT"
  fi
}

resolve_binary() {
  if [[ -n "${INPUT_SEAL_VERIFY_BIN:-}" ]]; then
    if [[ ! -x "$INPUT_SEAL_VERIFY_BIN" ]]; then
      echo "Error: seal_verify_bin is not executable: $INPUT_SEAL_VERIFY_BIN" >&2
      exit 1
    fi
    printf '%s' "$INPUT_SEAL_VERIFY_BIN"
    return 0
  fi

  if command -v seal-verify >/dev/null 2>&1; then
    command -v seal-verify
    return 0
  fi

  if [[ -n "${INPUT_SEAL_VERIFY_URL:-}" ]]; then
    if [[ "$INPUT_SEAL_VERIFY_URL" != https://* ]]; then
      echo "Error: seal_verify_url must use https:// (refusing insecure binary download)." >&2
      exit 1
    fi
    local expected_sha
    expected_sha="$(printf '%s' "${INPUT_SEAL_VERIFY_SHA256:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
    if [[ ! "$expected_sha" =~ ^[0-9a-f]{64}$ ]]; then
      echo "Error: seal_verify_sha256 (64-hex SHA-256) is required when using seal_verify_url." >&2
      exit 1
    fi
    local dest="$TMP_WORK/seal-verify"
    curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
      --max-time 60 --output "$dest" "$INPUT_SEAL_VERIFY_URL"
    local actual_sha
    actual_sha="$(compute_sha256 "$dest")"
    if [[ "$actual_sha" != "$expected_sha" ]]; then
      echo "Error: seal-verify SHA-256 mismatch! expected=$expected_sha actual=$actual_sha" >&2
      exit 1
    fi
    chmod 0755 "$dest"
    printf '%s' "$dest"
    return 0
  fi

  echo "Error: no seal-verify binary found. Provide seal_verify_bin, use the GHCR seal-verify-action container, or set seal_verify_url + seal_verify_sha256." >&2
  exit 1
}

BIN="$(resolve_binary)"
MODE="${INPUT_MODE:-emit-ci}"

case "$MODE" in
  emit-ci)
    REPO="${INPUT_REPOSITORY:-${GITHUB_REPOSITORY:-}}"
    HEAD_SHA="${INPUT_HEAD_SHA:-}"
    SPEC_VER="${INPUT_SPEC_VERSION:-1.0.0}"
    ENV_CLASS="${INPUT_ENVIRONMENT_CLASS:-validation}"
    STATE_DIR="${INPUT_STATE_DIR:-$TMP_WORK/state}"
    OUT_PATH="${INPUT_OUTPUT_PATH:-${RUNNER_TEMP:-$TMP_WORK}/seal-ci-receipt.json}"
    PUB_OUT="${INPUT_PUBLIC_KEY_OUT:-${RUNNER_TEMP:-$TMP_WORK}/seal-ci-public.pem}"

    if [[ -z "$REPO" ]]; then
      echo "Error: repository input (OWNER/REPO) is required for emit-ci." >&2
      exit 1
    fi
    if [[ ! "$HEAD_SHA" =~ ^[0-9a-fA-F]{40,64}$ ]]; then
      echo "Error: head_sha must be a 40-64 hex commit SHA (got: '$HEAD_SHA')." >&2
      exit 1
    fi

    mkdir -p "$STATE_DIR"
    chmod 0700 "$STATE_DIR" 2>/dev/null || true

    if [[ -n "${INPUT_RECEIPT_SIGNING_KEY_JSON:-}" ]]; then
      EPHEMERAL_KEY_FILE="$STATE_DIR/receipt-signing-key.json"
      (umask 077 && printf '%s' "$INPUT_RECEIPT_SIGNING_KEY_JSON" > "$EPHEMERAL_KEY_FILE")
    fi

    # Export producer public key PEM for downstream verification & pinning.
    "$BIN" keygen --state "$STATE_DIR" --export-pub "$PUB_OUT" >/dev/null

    ARGS=(
      emit-ci
      --repo "$REPO"
      --sha "$HEAD_SHA"
      --spec-version "$SPEC_VER"
      --env "$ENV_CLASS"
      --state "$STATE_DIR"
      --out "$OUT_PATH"
    )
    if [[ -n "${INPUT_PR_NUMBER:-}" ]]; then
      ARGS+=(--pr "$INPUT_PR_NUMBER")
    fi
    if [[ -n "${INPUT_RUN_ID:-}" ]]; then
      ARGS+=(--run-id "$INPUT_RUN_ID")
    fi
    if [[ -n "${INPUT_SUPERSEDES:-}" ]]; then
      ARGS+=(--supersedes "$INPUT_SUPERSEDES")
    fi
    if [[ -n "${INPUT_CHECKS_JSON:-}" ]]; then
      ARGS+=(--checks-json "$INPUT_CHECKS_JSON")
    fi
    if [[ -n "${INPUT_CHECKS:-}" ]]; then
      while IFS= read -r entry; do
        entry="$(printf '%s' "$entry" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$entry" || "$entry" == \#* ]] && continue
        ARGS+=(--check "$entry")
      done <<< "$INPUT_CHECKS"
    fi
    if [[ -n "${INPUT_ARTIFACTS:-}" ]]; then
      while IFS= read -r art; do
        art="$(printf '%s' "$art" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        [[ -z "$art" || "$art" == \#* ]] && continue
        ARGS+=(--artifact "$art")
      done <<< "$INPUT_ARTIFACTS"
    fi

    # Run emit-ci: capture exit status so even `verdict=fail` still publishes outputs & delivers to Seal
    # (preserving failed attempt history in the causal chain before failing the workflow step).
    EMIT_RC=0
    EMIT_OUT="$("$BIN" "${ARGS[@]}")" || EMIT_RC=$?
    printf '%s\n' "$EMIT_OUT"

    if [[ ! -f "$OUT_PATH" ]]; then
      echo "Error: seal-verify emit-ci did not produce receipt file at $OUT_PATH (exit $EMIT_RC)." >&2
      exit "${EMIT_RC:-1}"
    fi

    RECEIPT_SHA="$(json_field "$EMIT_OUT" receiptSha256)"
    KEY_ID="$(json_field "$EMIT_OUT" keyId)"
    VERDICT="$(json_field "$EMIT_OUT" verificationVerdict)"

    set_output "receipt_path" "$OUT_PATH"
    set_output "receipt_sha256" "$RECEIPT_SHA"
    set_output "key_id" "$KEY_ID"
    set_output "public_key_path" "$PUB_OUT"
    set_output "verified_commit_sha" "$HEAD_SHA"
    set_output "verdict" "$VERDICT"

    # Optional delivery to Seal Platform POST /api/v3/edge-receipts (HTTPS-only, zero redirects).
    if [[ -n "${INPUT_SEAL_API_BASE_URL:-}" ]]; then
      if [[ "$INPUT_SEAL_API_BASE_URL" != https://* ]]; then
        echo "Error: seal_api_base_url must use https:// (refusing plaintext token transmission)." >&2
        exit 1
      fi
      if [[ -z "${INPUT_SEAL_API_TOKEN:-}" ]]; then
        echo "Error: seal_api_token is required when seal_api_base_url is set." >&2
        exit 1
      fi
      BASE_TRIMMED="${INPUT_SEAL_API_BASE_URL%/}"
      if [[ "$BASE_TRIMMED" == */api ]]; then
        RECEIPT_URL="${BASE_TRIMMED}/v3/edge-receipts"
      else
        RECEIPT_URL="${BASE_TRIMMED}/api/v3/edge-receipts"
      fi
      HTTP_CODE="$(curl --silent --show-error --proto '=https' --tlsv1.2 --max-redirs 0 \
        --max-time 30 \
        --output "$TMP_WORK/seal-post.out" \
        --write-out '%{http_code}' \
        -X POST "$RECEIPT_URL" \
        -H "Authorization: Bearer ${INPUT_SEAL_API_TOKEN}" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json" \
        --data-binary "@${OUT_PATH}")"
      if [[ "$HTTP_CODE" -lt 200 || "$HTTP_CODE" -ge 300 ]]; then
        echo "Error: Seal receipt delivery failed with HTTP $HTTP_CODE" >&2
        exit 1
      fi
      echo "Delivered signed receipt $RECEIPT_SHA to Seal Platform (HTTP $HTTP_CODE)."
    fi

    if [[ "${INPUT_FAIL_ON_VERDICT:-true}" == "true" && "$VERDICT" != "pass" ]]; then
      echo "Error: signed CI receipt verdict is '$VERDICT' (receiptSha256=$RECEIPT_SHA; pass this hash as supersedes on retry)." >&2
      exit 1
    fi
    ;;

  verify-receipt)
    [[ -n "${INPUT_VERIFY_FILES:-}" ]] || { echo "Error: verify_files is required." >&2; exit 1; }
    ARGS=(receipt --file "$INPUT_VERIFY_FILES")
    [[ -n "${INPUT_TRUSTED_PUBLIC_KEY:-}" ]] && ARGS+=(--public-key "$INPUT_TRUSTED_PUBLIC_KEY")
    [[ -n "${INPUT_TRUSTED_KEY_ID:-}" ]] && ARGS+=(--key-id "$INPUT_TRUSTED_KEY_ID")
    "$BIN" "${ARGS[@]}"
    ;;

  verify-chain)
    [[ -n "${INPUT_VERIFY_FILES:-}" ]] || { echo "Error: verify_files (comma-separated) is required." >&2; exit 1; }
    ARGS=(chain --files "$INPUT_VERIFY_FILES")
    [[ -n "${INPUT_TRUSTED_PUBLIC_KEY:-}" ]] && ARGS+=(--public-key "$INPUT_TRUSTED_PUBLIC_KEY")
    [[ -n "${INPUT_TRUSTED_KEY_ID:-}" ]] && ARGS+=(--key-id "$INPUT_TRUSTED_KEY_ID")
    "$BIN" "${ARGS[@]}"
    ;;

  verify-zip)
    [[ -n "${INPUT_VERIFY_FILES:-}" ]] || { echo "Error: verify_files (ZIP path) is required." >&2; exit 1; }
    ARGS=(zip --file "$INPUT_VERIFY_FILES")
    [[ -n "${INPUT_TRUSTED_PUBLIC_KEY:-}" ]] && ARGS+=(--public-key "$INPUT_TRUSTED_PUBLIC_KEY")
    [[ -n "${INPUT_TRUSTED_KEY_ID:-}" ]] && ARGS+=(--key-id "$INPUT_TRUSTED_KEY_ID")
    [[ "${INPUT_ALLOW_EXTRA:-false}" == "true" ]] && ARGS+=(--allow-extra)
    [[ "${INPUT_REQUIRE_RECEIPTS:-true}" == "true" ]] && ARGS+=(--require-receipts)
    "$BIN" "${ARGS[@]}"
    ;;

  verify-manifest)
    [[ -n "${INPUT_VERIFY_FILES:-}" ]] || { echo "Error: verify_files (directory path) is required." >&2; exit 1; }
    ARGS=(manifest --dir "$INPUT_VERIFY_FILES")
    [[ "${INPUT_ALLOW_EXTRA:-false}" == "true" ]] && ARGS+=(--allow-extra)
    "$BIN" "${ARGS[@]}"
    ;;

  *)
    echo "Error: unsupported mode '$MODE' (expected emit-ci, verify-receipt, verify-chain, verify-zip, or verify-manifest)." >&2
    exit 1
    ;;
esac
