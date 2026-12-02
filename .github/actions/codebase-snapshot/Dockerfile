# .github/actions/codebase-snapshot/Dockerfile

FROM node:22-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb

WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends \
    zip \
    tar \
    && apt-get clean && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /app/codebase-snapshot/dist /app/common \
    && chown -R node:node /app

USER node

COPY --chown=node:node package.json package-lock.json ./
RUN npm ci --ignore-scripts

COPY --chown=node:node tsconfig.json ./
COPY --chown=node:node common ./common
COPY --chown=node:node codebase-snapshot/src ./codebase-snapshot/src

RUN npm run build:snapshot

LABEL org.opencontainers.image.source=https://github.com/opvia/seal-github-actions
LABEL org.opencontainers.image.description="Creates a codebase snapshot archive and uploads to Seal."
LABEL repository="https://github.com/opvia/seal-github-actions"
LABEL homepage="https://github.com/opvia/seal-github-actions"
LABEL maintainer="Seal <support@seal.run>"

ENTRYPOINT ["node", "/app/codebase-snapshot/dist/index.js"]
