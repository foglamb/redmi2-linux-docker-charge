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
# 分区布局（extlinux 变体）：
#   boot     <- lk2nd-msm8916.img   二级引导
#   system   <- bootfs.img          64MB ext2，含 /extlinux + Image.gz + dtbs
#   userdata <- rootfs.img          sparse ext4（会清空用户数据）
#
# 注意：bootfs.img 刷的是 system，不是 boot。boot 分区在 lk2nd 之下属于引导链，
# 把 64MB 的 ext2 写进去会直接开不了机。
#
# v2.3 的流程改动（很重要）：
#   v2.2 要求"先原厂 fastboot 刷 boot，再重启按住音量下进 lk2nd 的 fastboot 刷剩下两个"。
#   这一步在红米 2 上很难做对 —— lk2nd 不打菜单/文字，屏幕全绿全黑都正常，
#   用户只能盲按；而且 lk2nd 一旦起不来，第二阶段就永远 waiting for device。
#   其实 bootloader 已解锁，**同一个原厂 fastboot 会话里三个分区都能刷**，
#   所以 v2.3 直接一次刷完，不再要求进 lk2nd 的 fastboot。
#
#   如果手机当前已经是 lk2nd 的 fastboot（比如用户自己进了），脚本会自动跳过 boot
#   —— 因为 lk2nd 把 boot 分区拆成了 `lk2nd`(0~512K) 和 `boot`(512K 起)，
#   在 lk2nd 下执行 `fastboot flash boot` 会写到 512K 偏移，等于把引导写坏。
#
# 需要：fastboot（apt install android-tools-fastboot android-tools-adb）
# 用法：sudo bash flash.sh
#   只想刷 rootfs（重装系统 / 保留 lk2nd 与 bootfs）：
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

# 判断当前是不是 lk2nd 的 fastboot。
#
# lk2nd 会额外发布 max-fetch-size 这个变量，原厂 aboot 没有。但**不能**只看
# 输出里有没有 "max-fetch-size" 这个字符串：原厂 fastboot 对未知变量打印的是
#     getvar:max-fetch-size FAILED (remote: 'unknown variable')
# 里面同样含 "max-fetch-size" —— v2.1/v2.2 就是这么误判成 lk2nd 的。
# 只有成功取到值才会打印 "max-fetch-size: <值>"，所以必须连值一起匹配。
is_lk2nd() {
	local out
	out=$(fastboot getvar max-fetch-size 2>&1 || true)
	case "$out" in
		*"max-fetch-size: 0x"*|*"max-fetch-size: "[0-9]*) return 0 ;;
		*"max-fetch-size: "*) return 0 ;;
	esac
	return 1
}

wait_device() {
	local mode=$1 tries=${2:-60}
	echo "    等待设备（$mode）..." >&2
	for _ in $(seq "$tries"); do
		if fastboot devices 2>/dev/null | grep -qE 'fastboot'; then
			echo "    已连接：$(fastboot devices 2>/dev/null | head -1)" >&2
			return 0
		fi
		sleep 1
	done
	cat >&2 <<'HINT'
    超时：没有检测到 fastboot 设备。按顺序排查：
      1) USB 线必须是**数据线**（很多充电线只有供电，只能充电不能传数据）
      2) 换一个 USB 口，优先主板后的 USB 2.0 口，别用扩展坞
      3) Windows：装 Google USB Driver 或给 zadig（设备管理器里给
         "Android Bootloader Interface" / VID 18d1 PID D00D 装驱动）
      4) Linux：`lsusb` 应能看到 18d1:d00d；看不到就是没进模式
      5) 关机后重新按【音量下 + 电源】不放再插线（见 README §2）
HINT
	return 1
}

echo "==> 等待手机进入 fastboot"
cat <<'NOTE'
【操作】手机关机，按住【音量下 + 电源】不放，插上 USB 数据线，
        等电脑识别到设备后松手（屏幕出现 fastboot 字样或全黑都算成功）。

【屏幕不能当判据】lk2nd 在红米 2 上不会画出菜单、logo 或任何文字，
        进了 lk2nd 之后屏幕是绿的、白的、黑的、花的都正常。
        判断模式只看：fastboot getvar max-fetch-size
          输出 max-fetch-size: 0x...（带值） = 已在 lk2nd 的 fastboot
          输出 getvar:max-fetch-size FAILED = 还在原厂 fastboot
NOTE
read -r _
wait_device "fastboot" || exit 1

MODE=stock
if is_lk2nd; then
	MODE=lk2nd
fi
echo "    当前模式：$MODE fastboot"

if [ "$ROOTFS_ONLY" -eq 0 ]; then
	if [ "$MODE" = lk2nd ]; then
		# lk2nd 下 boot 分区被拆成 lk2nd(0~512K) + boot(512K 起)，
		# 此时 `fastboot flash boot` 会写到 512K 偏移，把引导写坏。
		# 已经在 lk2nd 说明 boot 里就是 lk2nd，不用再刷。
		echo "==> 已在 lk2nd 的 fastboot：跳过 boot，只刷 system + userdata"
	else
		need lk2nd-msm8916.img
		echo "==> 刷 boot（lk2nd 二级引导）"
		if ! fastboot flash boot lk2nd-msm8916.img; then
			echo "    普通 flash 失败，改用 flash:raw 重试..."
			fastboot flash:raw boot lk2nd-msm8916.img
		fi
	fi

	need bootfs.img
	echo "==> 刷 system（bootfs，64MB ext2，extlinux + 内核 + dtb）"
	if ! fastboot flash system bootfs.img; then
		echo >&2
		echo "【失败】刷 system 被拒绝。常见原因只有两类：" >&2
		echo "  1) bootloader 没解锁（这种情况连 boot 也刷不进去）；" >&2
		echo "  2) 你进的是 lk2nd 的 fastboot，但它又不认 system —— " >&2
		echo "     请重启，开机瞬间只按【音量下】进 lk2nd 再跑本脚本。" >&2
		echo "     实在不行见包内 README 第十一章。" >&2
		exit 1
	fi
fi

need rootfs.img
echo "==> 刷 userdata（rootfs，约 2GB）—— 会清空手机上的用户数据"
fastboot flash userdata rootfs.img

echo "==> 重启进系统"
fastboot reboot

echo
echo "===== 完成 ====="
echo "首次开机会扩分区 + 初始化，约 1~3 分钟（屏幕可能长时间黑着，正常）。"
echo "如果超过 5 分钟屏幕仍完全不亮、也没法 SSH：不代表系统没起来 —— 可能是面板"
echo "驱动没匹配上（红米 2 有 5 种屏，主线内核驱动不覆盖全部）。用 USB 串口"
echo "（ttyGS0 / COMx，115200 8N1）或 ssh 确认系统在跑；排查见 README"
echo "第十一章「重新刷机 / 救砖」里的「刷机后绿屏 / 进不去系统」。"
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
