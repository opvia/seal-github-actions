# Multi-stage container for the static Rust `seal-verify` GitHub Action (zero Node.js runtime).
# Expects a pinned seal-verify binary URL + SHA-256 build arg, or builds from pinned opvia/edge source.
FROM alpine:3.21@sha256:bc21487101ae47172509130ee1092cc273a831968d64b617776d1f69c81e42ab

ARG SEAL_VERIFY_URL=""
ARG SEAL_VERIFY_SHA256=""

RUN apk add --no-cache bash ca-certificates curl jq coreutils

COPY seal-verify/run.sh /usr/local/bin/seal-verify-action.sh
RUN chmod 0755 /usr/local/bin/seal-verify-action.sh

# Optionally bake a SHA-256-verified seal-verify binary at image build time when provided.
RUN if [ -n "$SEAL_VERIFY_URL" ]; then \
      test -n "$SEAL_VERIFY_SHA256" && \
      curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        -o /usr/local/bin/seal-verify "$SEAL_VERIFY_URL" && \
      echo "${SEAL_VERIFY_SHA256}  /usr/local/bin/seal-verify" | sha256sum -c - && \
      chmod 0755 /usr/local/bin/seal-verify; \
    fi

ENTRYPOINT ["/usr/local/bin/seal-verify-action.sh"]
