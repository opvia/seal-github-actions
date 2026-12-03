# .github/actions/upload-artifacts/Dockerfile

FROM node:22-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb

WORKDIR /app

RUN mkdir -p /app/upload-artifacts/dist /app/common \
    && chown -R node:node /app

USER node

COPY --chown=node:node package.json package-lock.json ./
RUN npm ci --ignore-scripts

COPY --chown=node:node tsconfig.json ./
COPY --chown=node:node common ./common
COPY --chown=node:node upload-artifacts/src ./upload-artifacts/src

RUN npm run build:artifacts

LABEL org.opencontainers.image.source=https://github.com/opvia/seal-github-actions
LABEL org.opencontainers.image.description="Finds artifacts based on patterns, uploads them to Seal, and links them to a Seal entity."
LABEL repository="https://github.com/opvia/seal-github-actions"
LABEL homepage="https://github.com/opvia/seal-github-actions"
LABEL maintainer="Seal <support@seal.run>"

ENTRYPOINT ["node", "/app/upload-artifacts/dist/index.js"]
