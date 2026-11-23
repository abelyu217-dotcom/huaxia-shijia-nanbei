#!/usr/bin/env bash
# HWO 一键部署脚本（Linux 服务器）
#
# 用法（在仓库根目录）：
#   ./deploy.sh setup       # 首次：装 Docker + Compose
#   ./deploy.sh init-env    # 首次：生成 .env 并填强密码
#   ./deploy.sh build       # 构建镜像
#   ./deploy.sh up          # 启动服务（不含 migrate/seed）
#   ./deploy.sh init        # 数据库 migrate + seed（首次）
#   ./deploy.sh all         # ★ 一键全流程：setup → init-env → build → up → init
#   ./deploy.sh migrate     # 仅 migrate（生产更新时用）
#   ./deploy.sh seed        # 仅 seed
#   ./deploy.sh logs        # 滚动日志
#   ./deploy.sh down        # 停止
#   ./deploy.sh update      # git pull → rebuild → restart → migrate
#   ./deploy.sh backup      # 备份 postgres 到 ./backups/
#   ./deploy.sh restore <f> # 从备份恢复
#
# 首次部署最短路径：./deploy.sh all
# 日常更新最短路径：./deploy.sh update

set -euo pipefail

COMPOSE="docker compose -f docker-compose.prod.yml"
ENV_FILE=".env"

red()   { printf "\033[31m%s\033[0m\n" "$*"; }
green() { printf "\033[32m%s\033[0m\n" "$*"; }
yellow(){ printf "\033[33m%s\033[0m\n" "$*"; }

require_env() {
  if [ ! -f "$ENV_FILE" ]; then
    red "错误：$ENV_FILE 不存在。先运行 ./deploy.sh init-env 或 ./deploy.sh all"
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$ENV_FILE"
}

require_docker() {
  if ! command -v docker &>/dev/null; then
    red "Docker 未安装。先运行 ./deploy.sh setup"
    exit 1
  fi
  if ! docker compose version &>/dev/null; then
    red "Docker Compose 插件未安装。先运行 ./deploy.sh setup"
    exit 1
  fi
}

# ─── 子命令 ───────────────────────────────────────────────────────

cmd_setup() {
  green "==> 安装 Docker + Compose 插件"
  if command -v docker &>/dev/null; then
    yellow "Docker 已安装：$(docker --version)"
  else
    curl -fsSL https://get.docker.com | sh
    systemctl enable --now docker 2>/dev/null || true
  fi
  docker --version
  docker compose version
  green "==> 设置 docker 日志轮转"
  mkdir -p /etc/docker 2>/dev/null || true
  cat <<'EOF' | tee /etc/docker/daemon.json >/dev/null
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "50m", "max-file": "3" }
}
EOF
  systemctl restart docker 2>/dev/null || true
  green "完成"
}

cmd_init_env() {
  if [ -f "$ENV_FILE" ]; then
    yellow "$ENV_FILE 已存在，跳过生成"
    return 0
  fi
  green "==> 生成 $ENV_FILE"
  local pg_pass redis_pass minio_pass jwt
  pg_pass=$(openssl rand -base64 32 | tr -d '/+=' | head -c 32)
  redis_pass=$(openssl rand -base64 32 | tr -d '/+=' | head -c 32)
  minio_pass=$(openssl rand -base64 32 | tr -d '/+=' | head -c 32)
  jwt=$(openssl rand -base64 32 | tr -d '/+=' | head -c 32)
  sed -e "s|__REPLACE_ME_WITH_STRONG_PASSWORD__|$pg_pass|g" \
      -e "s|REDIS_PASSWORD=__REPLACE_ME_WITH_STRONG_PASSWORD__|REDIS_PASSWORD=$redis_pass|" \
      -e "s|MINIO_ROOT_PASSWORD=__REPLACE_ME_WITH_STRONG_PASSWORD__|MINIO_ROOT_PASSWORD=$minio_pass|" \
      -e "s|JWT_SECRET=__REPLACE_ME_WITH_STRONG_PASSWORD__|JWT_SECRET=$jwt|" \
      .env.production.example > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  green "完成。密码已写入 $ENV_FILE（仅当前用户可读）"
  yellow "注意：记得把 .env 备份到安全位置（密钥/密码丢失不可逆）"
}

cmd_build() {
  require_env
  require_docker
  green "==> 构建镜像 (api / worker / web)"
  $COMPOSE build
  green "完成"
}

cmd_up() {
  require_env
  require_docker
  green "==> 启动服务（postgres / redis / minio / api / worker / web）"
  $COMPOSE up -d
  yellow "等待健康检查..."
  sleep 5
  $COMPOSE ps
  green "完成"
}

cmd_init_db() {
  require_env
  require_docker
  green "==> 数据库初始化：migrate + seed"
  # init 容器用 profiles，需要 run 而不是 up
  $COMPOSE run --rm init
  green "完成"
}

