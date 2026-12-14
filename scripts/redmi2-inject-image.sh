#!/bin/bash
# redmi2-inject-image — 离线把限充服务、Docker 安装脚本、WiFi/基带固件注入 umeko Ubuntu rootfs.img
#
# 为什么需要离线注入：umeko 的 CI 公开包里不含高通专有固件（不可再分发），
# 而它自带的 modem 分区提取脚本在 wt88047 上因分区布局不兼容而取不到文件
# （源码注释原文：On-device auto-extract does not work on this device —
#  partition layout incompatible）。所以必须在 rootfs 里预置固件，否则没有
# WiFi 和基带。
#
# 依赖：e2fsprogs(debugfs, e2fsck)、python3、tar。不需要 mount、不需要 root。
# 用法：
#   bash redmi2-inject-image.sh <原rootfs.img> <输出rootfs.img> [资料目录]
# 资料目录默认为脚本的上一级，需含：
#   scripts/redmi2-charge-limit
#   scripts/redmi2-install-docker.sh
#   files/redmi2-charge-limit.service  files/redmi2-charge-limit.timer
#   fw/msm8916-firmware.tar.gz           （可选；没有则跳过固件）
set -euo pipefail

SRC=${1:?用法: $0 <原 rootfs.img> <输出 rootfs.img> [资料目录]}
DST=${2:?缺少输出文件}
BASE=${3:-$(cd "$(dirname "$0")/.." && pwd)}

[ -f "$SRC" ] || { echo "找不到 $SRC" >&2; exit 1; }
[ -f "$BASE/scripts/redmi2-charge-limit" ] || { echo "资料目录不完整：$BASE" >&2; exit 1; }

rm -f "$DST"
cp --reflink=auto "$SRC" "$DST"

WORK=$(mktemp -d)          # 解包出来的固件
STAGE=$(mktemp -d)         # 要写进镜像的零散文件
trap 'rm -rf "$WORK" "$STAGE"' EXIT

