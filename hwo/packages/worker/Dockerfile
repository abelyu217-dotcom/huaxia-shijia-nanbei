# @hwo/worker 生产镜像（多阶段构建）
# 构建上下文：仓库根目录
#
# 原实现手动把 build 阶段的 node_modules 硬拷到新 FROM，
# 在 musl/glibc 差异下会崩。改成和 api 一样的简洁结构。

FROM node:20-alpine AS base
RUN corepack enable && corepack prepare pnpm@10.5.2 --activate
WORKDIR /repo

FROM base AS build
COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json ./
COPY packages/shared/package.json packages/shared/
COPY packages/api/package.json packages/api/
COPY packages/worker/package.json packages/worker/
COPY packages/web/package.json packages/web/
RUN pnpm install --frozen-lockfile --filter @hwo/worker...

COPY packages/shared packages/shared
COPY packages/api packages/api
COPY packages/worker packages/worker
COPY tsconfig.base.json ./
# worker 用到 @prisma/client（adapter-pg），需要先生成 Client
RUN cd /repo/packages/api && npx prisma generate && \
    pnpm --filter @hwo/shared build && \
    pnpm --filter @hwo/worker build

FROM node:20-alpine AS runtime
ENV NODE_ENV=production
WORKDIR /app

COPY package.json pnpm-lock.yaml pnpm-workspace.yaml tsconfig.base.json ./
COPY packages/shared/package.json packages/shared/package.json
COPY packages/worker/package.json packages/worker/package.json

RUN pnpm install --frozen-lockfile --filter @hwo/worker...

COPY --from=build /repo/packages/worker/dist packages/worker/dist
COPY --from=build /repo/packages/shared/dist packages/shared/dist
COPY --from=build /repo/packages/api/prisma packages/api/prisma

EXPOSE 0
CMD ["node", "packages/worker/dist/worker.js"]
