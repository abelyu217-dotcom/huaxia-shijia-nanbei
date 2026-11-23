# @hwo/api 生产镜像（多阶段构建）
# 构建上下文：仓库根目录
#
# 设计原则：runtime 阶段保留 prisma CLI + tsx，便于容器内跑 migrate / seed。
# 多装几百 MB 换部署可靠性（避免 devDependency 在 prod 镜像里丢失）。

# ---------- 1. base ----------
FROM node:20-alpine AS base
RUN corepack enable && corepack prepare pnpm@10.5.2 --activate
WORKDIR /repo

# ---------- 2. build ----------
FROM base AS build
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json ./
COPY packages/shared/package.json packages/shared/
COPY packages/api/package.json packages/api/
COPY packages/worker/package.json packages/worker/
COPY packages/web/package.json packages/web/
RUN pnpm install --frozen-lockfile --filter @hwo/api...

COPY packages/shared packages/shared
COPY packages/api packages/api
COPY tsconfig.base.json ./
RUN cd /repo/packages/api && npx prisma generate && \
    pnpm --filter @hwo/shared build && \
    pnpm --filter @hwo/api build

# ---------- 3. runtime ----------
FROM base AS runtime
ENV NODE_ENV=production
WORKDIR /app

COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json ./
COPY packages/shared/package.json packages/shared/package.json
COPY packages/api/package.json packages/api/package.json

# 不使用 --prod，保留 prisma CLI / tsx（devDependencies）以便 migrate / seed
RUN pnpm install --frozen-lockfile --filter @hwo/api...

# 复制构建产物 + prisma schema（runtime 容器内可直接跑 prisma migrate / seed）
COPY --from=build /repo/packages/api/dist packages/api/dist
COPY --from=build /repo/packages/api/prisma packages/api/prisma
COPY --from=build /repo/packages/shared/dist packages/shared/dist

# 重新生成 Prisma Client（确保 runtime node_modules 与当前平台对齐）
RUN cd /app/packages/api && npx prisma generate

EXPOSE 3000
CMD ["node", "packages/api/dist/main.js"]
