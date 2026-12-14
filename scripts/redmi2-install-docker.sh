#!/bin/bash
# redmi2-install-docker — 在 Redmi 2 (wt88047) Ubuntu 24.04 上装 Docker，
# 按 1~2GB 内存 + 小容量 eMMC 调优。
# 用法：sudo bash redmi2-install-docker.sh
#       sudo MUDA=1 bash redmi2-install-docker.sh   # 用国内镜像源
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then echo "请用 sudo 运行" >&2; exit 1; fi
export DEBIAN_FRONTEND=noninteractive

# 可调参数
DATA_ROOT=${DATA_ROOT:-/var/lib/docker}
MUDA=${MUDA:-0}          # 1 = 用国内镜像源（docker-ce 源 + registry mirror）
COMPOSE_DIR=${COMPOSE_DIR:-/opt/docker-compose}

echo "==> 1/6 基础依赖"
apt-get update
# iptables：docker-ce 的显式依赖，但精简镜像里可能没装
# zram-tools 不装，用 redmi2-optimize 的 zram 方案（零依赖）
apt-get install -y --no-install-recommends \
    ca-certificates curl gnupg iptables iproute2

echo "==> 2/6 Docker 源"
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.asc ]; then
    if [ "$MUDA" = "1" ]; then
        curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/ubuntu/gpg \
            -o /etc/apt/keyrings/docker.asc
    else
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
            -o /etc/apt/keyrings/docker.asc
    fi
    chmod a+r /etc/apt/keyrings/docker.asc
fi
. /etc/os-release
if [ "$MUDA" = "1" ]; then
    DOCKER_URI="https://mirrors.aliyun.com/docker-ce/linux/ubuntu"
else
    DOCKER_URI="https://download.docker.com/linux/ubuntu"
fi
cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: ${DOCKER_URI}
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: arm64
Signed-By: /etc/apt/keyrings/docker.asc
EOF
apt-get update

echo "==> 3/6 安装 docker-ce（arm64 nobel 版）"
apt-get install -y --no-install-recommends \
    docker-ce docker-ce-cli containerd.io \
    docker-compose-plugin docker-buildx-plugin

echo "==> 4/6 内核模块"
# 这些模块在 msm8916 主线内核里是 m（模块），必须开机加载，否则 docker
# 建网桥/overlay 时会报错。i2c-dev + smb1360 是限充工具要的。
modprobe overlay 2>/dev/null || true
modprobe br_netfilter 2>/dev/null || true
modprobe nf_tables 2>/dev/null || true
modprobe veth 2>/dev/null || true
modprobe bridge 2>/dev/null || true
modprobe i2c-dev 2>/dev/null || true
modprobe smb1360 2>/dev/null || true
cat > /etc/modules-load.d/redmi2-docker.conf <<'EOF'
overlay
br_netfilter
nf_tables
veth
bridge
i2c-dev
smb1360
EOF
cat > /etc/sysctl.d/90-redmi2-docker.conf <<'EOF'
net.ipv4.ip_forward = 1
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
# 容器内存紧张时允许过量提交，配合下面 daemon.json 的 ulimit/内存限制
vm.overcommit_memory = 1
# 提高 inotify 上限（很多容器应用要）
fs.inotify.max_user_instances = 512
fs.inotify.max_user_watches = 16384
EOF
sysctl --system >/dev/null || true

echo "==> 5/6 写 daemon.json（低内存 + 省 eMMC）"
mkdir -p /etc/docker
if [ -f /etc/docker/daemon.json ] && [ ! -f /etc/docker/daemon.json.redmi2.bak ]; then
    cp /etc/docker/daemon.json /etc/docker/daemon.json.redmi2.bak
fi
if [ "$MUDA" = "1" ]; then
    MIRRORS='"registry-mirrors": ["https://docker.m.daocloud.io", "https://dockerproxy.net", "https://hub-mirror.c.163.com"],'
else
    MIRRORS=''
fi
cat > /etc/docker/daemon.json <<EOF
{
  "data-root": "${DATA_ROOT}",
  ${MIRRORS}
  "log-driver": "local",
  "log-opts": { "max-size": "5m", "max-file": "2" },
  "storage-driver": "overlay2",
  "default-ulimits": { "nofile": { "Name": "nofile", "Hard": 4096, "Soft": 1024 } },
  "live-restore": true,
  "dns": ["223.5.5.5", "1.1.1.1"],
  "default-address-pools": [ { "base": "172.30.0.0/16", "size": 24 } ],
  "max-concurrent-downloads": 2,
  "max-concurrent-uploads": 1,
  "experimental": false
}
EOF
# 语法检查（docker 在的话）
if command -v dockerd >/dev/null 2>&1; then
    if ! dockerd --validate --config-file /etc/docker/daemon.json >/dev/null 2>&1; then
        echo "警告：daemon.json 校验失败，回滚备份" >&2
        if [ -f /etc/docker/daemon.json.redmi2.bak ]; then
            cp /etc/docker/daemon.json.redmi2.bak /etc/docker/daemon.json
        fi
        exit 1
    fi
fi

systemctl enable --now docker
# 把 docker.socket 也停掉：docker.service 已直接监听 socket，socket 激活会让
# "手动停掉"的 docker 在有人连 /var/run/docker.sock 时自己又起来。
systemctl disable --now docker.socket 2>/dev/null || true

echo "==> 6/6 用户组、compose 目录、限充单元"
if id umeko >/dev/null 2>&1; then
    usermod -aG docker umeko || true
fi
mkdir -p "$COMPOSE_DIR"
cat > "$COMPOSE_DIR/hello.yml" <<'EOF'
# 冒烟测试：docker compose -f /opt/docker-compose/hello.yml up -d
# 访问 http://<手机IP>:8080 （arm64 的 whoami 镜像）
services:
  hello:
    image: traefik/whoami:latest
    container_name: hello
    restart: unless-stopped
    ports:
      - "8080:80"
    mem_limit: 32m
    cpus: 0.25
EOF
# 镜像内已由注入脚本启用；这里兜底，缺文件就忽略
systemctl enable --now redmi2-charge-limit.service redmi2-charge-limit.timer 2>/dev/null || true

echo
echo "Docker 安装完成：$(docker --version 2>/dev/null || echo '请重新登录后再试')"
echo "检查命令：docker info | grep -E 'Storage|Memory|Cgroup'"
echo "限充检查：redmi2-charge-limit check"
echo "如提示权限不足：newgrp docker 或重新 SSH 登录"
echo "内存紧张时：sudo redmi2-optimize apply   （启用 zram 等）"
echo "冒烟测试：sudo docker compose -f $COMPOSE_DIR/hello.yml up -d && curl http://127.0.0.1:8080"
