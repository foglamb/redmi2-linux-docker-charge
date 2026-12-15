#!/bin/bash
# redmi2-inject-image — 离线把限充/优化/健康巡检/文档/固件注入 umeko Ubuntu rootfs.img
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
#   scripts/redmi2-health
#   scripts/redmi2-optimize
#   scripts/redmi2-net
#   scripts/redmi2-svc
#   scripts/redmi2-backup
#   scripts/redmi2-help
#   scripts/redmi2-setup
#   files/redmi2-*.service  files/redmi2-*.timer  files/redmi2-README.md
#   fw/msm8916-firmware.tar.gz           （可选；没有则跳过固件）
set -euo pipefail

SRC=${1:?用法: $0 <原 rootfs.img> <输出 rootfs.img> [资料目录]}
DST=${2:?缺少输出文件}
BASE=${3:-$(cd "$(dirname "$0")/.." && pwd)}

[ -f "$SRC" ] || { echo "找不到 $SRC" >&2; exit 1; }
[ -f "$BASE/scripts/redmi2-charge-limit" ] || { echo "资料目录不完整：$BASE" >&2; exit 1; }
for f in redmi2-health redmi2-optimize redmi2-net redmi2-svc redmi2-backup; do
	[ -f "$BASE/scripts/$f" ] || { echo "缺脚本 $BASE/scripts/$f" >&2; exit 1; }
done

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

write_stdin() {	# $1=目标路径 $2=权限；内容从 stdin 读
	local dst=$1 mode=${2:-0100644} tmp
	tmp=$(mktemp)
	cat > "$tmp"
	write_file "$tmp" "$dst" "$mode"
	rm -f "$tmp"
}

link_unit() {	# $1=单元文件名 $2=wants 目录
	mkdir_p "$2"
	DBG "rm $2/$1"
	DBG "symlink $2/$1 /etc/systemd/system/$1"
}

# --- 3. 脚本：/usr/local/sbin 与 /usr/local/bin ---
echo "==> 脚本"
write_file "$BASE/scripts/redmi2-charge-limit"  /usr/local/sbin/redmi2-charge-limit 0100755
write_file "$BASE/scripts/redmi2-install-docker.sh" /usr/local/sbin/redmi2-install-docker 0100755
write_file "$BASE/scripts/redmi2-health"        /usr/local/bin/redmi2-health 0100755
write_file "$BASE/scripts/redmi2-optimize"      /usr/local/bin/redmi2-optimize 0100755
write_file "$BASE/scripts/redmi2-net"           /usr/local/bin/redmi2-net 0100755
write_file "$BASE/scripts/redmi2-svc"           /usr/local/bin/redmi2-svc 0100755
write_file "$BASE/scripts/redmi2-backup"        /usr/local/bin/redmi2-backup 0100755
write_file "$BASE/scripts/redmi2-help"          /usr/local/bin/redmi2-help 0100755
write_file "$BASE/scripts/redmi2-setup"         /usr/local/bin/redmi2-setup 0100755
echo "    9 个脚本已写入"

# --- 4. systemd 单元 ---
echo "==> systemd 单元"
for u in redmi2-charge-limit.service redmi2-charge-limit.timer \
         redmi2-health.service redmi2-health.timer \
         redmi2-optimize.service; do
	[ -f "$BASE/files/$u" ] || { echo "缺单元 file：$BASE/files/$u" >&2; exit 1; }
	write_file "$BASE/files/$u" "/etc/systemd/system/$u"
done

# 启用的单元（与官方镜像一致的 multi-user / timers wants 链接方式）
echo "==> 启用服务"
link_unit redmi2-charge-limit.service /etc/systemd/system/multi-user.target.wants
link_unit redmi2-charge-limit.timer   /etc/systemd/system/timers.target.wants
link_unit redmi2-health.timer         /etc/systemd/system/timers.target.wants
link_unit redmi2-optimize.service     /etc/systemd/system/multi-user.target.wants

# --- 5. 文档 ---
echo "==> 文档"
write_file "$BASE/files/redmi2-README.md" /usr/share/doc/redmi2/README.md

# --- 6. 开机加载所需模块、sysctl、模块黑名单（避免无关驱动） ---
echo "==> 模块与 sysctl"
printf '%s\n' i2c-dev smb1360 > "$STAGE/modules-charge.conf"
printf '%s\n' overlay br_netfilter nf_tables veth bridge > "$STAGE/modules-docker.conf"
printf '%s\n' zram > "$STAGE/modules-zram.conf"
write_file "$STAGE/modules-charge.conf" /etc/modules-load.d/redmi2-charge.conf
write_file "$STAGE/modules-docker.conf" /etc/modules-load.d/redmi2-docker.conf
write_file "$STAGE/modules-zram.conf"   /etc/modules-load.d/redmi2-zram.conf
printf '%s\n' 'net.ipv4.ip_forward = 1' > "$STAGE/sysctl-docker.conf"
write_file "$STAGE/sysctl-docker.conf"  /etc/sysctl.d/90-redmi2-docker.conf

