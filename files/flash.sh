#!/bin/bash
# redmi2-flash — 红米 2 (wt88047) 刷 umeko Ubuntu 24.04 + 限充/优化/固件
#
# 这个包已经把以下内容预置进 rootfs.img，刷完即生效，无需联网：
#   · 限充（SMB1360，4.00V 浮充 + 80% 停充 + 45°C 高温保护）
#   · 低内存/eMMC 优化（zram、journald 内存化、noatime、watchdog、关无用定时器）
#   · 健康巡检（redmi2-health）、服务开关（redmi2-svc）、备份（redmi2-backup）
#   · WiFi/基带/GPU 固件（/usr/lib/firmware）
#   · 使用说明（redmi2-help）
#
# 分区布局（与原包 BUILD-INFO.txt 一致，extlinux 变体）：
#   boot     <- lk2nd-msm8916.img   仅第 1 阶段，从**原厂** fastboot 刷一次
#   system   <- bootfs.img          64MB ext2，含 /extlinux + Image.gz + dtbs
#   userdata <- rootfs.img          sparse ext4（会清空用户数据）
#
# 注意：第 2 阶段刷的是 system，不是 boot。boot 分区在 lk2nd 下已是引导链的
# 一部分，把 bootfs 刷进 boot 会直接刷错分区导致无法开机。
#
# 需要：fastboot（apt install android-tools-fastboot android-tools-adb）
# 用法：sudo bash flash.sh
#   只想刷 rootfs（比如重装系统，保留 lk2nd）：
#     sudo bash flash.sh --rootfs-only
set -euo pipefail
cd "$(dirname "$0")"

ROOTFS_ONLY=0
[ "${1:-}" = "--rootfs-only" ] && ROOTFS_ONLY=1

command -v fastboot >/dev/null || {
	echo "缺 fastboot：sudo apt install android-tools-fastboot android-tools-adb" >&2
	exit 1
}

need() { [ -f "$1" ] || { echo "缺文件：$1（请在解压出来的目录里运行本脚本）" >&2; exit 1; }; }

# --- 校验镜像完整性（有 SHA256SUMS 就核）---
if [ -f SHA256SUMS ] && command -v sha256sum >/dev/null; then
	echo "==> 校验镜像完整性"
	sha256sum -c SHA256SUMS || { echo "校验失败，镜像可能损坏，请重新解压" >&2; exit 1; }
fi

# lk2nd 的 fastboot 会额外发布 max-fetch-size 变量，原厂 fastboot 没有。
# 用这个判断当前是不是 lk2nd 模式 —— 刷错分区是这一步最容易犯的错。
is_lk2nd() {
	local out
	out=$(fastboot getvar max-fetch-size 2>&1 || true)
	case "$out" in
		*max-fetch-size*) return 0 ;;
	esac
	# 某些版本 getvar 会回 FAILED/unknown variable
	case "$out" in
		*"not found"*|*FAILED*|*unknown*) return 1 ;;
	esac
	return 1
}

wait_device() {
	local mode=$1 tries=${2:-60}
	echo "    等待设备（$mode）..." >&2
	for _ in $(seq "$tries"); do
		if fastboot devices 2>/dev/null | grep -qE 'fastboot'; then
			echo "    已连接：$(fastboot devices | head -1)" >&2
			return 0
		fi
		sleep 1
	done
	echo "    超时：没检测到 fastboot 设备。检查 USB 线/驱动/是否真的进了 fastboot。" >&2
	return 1
}

