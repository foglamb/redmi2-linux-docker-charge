#!/bin/bash
# redmi2-pack — 从官方 umeko 包一键生成"预置全部优化"的可刷机包
#
# 做五件事：
#   1. 从 zip 里取出 bootfs.img / lk2nd / rootfs.img
#   2. 把脚本/单元/固件/文档注入 rootfs（redmi2-inject-image.sh）
#   3. 改 bootfs.img 里的 /extlinux/extlinux.conf：用 fdt 直接指定 wt88047 的 dtb
#      （官方默认是 fdtdir /dtbs，要靠 lk2nd 的 panel 匹配来选 dtb；一旦 lk2nd 从
#       上一级 bootloader 的 cmdline 读不到 mdss_mdp.panel=，匹配就会失败，extlinux
#       直接放弃启动并回落到 fastboot。改成 fdt 后不再依赖任何匹配。）
#   4. 把 raw ext4 转回 fastboot 需要的 sparse 格式
#   5. 组装目录 + 写入 flash.sh/README/SHA256SUMS，打成最终 tar.gz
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

echo "==> [1/5] 解包官方镜像"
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

echo "==> [2/5] 注入脚本/单元/固件/文档"
RAW="$WORK/rootfs-injected.img"
bash "$HERE/redmi2-inject-image.sh" "$SRC/rootfs.img" "$RAW" "$BASE"

echo "==> [3/5] 转 sparse（fastboot 需要）"
PKG="$OUT/redmi2-package"
rm -rf "$PKG"
mkdir -p "$PKG"
cp "$SRC/bootfs.img" "$PKG/"
cp "$SRC/lk2nd-msm8916.img" "$PKG/"
python3 "$HERE/img2simg.py" "$RAW" "$PKG/rootfs.img"

echo "==> [4/5] 改 bootfs 的 extlinux.conf（直接指定 wt88047 的 dtb）"
# 官方 extlinux.conf 用 `fdtdir /dtbs`：lk2nd 要自己从面板名挑 dtb，而面板名来自
# 上一级 bootloader 的 cmdline (mdss_mdp.panel=...)。红米2 原厂 aboot 走 extlinux
# 时不提供这个参数 → lk2nd 匹配不到面板 → "The dtb-files for this device is not set"
# → 不启动，直接回落 fastboot（屏幕无菜单 = 看起来绿屏/黑屏）。
# 改成 `fdt <具体 dtb>`：expand_conf() 走 else 分支，完全绕开 dtb-files 匹配。
# 细节见仓库 README.md 的「刷机后绿屏 / 进不去系统」一节，以及包内 README 第十一章。
BOOTFS="$PKG/bootfs.img"
NEWCONF="$WORK/extlinux.conf"
cat > "$NEWCONF" <<'CONF'
timeout 1
menu title umeko Linux (wt88047)
default umeko

label umeko
    linux /Image.gz
    fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb
    initrd /initrd.img
    append earlycon console=ttyMSM0,115200 console=tty0 root=UUID=93afcbbe-875f-49b0-83da-ee8193f20ca5 rw rootwait
CONF

# 记下原始 UUID/features，改完要确认没被破坏
: > "$WORK/fs-before.txt"
dumpe2fs -h "$BOOTFS" 2>/dev/null | grep -E '^(Filesystem UUID|Filesystem features|Filesystem volume name)' > "$WORK/fs-before.txt" || true

debugfs -w -R 'rm /extlinux/extlinux.conf' "$BOOTFS" >/dev/null 2>&1 || true
debugfs -w -R "write $NEWCONF /extlinux/extlinux.conf" "$BOOTFS" >/dev/null 2>&1 || {
	echo "写 extlinux.conf 失败（bootfs.img 不是 ext2？）" >&2
	exit 1
}
debugfs -w -R 'sif /extlinux/extlinux.conf mode 0100644' "$BOOTFS" >/dev/null 2>&1 || true
e2fsck -fy "$BOOTFS" >/dev/null 2>&1 || true
e2fsck -fn "$BOOTFS" > "$WORK/e2fsck.log" 2>&1 || {
	echo "bootfs.img 改完后 e2fsck 不干净：" >&2
	cat "$WORK/e2fsck.log" >&2
	exit 1
}