# --- 1. Android sparse -> ext4（官方包是 sparse；已是 ext4 则跳过） ---
python3 - "$DST" <<'PY'
import os, struct, sys
p = sys.argv[1]
with open(p, 'rb') as f:
    hdr = f.read(28)
    magic, = struct.unpack('<I', hdr[:4])
    if magic != 0xED26FF3A:
        print('已是 ext4，跳过 sparse 还原')
        raise SystemExit(0)
    _mj, _mn, _hsz, _csz, blksz, total, chunks, _csum = struct.unpack('<HHHHIIII', hdr[4:28])
    with open(p + '.raw', 'wb') as raw:
        for _ in range(chunks):
            t, _res, n, _tsz = struct.unpack('<HHII', f.read(12))
            if t == 0xCAC1:            # raw：直接跟数据
                raw.write(f.read(n * blksz))
            elif t == 0xCAC2:          # fill：先有 4 字节填充值
                fill = f.read(4)
                raw.write(fill * (n * blksz // 4))
            elif t == 0xCAC3:          # don't care：全零
                raw.write(bytes(n * blksz))
            elif t == 0xCAC4:          # CRC32：4 字节校验 + 全零块
                f.read(4)
                raw.write(bytes(n * blksz))
            else:
                raise SystemExit('未知 sparse 块类型 0x%x' % t)
        raw.truncate(total * blksz)
os.replace(p + '.raw', p)
print('sparse -> ext4 完成')
PY

# --- 2. debugfs 辅助函数 ---
DBG() { debugfs -w -R "$1" "$DST" >/dev/null 2>&1 || true; }
mkdir_p() {
	local d=$1 part cur=""
	local -a parts
	IFS=/ read -ra parts <<< "$d"
	for part in "${parts[@]}"; do
		[ -z "$part" ] && continue
		cur="$cur/$part"
		DBG "mkdir $cur"
	done
}

# 关键：镜像里 /lib 是指向 usr/lib 的符号链接，debugfs 不跟随软链也不会自动建目录，
# 所以固件必须写到 /usr/lib/firmware（内核 firmware_class 走 /lib/firmware 时会经软链解析）。
write_file() {
	local src=$1 dst=$2 mode=${3:-0100644}
	mkdir_p "$(dirname "$dst")"
	DBG "rm $dst"
	debugfs -w -R "write $src $dst" "$DST" >/dev/null
	DBG "sif $dst mode $mode"
	DBG "sif $dst uid 0"
	DBG "sif $dst gid 0"
}

link_unit() {	# $1=单元文件名 $2=wants 目录
	mkdir_p "$2"
	DBG "rm $2/$1"
	DBG "symlink $2/$1 /etc/systemd/system/$1"
}

# --- 3. 限充工具与 systemd 单元 ---
write_file "$BASE/scripts/redmi2-charge-limit"       /usr/local/sbin/redmi2-charge-limit 0100755
write_file "$BASE/scripts/redmi2-install-docker.sh"  /usr/local/sbin/redmi2-install-docker 0100755
write_file "$BASE/files/redmi2-charge-limit.service" /etc/systemd/system/redmi2-charge-limit.service
write_file "$BASE/files/redmi2-charge-limit.timer"   /etc/systemd/system/redmi2-charge-limit.timer
link_unit redmi2-charge-limit.service /etc/systemd/system/multi-user.target.wants
link_unit redmi2-charge-limit.timer   /etc/systemd/system/timers.target.wants

# --- 4. 开机加载所需模块与转发 ---
printf '%s\n' i2c-dev smb1360 > "$STAGE/modules-charge.conf"
printf '%s\n' overlay br_netfilter nf_tables veth bridge > "$STAGE/modules-docker.conf"
write_file "$STAGE/modules-charge.conf" /etc/modules-load.d/redmi2-charge.conf
write_file "$STAGE/modules-docker.conf" /etc/modules-load.d/redmi2-docker.conf
printf '%s\n' 'net.ipv4.ip_forward = 1' > "$STAGE/sysctl-docker.conf"
write_file "$STAGE/sysctl-docker.conf"  /etc/sysctl.d/90-redmi2-docker.conf

# --- 5. WiFi / 基带 / GPU / venus 固件（可选） ---
if [ -f "$BASE/fw/msm8916-firmware.tar.gz" ]; then
	tar xzf "$BASE/fw/msm8916-firmware.tar.gz" -C "$WORK"
	# 包内形态：./wcnss.*  ./wlan/prima/WCNSS_qcom_wlan_nv.bin
	#           ./qcom/apq8016/modem.*  ./qcom/venus-1.8/*  ./qcom/a300_p*
	while IFS= read -r rel; do
		write_file "$WORK/$rel" "/usr/lib/firmware/$rel"
	done < <(cd "$WORK" && find . -type f | sed 's|^\./||')
	N=$(cd "$WORK" && find . -type f | wc -l)
	echo "固件已写入 /usr/lib/firmware（$N 个文件）"
	echo "  说明：镜像自带的 umeko-modem-firmware.service 会先检查"
	echo "        /lib/firmware/wcnss.mdt，经 /lib->usr/lib 软链已存在，因此自动跳过提取。"
else
	echo "未找到 fw/msm8916-firmware.tar.gz，跳过固件注入（WiFi/基带将不可用）"
fi

# --- 6. 修复 debugfs 写入后未同步的块/inode 位图 ---
# 不做这一步，手机会在 fsck 阶段报 filesystem errors，甚至拒绝挂载。
if command -v e2fsck >/dev/null; then
	e2fsck -fy "$DST" >/dev/null 2>&1 || true
	if e2fsck -fn "$DST" >/dev/null 2>&1; then
		echo "ext4 一致性检查通过"
	else
		echo "错误：e2fsck 复检失败" >&2
		exit 1
	fi
fi

echo "注入完成：$DST"