if [ "$ROOTFS_ONLY" -eq 0 ]; then
	# ===================== 第 1 阶段：原厂 fastboot =====================
	echo "===== 第 1 阶段：原厂 fastboot -> 刷 lk2nd 引导 ====="
	need lk2nd-msm8916.img
	echo "【操作】手机关机，按住【音量下 + 电源】直到出现 fastboot 画面，插 USB"
	echo "        按回车继续（Ctrl+C 取消）"
	read -r _
	wait_device "原厂 fastboot"
	fastboot flash boot lk2nd-msm8916.img
	echo
	echo "lk2nd 已刷入。现在重启手机，等它进入 lk2nd 界面。"
	fastboot reboot || true
	sleep 2
	echo
	echo "===== 第 2 阶段：lk2nd fastboot -> 刷 system + userdata ====="
	echo "【操作】手机重启后出现 lk2nd 画面，按住【音量下 + 电源】进入 lk2nd 的 fastboot"
	echo "        （此时 USB 会重新枚举，稍等几秒）"
	echo "        按回车继续"
	read -r _
	wait_device "lk2nd fastboot" 90
	if ! is_lk2nd; then
		echo >&2
		echo "================================================================" >&2
		echo "【危险】当前似乎不是 lk2nd 的 fastboot！" >&2
		echo "  下一行会把 bootfs.img 刷进 system 分区，如果 boot 分区还是原厂" >&2
		echo "  bootloader，说明第 1 阶段的 lk2nd 没刷进去或没进对模式。" >&2
		echo "" >&2
		echo "  请确认：手机重启后出现 lk2nd 画面（不是小米 logo），" >&2
		echo "          再按住【音量下+电源】进入 fastboot。" >&2
		echo "================================================================" >&2
		echo "仍要继续吗？输入 yes 继续，其它任意键退出：" >&2
		read -r ans
		[ "$ans" = "yes" ] || { echo "已中止。" >&2; exit 1; }
	fi
else
	echo "===== 只刷 rootfs（保留 lk2nd 与 bootfs）====="
	echo "【操作】手机进 fastboot（原厂或 lk2nd 均可），插 USB，按回车"
	read -r _
	wait_device "fastboot"
fi

# ===================== 刷写 =====================
need rootfs.img

if [ "$ROOTFS_ONLY" -eq 0 ]; then
	need bootfs.img
	echo "==> 刷 system（bootfs，64MB ext2）"
	fastboot flash system bootfs.img
fi

echo "==> 刷 userdata（rootfs，约 2GB）—— 会清空手机上的用户数据"
fastboot flash userdata rootfs.img

echo "==> 重启进系统"
fastboot reboot

echo
echo "===== 完成 ====="
echo "首次开机会扩分区 + 初始化，约 1~3 分钟（屏幕可能长时间黑着，正常）。"
echo
echo "登录方式（任选）:"
echo "  · USB 串口：插 USB 后出现的 ttyGS0 / COMx，115200 8N1，免密"
echo "  · USB 网卡：ssh umeko@192.168.100.1"
echo "  · 局域网：  ssh umeko@<WiFi IP>（配好 WiFi 后）"
echo "  · 浏览器：  http://<IP>:8888"
echo "  默认账号 umeko / 1234 —— 登录后第一件事：passwd"
echo
echo "登录后跑这一条，把初始化全做完（幂等，可重复跑）:"
echo "    redmi2-setup              # 交互式"
echo "    sudo redmi2-setup --yes   # 非交互全自动"
echo "    redmi2-setup check        # 只看状态不改"
echo
echo "它会依次做：改密码提示 → WiFi → 关 WiFi 省电 → 国内 NTP → 低内存优化"
echo "            → 装 Docker → 限充验证 → 健康巡检"
echo
echo "想手动逐项做（等价命令）:"
echo "  1) passwd                        改密码"
echo "  2) sudo nmtui                    配 WiFi"
echo "  3) sudo redmi2-net fix-wifi      关 WiFi 省电（长期在线必做）"
echo "  4) sudo redmi2-net ntp           配国内时间源（无 RTC 电池）"
echo "  5) sudo redmi2-optimize apply    应用低内存/eMMC 优化"
echo "  6) sudo MUDA=1 bash /usr/local/sbin/redmi2-install-docker"
echo "  7) sudo redmi2-charge-limit check   确认限充生效"
echo
echo "速查：redmi2-help"