# 断言：extlinux.conf 已是 fdt 形式，且没有误留 fdtdir；文件系统元数据没变
debugfs -R 'cat /extlinux/extlinux.conf' "$BOOTFS" 2>/dev/null > "$WORK/conf.readback"
grep -q 'fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb' "$WORK/conf.readback" || {
	echo "断言失败：extlinux.conf 里没有期望的 fdt 行" >&2
	cat "$WORK/conf.readback" >&2
	exit 1
}
if grep -q '^[[:space:]]*fdtdir' "$WORK/conf.readback"; then
	echo "断言失败：extlinux.conf 里还残留 fdtdir（会让 lk2nd 又走 dtb-files 匹配）" >&2
	cat "$WORK/conf.readback" >&2
	exit 1
fi
dumpe2fs -h "$BOOTFS" 2>/dev/null | grep -E '^(Filesystem UUID|Filesystem features|Filesystem volume name)' > "$WORK/fs-after.txt" || true
if ! diff -u "$WORK/fs-before.txt" "$WORK/fs-after.txt" >/dev/null; then
	echo "警告：bootfs 的 UUID/features 改了（一般不应发生）：" >&2
	diff -u "$WORK/fs-before.txt" "$WORK/fs-after.txt" >&2 || true
fi
grep -q '7e8e201c-5797-40b1-b8fb-cab6eb96226c' "$WORK/fs-after.txt" || {
	echo "断言失败：bootfs UUID 丢了（rootfs 的 /etc/fstab 挂 /boot 会失败）" >&2
	cat "$WORK/fs-after.txt" >&2
	exit 1
}
echo "    extlinux.conf 已改为 fdt 方式（dtb: msm8916-wingtech-wt88047.dtb）"
echo "    bootfs e2fsck 干净，UUID 7e8e201c-... 未变"

# 保留原始构建信息（追溯用）
[ -f "$SRC/BUILD-INFO.txt" ] && cp "$SRC/BUILD-INFO.txt" "$PKG/BUILD-INFO-orig.txt"

echo "==> [5/5] 组装并打包"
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
  system   <- bootfs.img          64MB ext2，/extlinux/extlinux.conf 已改为 fdt 直接指定
                                  /dtbs/qcom/msm8916-wingtech-wt88047.dtb
  userdata <- rootfs.img          sparse ext4

本包仅支持红米 2 (wt88047)。官方原包里的 vivo Y23L 不再适用：bootfs 里只保留
wt88047 的 dtb 引用，vivo 机器刷了本包会起不来。

预置内容：
  · 限充 redmi2-charge-limit（4.00V 浮充 + 80% 停充 + 45°C 高温保护）
  · 优化 redmi2-optimize（zram/journald/noatime/watchdog/trim/docker-limit）
  · 巡检 redmi2-health、备份 redmi2-backup、网络 redmi2-net、服务 redmi2-svc
  · 固件 /usr/lib/firmware（43 个文件）
  · 文档 /usr/share/doc/redmi2/README.md

刷机（v2.3）：同一个 fastboot 会话一次刷完，不用中途重启进 lk2nd 的 fastboot
  fastboot flash boot     lk2nd-msm8916.img
  fastboot flash system   bootfs.img
  fastboot flash userdata rootfs.img
  fastboot reboot
若手机已在 lk2nd 的 fastboot 里，跳过 flash boot（会写到 512K 偏移把引导写坏）；
脚本会自动判断。屏幕不能当判据：lk2nd 在红米 2 上不画菜单/文字，绿/白/黑屏都正常，
用 fastboot getvar max-fetch-size（带值=lk2nd，FAILED=原厂）判断模式。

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