cmd_migrate() {
  require_env
  require_docker
  green "==> Prisma migrate deploy"
  $COMPOSE exec -T api sh -c 'cd packages/api && npx prisma migrate deploy'
  green "完成"
}

cmd_seed() {
  require_env
  require_docker
  green "==> Seed 数据库（仅首次）"
  $COMPOSE exec -T api sh -c 'cd packages/api && npx tsx prisma/seed.ts'
  green "完成"
}

cmd_logs() {
  require_docker
  $COMPOSE logs -f --tail=200
}

cmd_down() {
  require_docker
  $COMPOSE down
}

cmd_update() {
  require_env
  require_docker
  green "==> git pull"
  git pull --ff-only
  green "==> 重新构建 + 重启"
  $COMPOSE build
  $COMPOSE up -d
  green "==> migrate"
  cmd_migrate
  green "完成"
}

cmd_backup() {
  require_env
  require_docker
  local ts
  ts=$(date +%Y%m%d-%H%M%S)
  mkdir -p backups
  green "==> 备份 postgres 到 ./backups/pg-$ts.sql.gz"
  $COMPOSE exec -T postgres pg_dump -U "${POSTGRES_USER:-hwo}" "${POSTGRES_DB:-hwo}" \
    | gzip > "backups/pg-$ts.sql.gz"
  green "完成：./backups/pg-$ts.sql.gz ($(du -h backups/pg-$ts.sql.gz | cut -f1))"
}

cmd_restore() {
  require_env
  require_docker
  local file=$1
  [ -z "$file" ] && { red "用法: ./deploy.sh restore <backup.sql.gz>"; exit 1; }
  red "警告：将从 $file 恢复，会覆盖现有数据！"
  read -p "确认输入 yes 继续: " ans
  [ "$ans" = "yes" ] || { yellow "已取消"; exit 0; }
  gunzip -c "$file" | $COMPOSE exec -T postgres psql -U "${POSTGRES_USER:-hwo}" "${POSTGRES_DB:-hwo}"
  green "恢复完成"
}

cmd_health() {
  require_env
  require_docker
  green "==> 健康检查"
  $COMPOSE ps
  local web_port="${WEB_PORT:-80}"
  local code
  code=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${web_port}/" 2>/dev/null || echo "000")
  printf "  web  (:%s)   → HTTP %s\n" "$web_port" "$code"
  code=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${web_port}/api/auth/debug" 2>/dev/null || echo "000")
  printf "  api  (/api)   → HTTP %s\n" "$code"
  if [ "$code" = "200" ]; then
    green "全部正常 ✓"
  else
    red "有服务未就绪"
    exit 1
  fi
}

# ─── 一键全流程 ────────────────────────────────────────────────────

cmd_all() {
  yellow "========== 一键部署 HWO =========="
  cmd_setup
  cmd_init_env
  cmd_build
  cmd_up
  cmd_init_db
  cmd_health
  green ""
  green "🎉 部署完成！"
  local web_port="${WEB_PORT:-80}"
  green "访问地址：http://服务器IP:${web_port}/"
}

# ─── 路由 ────────────────────────────────────────────────────────

case "${1:-}" in
  all)      cmd_all ;;
  setup)    cmd_setup ;;
  init-env) cmd_init_env ;;
  build)    cmd_build ;;
  up)       cmd_up ;;
  init)     cmd_init_db ;;
  migrate)  cmd_migrate ;;
  seed)     cmd_seed ;;
  logs)     cmd_logs ;;
  down)     cmd_down ;;
  update)   cmd_update ;;
  backup)   cmd_backup ;;
  restore)  cmd_restore "${2:-}" ;;
  health)   cmd_health ;;
  *)
    cat <<EOF
HWO 一键部署脚本

用法：
  ./deploy.sh all          ★ 一键全流程：装 Docker → 建 .env → build → up → migrate+seed → 健康检查
  ./deploy.sh setup        安装 Docker + Compose
  ./deploy.sh init-env    生成 .env（自动填入强密码）
  ./deploy.sh build       构建 api / worker / web 镜像
  ./deploy.sh up          启动全部服务（不含 migrate/seed）
  ./deploy.sh init        migrate + seed（首次数据初始化）
  ./deploy.sh migrate     仅 migrate（schema 更新时）
  ./deploy.sh seed        仅 seed
  ./deploy.sh logs        滚动查看全部容器日志
  ./deploy.sh down        停止所有服务
  ./deploy.sh update      git pull → rebuild → restart → migrate（日常更新）
  ./deploy.sh backup      pg_dump 到 ./backups/
  ./deploy.sh restore <f> 从 .sql.gz 恢复
  ./deploy.sh health      检查服务状态 + HTTP 探活

首次部署最短：./deploy.sh all
日常更新最短：./deploy.sh update
EOF
    exit 1 ;;
esac
