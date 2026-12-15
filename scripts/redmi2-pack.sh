#!/bin/bash
# redmi2-pack — 从官方 umeko 包一键生成"预置全部优化"的可刷机包
#
# 做四件事：
#   1. 从 zip 里取出 bootfs.img / lk2nd / rootfs.img
#   2. 把脚本/单元/固件/文档注入 rootfs（redmi2-inject-image.sh）
#   3. 把 raw ext4 转回 fastboot 需要的 sparse 格式
#   4. 组装目录 + 写入 flash.sh/README/SHA256SUMS，打成最终 zip
#
# 用法：
#   bash redmi2-pack.sh <官方 umeko zip> [固件 tar.gz] [输出目录]
# 例：
#   bash redmi2-pack.sh ~/umeko-wt88047+vivo-y23l-ubuntu24.04-v2.0-extlinux.zip \
#        ~/msm8916-firmware.tar.gz ~/out
#
# 依赖：python3、debugfs/e2fsck、zip、tar（不需要 root、不需要 mount）
set -euo pipefail

ZIP=${1:?用法: $0 <官方 umeko zip> [固件 tar.gz] [输出目录]}
FW=${2:-}
OUT=${3:-$(pwd)/out}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=$(cd "$HERE/.." && pwd)

[ -f "$ZIP" ] || { echo "找不到 $ZIP" >&2; exit 1; }
mkdir -p "$OUT"

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

echo "==> [1/4] 解包官方镜像"
unzip -q -o "$ZIP" -d "$WORK/src"
# 官方包可能是平铺的，也可能套一层目录
SRC=$(dirname "$(find "$WORK/src" -name 'rootfs.img' | head -1)")
[ -n "$SRC" ] || { echo "zip 里找不到 rootfs.img" >&2; exit 1; }
echo "    源目录：$SRC"
ls -1 "$SRC"

# 如果给了固件包，就放到资料目录下让注入脚本用
if [ -n "$FW" ]; then
	[ -f "$FW" ] || { echo "找不到固件包 $FW" >&2; exit 1; }
	mkdir -p "$BASE/fw"
	cp -f "$FW" "$BASE/fw/msm8916-firmware.tar.gz"
	echo "    固件：$BASE/fw/msm8916-firmware.tar.gz"
fi

echo "==> [2/4] 注入脚本/单元/固件/文档"
RAW="$WORK/rootfs-injected.img"
bash "$HERE/redmi2-inject-image.sh" "$SRC/rootfs.img" "$RAW" "$BASE"

echo "==> [3/4] 转 sparse（fastboot 需要）"
PKG="$OUT/redmi2-package"
rm -rf "$PKG"
mkdir -p "$PKG"
cp "$SRC/bootfs.img" "$PKG/"
cp "$SRC/lk2nd-msm8916.img" "$PKG/"
python3 "$HERE/img2simg.py" "$RAW" "$PKG/rootfs.img"

# 保留原始构建信息（追溯用）
[ -f "$SRC/BUILD-INFO.txt" ] && cp "$SRC/BUILD-INFO.txt" "$PKG/BUILD-INFO-orig.txt"

echo "==> [4/4] 组装并打包"
cp "$BASE/files/flash.sh" "$PKG/flash.sh"
chmod 755 "$PKG/flash.sh"
cp "$BASE/files/flash.bat" "$PKG/flash.bat"
cp "$BASE/files/redmi2-README.md" "$PKG/README.md"

cat > "$PKG/BUILD-INFO.txt" <<EOF
package:  redmi2-linux-docker-charge (基于官方 umeko Ubuntu 24.04 v2.0 注入)
device:   Xiaomi Redmi 2 (wt88047), dtb qcom/msm8916-wingtech-wt88047.dtb
soc:      msm8916
built:    $(date -u +%Y-%m-%dT%H:%M:%SZ)
source:   $(basename "$ZIP")

分区布局（extlinux 变体）：
  boot     <- lk2nd-msm8916.img   从原厂 fastboot 刷一次
  system   <- bootfs.img          64MB ext2
  userdata <- rootfs.img          sparse ext4

预置内容：
  · 限充 redmi2-charge-limit（4.00V 浮充 + 80% 停充 + 45°C 高温保护）
  · 优化 redmi2-optimize（zram/journald/noatime/watchdog/trim/docker-limit）
  · 巡检 redmi2-health、备份 redmi2-backup、网络 redmi2-net、服务 redmi2-svc
  · 固件 /usr/lib/firmware（43 个文件）
  · 文档 /usr/share/doc/redmi2/README.md

Login: umeko / 1234
EOF

(cd "$PKG" && sha256sum lk2nd-msm8916.img bootfs.img rootfs.img > SHA256SUMS)

FINAL="$OUT/redmi2-wt88047-ubuntu2404-pkg.tar.gz"
tar czf "$FINAL" -C "$OUT" redmi2-package
echo
echo "==> 完成：$FINAL"
ls -lh "$FINAL"
echo
echo "解压后进入目录运行：sudo bash flash.sh"