# --- 7. WiFi / 基带 / GPU / venus 固件（可选） ---
if [ -f "$BASE/fw/msm8916-firmware.tar.gz" ]; then
	echo "==> 固件"
	tar xzf "$BASE/fw/msm8916-firmware.tar.gz" -C "$WORK"
	# 包内形态：./wcnss.*  ./wlan/prima/WCNSS_qcom_wlan_nv.bin
	#           ./qcom/apq8016/modem.*  ./qcom/venus-1.8/*  ./qcom/a300_p*
	while IFS= read -r rel; do
		write_file "$WORK/$rel" "/usr/lib/firmware/$rel"
	done < <(cd "$WORK" && find . -type f | sed 's|^\./||')
	N=$(cd "$WORK" && find . -type f | wc -l)
	echo "    $N 个固件文件已写入 /usr/lib/firmware"
	echo "    说明：镜像自带的 umeko-modem-firmware.service 会先检查"
	echo "          /lib/firmware/wcnss.mdt，经 /lib->usr/lib 软链已存在，因此自动跳过提取。"
else
	echo "未找到 fw/msm8916-firmware.tar.gz，跳过固件注入（WiFi/基带将不可用）"
fi

# --- 7.5 首次开机即生效的预置项（不必等 redmi2-optimize.service 跑完） ---
# 这些和 redmi2-optimize apply 生成的内容一致（幂等，重复写不会变）；
# 预置进镜像后，哪怕 optimize 没跑/失败，低内存和延寿保护也已经在了。
echo "==> 预置 zram / 看门狗 / 日志内存化"
write_stdin /usr/local/sbin/redmi2-zram-setup 0100755 <<'ZRAMSH'
#!/bin/sh
# redmi2-zram-setup — 建 zram 交换（幂等，重启后重建）
set -eu

Z=/dev/zram0
[ -e "$Z" ] || modprobe zram
# 已经是 swap 就别动
grep -q "^$Z " /proc/swaps 2>/dev/null && exit 0
[ -e /sys/block/zram0/disksize ] || exit 0

MEM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)
SIZE_MB=$((MEM_MB / 2))
[ "$SIZE_MB" -gt 1500 ] && SIZE_MB=1500
[ "$SIZE_MB" -lt 128 ] && SIZE_MB=128

# 内核 ZRAM 默认 zstd（CONFIG_ZRAM_DEF_COMP_ZSTD=y）；显式写一次更保险
echo zstd > /sys/block/zram0/comp_algorithm 2>/dev/null || true
echo "${SIZE_MB}M" > /sys/block/zram0/disksize
mkswap "$Z" >/dev/null
swapon -p 100 "$Z"
echo "zram: ${SIZE_MB}MB 已启用（zstd，优先级 100）"
ZRAMSH

write_stdin /etc/systemd/system/redmi2-zram.service <<'ZRAMUNIT'
[Unit]
Description=zram swap (Redmi 2 low-memory)
Documentation=man:zramctl(8)
DefaultDependencies=no
After=systemd-modules-load.service
Before=swap.target multi-user.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/redmi2-zram-setup

[Install]
WantedBy=swap.target
ZRAMUNIT
link_unit redmi2-zram.service /etc/systemd/system/swap.target.wants

write_stdin /etc/systemd/system.conf.d/10-watchdog.conf <<'WD'
# 红米 2：启用 PM8916 硬件看门狗，系统卡死时自动复位。
# 设备树有 qcom,pm8916-wdt，内核 CONFIG_PM8916_WATCHDOG=y 已内建；
# systemd 每 15 秒（超时一半）喂狗，喂不上则 30 秒后硬件复位。
[Manager]
RuntimeWatchdogSec=30s
RebootWatchdogSec=10min
WD

write_stdin /etc/systemd/journald.conf.d/90-redmi2.conf <<'JD'
# 红米 2 长期在线：日志放内存，减少 eMMC 写入。
# 代价：断电后本次启动的日志丢失。要保留就改成 Storage=persistent。
[Journal]
Storage=volatile
RuntimeMaxUse=64M
SystemMaxUse=64M
SystemMaxFileSize=8M
MaxRetentionSec=7day
ForwardToSyslog=no
JD

write_stdin /etc/sysctl.d/90-redmi2-memory.conf <<'SYS'
# 红米 2 低内存调优：有 zram 时 swappiness=100（内核推荐值）
vm.swappiness = 100
vm.vfs_cache_pressure = 100
# 脏页别攒太多再一次性写 eMMC
vm.dirty_writeback_centisecs = 1500
vm.dirty_expire_centisecs = 3000
vm.dirty_ratio = 10
vm.dirty_background_ratio = 5
SYS

# 关掉几个纯浪费的定时器/等待服务（链接删掉即可，单元还在，可随时 enable 回来）
echo "==> 停用无用定时任务"
for u in apt-daily.timer apt-daily-upgrade.timer motd-news.timer; do
	DBG "rm /etc/systemd/system/timers.target.wants/$u"
done
DBG "rm /etc/systemd/system/network-online.target.wants/NetworkManager-wait-online.service"
# 防止 socket/依赖激活：mask 掉 apt-daily 两个 service。
# systemd 的 mask = 在 /etc/systemd/system 下放一个指向 /dev/null 的**同名符号链接**。
# 注意 debugfs 的 symlink 语法是 `symlink <name> <target>`，两个都是路径。
# 如果之前误建了同名目录，先删掉（rmdir 对目录，rm 对文件）。
for u in apt-daily.service apt-daily-upgrade.service; do
	DBG "rm /etc/systemd/system/$u"
	DBG "rmdir /etc/systemd/system/$u"
	DBG "symlink /etc/systemd/system/$u /dev/null"
done

# --- 8. 修复 debugfs 写入后未同步的块/inode 位图 ---
# 不做这一步，手机会在 fsck 阶段报 filesystem errors，甚至拒绝挂载。
echo "==> 文件系统一致性检查"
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
