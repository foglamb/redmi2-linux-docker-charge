#!/bin/bash
# redmi2-install-docker — 在 Redmi 2 (wt88047) Ubuntu 24.04 上装 Docker，按 1~2GB 内存调优
# 用法：sudo bash redmi2-install-docker.sh
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then echo "请用 sudo 运行" >&2; exit 1; fi
export DEBIAN_FRONTEND=noninteractive

# ---------- 1. 基础依赖 ----------
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl gnupg iptables zram-tools

# ---------- 2. Docker 官方源（arm64 24.04 noble） ----------
install -m 0755 -d /etc/apt/keyrings
if [ ! -f /etc/apt/keyrings/docker.asc ]; then
	curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
	chmod a+r /etc/apt/keyrings/docker.asc
fi
. /etc/os-release
cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: ${VERSION_CODENAME}
Components: stable
Architectures: arm64
Signed-By: /etc/apt/keyrings/docker.asc
EOF
apt-get update
apt-get install -y --no-install-recommends docker-ce docker-ce-cli containerd.io docker-compose-plugin docker-buildx-plugin

# ---------- 3. 确认内核模块能加载 ----------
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
vm.overcommit_memory = 1
EOF
sysctl --system >/dev/null || true

# ---------- 4. 低内存调优：zram 1.5G + 限制日志 ----------
if [ -f /etc/default/zramswap ]; then
	sed -i 's/^#\?ALGO=.*/ALGO=zstd/; s/^#\?PERCENT=.*/PERCENT=75/' /etc/default/zramswap
	systemctl enable zramswap.service 2>/dev/null || true
fi
mkdir -p /etc/docker
cat > /etc/docker/daemon.json <<'EOF'
{
  "data-root": "/var/lib/docker",
  "log-driver": "local",
  "log-opts": { "max-size": "5m", "max-file": "2" },
  "storage-driver": "overlay2",
  "default-ulimits": { "nofile": { "Name": "nofile", "Hard": 4096, "Soft": 1024 } },
  "live-restore": true,
  "dns": ["223.5.5.5", "1.1.1.1"]
}
EOF
systemctl enable --now docker

# ---------- 5. 普通用户进 docker 组、确认限充单元已启用 ----------
if id umeko >/dev/null 2>&1; then
	usermod -aG docker umeko || true
fi
# 镜像里已由注入脚本启用了 .service/.timer；这里只是兜底（缺文件则忽略）
systemctl enable --now redmi2-charge-limit.service redmi2-charge-limit.timer 2>/dev/null || true

echo
echo "Docker 安装完成：$(docker --version 2>/dev/null || echo '请重新登录后再试')"
echo "检查命令：docker info | grep -E 'Storage|Memory|Cgroup'"
echo "限充检查：redmi2-charge-limit check"
echo "如提示权限不足：newgrp docker 或重新 SSH 登录"
