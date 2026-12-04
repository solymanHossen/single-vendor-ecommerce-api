FROM node:24-alpine AS base
WORKDIR /app

FROM base AS deps
RUN apk add --no-cache python3 make g++
COPY package.json package-lock.json prisma.config.ts ./
RUN npm ci --no-audit --no-fund
COPY prisma ./prisma
RUN npx prisma generate

FROM deps AS build
COPY tsconfig*.json nest-cli.json ./
COPY src ./src
RUN npm run build

# Reuse the locked install instead of downloading dependencies twice.
FROM deps AS prod-deps
# @prisma/client declares an optional Prisma CLI peer. Ignore peer installs
# while pruning so CLI/Studio/TypeScript stay in the migration image only.
RUN npm prune --omit=dev --omit=optional --legacy-peer-deps --ignore-scripts --no-audit --no-fund \
    && rm -rf node_modules/.cache

# One-shot image with the locked Prisma CLI and versioned migrations.
FROM deps AS migrate
ENV NODE_ENV=production
CMD ["./node_modules/.bin/prisma", "migrate", "deploy"]

FROM base AS runtime
ENV NODE_ENV=production
ENV PORT=3002
RUN addgroup -S app && adduser -S app -G app \
    && mkdir -p /app/storage && chown app:app /app/storage
COPY --from=prod-deps /app/node_modules ./node_modules
COPY --from=deps /app/node_modules/.prisma ./node_modules/.prisma
COPY --from=build /app/dist ./dist
COPY package.json ./
COPY scripts/*.cjs ./scripts/
USER app
EXPOSE 3002
HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD node scripts/healthcheck.cjs
CMD ["node", "dist/main"]
