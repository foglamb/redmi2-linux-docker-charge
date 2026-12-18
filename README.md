# 红米 2 跑 Docker + 长期插电防鼓包

面向：**小米红米 2（wt88047 / wt86047，MSM8916）**，只要 Linux，用来跑 Docker 等常驻服务，
并且要长期插电而电池不鼓包。

系统选择结论和依据在文末；这一页先给可直接执行的路径。

---

## 0. 一句话结论

用 **`pysn2012/umeko-Linux-phones` v2.0 的 Ubuntu 24.04 arm64** 包（主线 6.12.1 内核、lk2nd 23.1）。
内核已带 Docker 需要的 cgroup/namespace/netfilter/overlayfs/veth/bridge 模块，但**公开包缺 WiFi 固件**、
**充电电压默认 4.35V 且没有可调接口** —— 这两个坑必须刷机前处理，本目录给了离线注入脚本。

| 需求 | 处理方式 |
| --- | --- |
| Docker 能跑 | 镜像自带 overlay/veth/bridge/nf_tables/xt_* 模块，装 docker-ce 即可 |
| 内存只有 1~2GB | zram（≈50% 内存，zstd）+ journald 内存化 + 关无用定时器 + dockerd 自身限内存 |
| 长期插电不鼓包 | SMB1360 浮充压到 4.00V + 80% 停充/75% 恢复 + **45°C 高温强制停充** + 硬件看门狗 |
| WiFi 可用 | 离线注入 wcnss/prima 固件到 `/usr/lib/firmware`（原包自动提取在 wt88047 上失效） |
| 长期无人值守 | PM8916 硬件看门狗（卡死 30 秒自动复位）+ 健康巡检 timer + 一键备份/回滚 |

**这个包直接刷**（已把上述全部预置进 rootfs，刷完即生效、无需联网）：

```bash
# 从 GitHub Release 下载（142MB；代码仓不放二进制）
https://github.com/foglamb/redmi2-linux-docker-charge/releases
tar xzf redmi2-wt88047-ubuntu2404-pkg.tar.gz && cd redmi2-package
sudo bash flash.sh          # Windows: flash.bat
```

刷完登录后**一条命令**做完初始化（幂等，可重复跑）：

```bash
redmi2-setup                # 交互式，逐项确认
sudo redmi2-setup --yes     # 非交互全自动
redmi2-setup check          # 只看状态，不改
```

想手动做等价于：`passwd` → `sudo nmtui` → `sudo redmi2-net fix-wifi` →
`sudo redmi2-net ntp` → `sudo redmi2-optimize apply` → 装 Docker → `sudo redmi2-charge-limit check`。

---

## 1. 为什么是这个包

不是拍脑袋选的。逐条核过：

| 项目 | 内核 / 发行版 | 是否可下 | 是否适合长期跑服务 |
| --- | --- | --- | --- |
| **pysn2012/umeko-Linux-phones v2.0** | Ubuntu 24.04 arm64，主线 **6.12.1**，lk2nd 23.1 | ✅ 119MB，SHA256 已核对 | ✅ 最小系统、SSH、无图形负担、最新内核 |
| wu17481748/Redmi-2--mobian12 | Debian 12 + 6.2 | ✅ 1.19GB | ⚠️ 带 Phosh 图形；无声音、摄像头坏、限频 1GHz |
| Project-DragonPi/mobian-wt88047 | Debian 11 + 5.14-rc4 | ✅ 1.0/1.1GB | ⚠️ 2021 年的旧内核；OTG 坏、升级易挂 |
| setville/klipbian-klipperOS v0.1.2 | Debian trixie + 6.9 | ✅ 2.06GB（解压 6.8GB） | ⚠️ 为 3D 打印机定制，存储占用大 |
| umeiko/KlipperPhonesLinux | Ubuntu 20.04 | ✅ 1.03GB | ⚠️ 需要先刷 Android 5.0 底包，链路重 |
| postmarketOS | — | ❌ 设备已 archived，无预构建镜像 | — |
| Ubuntu Touch | — | ❌ 设备页 404 | — |

红米 2 的 eMMC 只有 8/16GB，rootfs 刷进 userdata 后由 `autoresize.service` 开机 `resize2fs` 扩满，
所以 16GB 版本能用的空间约 12GB，装 Docker 镜像要省着用（见 §4）。

---

## 2. 刷机（一次性做完）

分区布局是 **extlinux 变体**，三个分区各有用途，**别搞混**：

**v2.3 起一次刷完，不用中途重启进 lk2nd。** bootloader 已解锁的情况下，
三个分区在**同一个 fastboot 会话**里都能刷。v2.2 的"先刷 boot → 重启按音量下进
lk2nd → 再刷 system/userdata"被证明做不到：lk2nd 在这个机型上不画菜单/文字，
屏幕全绿全黑都正常，用户只能盲按；lk2nd 起不来时第二阶段永远 `waiting for device`。

| 顺序 | 命令 | 写进哪个分区 | 说明 |
| --- | --- | --- | --- |
| ① | `fastboot flash boot lk2nd-msm8916.img` | `boot` | 二级引导 lk2nd |
| ② | `fastboot flash system bootfs.img` | `system` | 64MB ext2：extlinux + Image.gz + dtbs |
| ③ | `fastboot flash userdata rootfs.img` | `userdata` | sparse ext4，**清空用户数据** |

> ⚠️ **`bootfs.img` 是刷到 `system`，不是 `boot`。** `boot` 分区在 lk2nd 之下属于
> 引导链，把 64MB 的 ext2 写进去会直接开不了机。
>
> ⚠️ **如果手机已经在 lk2nd 的 fastboot 里，不要执行 `flash boot`。** lk2nd 把 `boot`
> 分成了 `lk2nd`（0~512K，它自己）和 `boot`（512K 起）两个虚拟分区，在 lk2nd 下
> `fastboot flash boot` 会写到 **512K 偏移**，等于把引导写坏。包里的 `flash.sh` /
> `flash.bat` 会自动认模式并跳过 boot。

> ⚠️ **屏幕不能当判据。** lk2nd 在红米 2 上**不会**画出菜单、logo 或任何文字；
> 进了 lk2nd 之后屏幕是绿的、白的、黑的、花的都正常（v2.2 就是有人按"看到 lk2nd
> 画面再按键"去操作，结果一直等不到）。**只看命令有没有返回：**
>
> ```bash
> fastboot getvar max-fetch-size
> ```
>
> 输出 `max-fetch-size: 0x10000000` 这种**带值**的行 = 已经在 lk2nd 的 fastboot 里；
> 输出 `getvar:max-fetch-size FAILED (remote: ...)` = 还在**原厂** fastboot。
> 只要手机连着、`fastboot devices` 能看到设备，在哪个模式用上面这一条就能分出来。
> （注意不能只搜 `max-fetch-size` 这个字符串——`FAILED` 报错里也有它，
> v2.1/v2.2 的脚本就是这么误判的，见 §8。）

**手机端建议直接跑包里的脚本**（自动校验 SHA256、等设备、认模式、跳过 boot）：

```bash
# Linux / macOS
sudo bash flash.sh

# 只想换 rootfs（保留 lk2nd 和 bootfs，比如重装系统）
sudo bash flash.sh --rootfs-only
```

```bat
:: Windows（双击或 cmd 里运行）
flash.bat
```

**自己手动敲**（等价）：

```bash
# 1) 关机，按住【音量下 + 电源】不放，插 USB，进 fastboot
fastboot devices

# 2) 确认模式（可选，但强烈建议：决定要不要刷 boot）
fastboot getvar max-fetch-size    # 带值的输出 = lk2nd；FAILED = 原厂

# 3) 原厂 fastboot 里，三个分区一次刷完
fastboot flash boot     lk2nd-msm8916.img
fastboot flash system   bootfs.img
fastboot flash userdata rootfs.img
fastboot reboot
```

如果第 2 步显示已经在 lk2nd 里，就跳过 `flash boot` 那一行，只刷 system 和 userdata。

登录：`umeko` / `1234`。最快的入口是 USB 线接电脑后出现的串口（ttyGS0，免密 shell），
或 USB 网卡 `192.168.100.1` 走 SSH。

镜像 SHA256（原始 v2.0 包，注入前的基线）：

```
0d63d0cb26c843426d99d679bbe45e612892f47bfe771e77eb8b54e3fea853cc
```

> 刷之前确认手机电量 >50%，USB 线是**数据线**（很多充电线只有供电）。
> 刷 `userdata` 会清空手机上的一切数据（包括原来的 Android）。

---

## 2·5. 刷机后绿屏 / 进不去系统（v2.3 修的就是这个）

### 先看结论：只要系统起来了，屏幕坏不算失败

红米 2 有 **5 种不同的屏**（夏普 r69431 / 友达 nt35521 / 京东方 nt35521s /
欧菲光 nt35521 / 群创 r61308 / 台湾触控 otm1285a …… 具体是哪块看批次）。
主线内核 6.12 的面板驱动只覆盖了其中一部分，而 lk2nd 的 cont-splash 构建里
**没有**把 lk2nd 自带的 cont-splash 能力用起来（见下面原因链），因此：

- **内屏黑屏/绿屏/白屏，不一定是系统没起来**，很可能只是面板驱动没匹配上；
- 判断"系统在不在跑"的正确方式：**看 USB**。

| 判定方式 | 怎么看 | 含义 |
| --- | --- | --- |
| USB 串口 | 插 USB 后出现 `ttyGS0`（Windows 是 COMx），115200 8N1，**免密** | 系统已起来，可以敲命令 |
| USB 网卡 | `ssh umeko@192.168.100.1`（密码 `1234`） | 系统已起来，SSH 可用 |
| 屏幕上 `tty1` 登录提示 | 内屏能显示时才会出现 | 面板驱动匹配上了 |
| 屏幕上什么都没有、也没法 SSH | —— | 系统没起来 / 没刷好 |

所以整套流程的验收标准是：**能 SSH 或串口登录 = 成功**。屏幕能不能亮是另一码事。

### 原因链（都对着 lk2nd 23.1 源码核过）

1. lk2nd 的构建配置是 `LK2ND_DISPLAY ?= cont-splash`（`lk2nd/project/lk2nd.mk:3`），
   cont-splash 版本**不编译面板识别代码**；面板名字只能来自上一级 bootloader 的
   cmdline `mdss_mdp.panel=...`（`lk2nd/device/2nd/parse-cmdline.c`，要求
   `0:<intf>:<ctrl>:<name>` 格式）。
2. 红米 2 的原厂 aboot 走 extlinux 这条路时**没有**给这个参数 → `lk2nd_dev.panel.name`
   为 NULL → 设备节点 `wingtech-wt88047` 的 `lk2nd,match-panel` 匹配失败
   （`lk2nd/device/2nd/match.c:39` 里 `!panel_name` 直接 return false）→
   `lk2nd_dev.dtbfiles = NULL`。
3. 官方 `extlinux.conf` 用的是 `fdtdir /dtbs`，需要 lk2nd 自己按面板挑 dtb；
   `dtbfiles` 为 NULL 时 `expand_conf()`（`lk2nd/boot/extlinux.c:394`）打印
   `The dtb-files for this device is not set` 并返回 false → extlinux 不启动。
4. `lk2nd_boot()` 接着回落 `boot_linux_from_mmc()`，而 `boot` 分区里现在放的是
   lk2nd 自己的 `ANDROID!` 镜像（cmdline 就是 `lk2nd`）→ 把 bootloader 当内核跳转
   → 卡死。这就是用户看到的 **绿屏 + 电脑端 `waiting for device`**（第二阶段永远等不到）。

### v2.3 的修法

把 bootfs 里的 `/extlinux/extlinux.conf` 从 `fdtdir /dtbs` 改成显式指定 dtb：

```
    fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb
```

`expand_conf()` 走 `fdt` 分支（`label->dtb = normalize_path(...)`），**完全绕开
dtb-files / 面板匹配**。这一步由 `scripts/redmi2-pack.sh` 在打包时自动完成，
并且会断言"结果里没有残留 `fdtdir`""bootfs 的 UUID 没变"。

副作用（已知、必须说清）：`lk2nd_panel_dt_update()` 因为 `panel->compatible` 为 NULL
直接返回 0，dtb 里面板 compatible 仍是占位值 `wingtech,wt88047-panel`，内核没有
这个 compatible 的驱动（`modules.alias` 里只有 `wingtech,auo-nt35521` 等 11 个具体
型号，没有通用的 `wingtech,wt88047-panel`）。所以**内屏可能不亮**，但系统本身能启动，
串口 / SSH / USB 网卡都能用。要内屏也亮，需要知道具体是哪种屏、再给内核补对应驱动
（后续版本，见 §6）。

### 卡住了怎么办：逐步排查

**第 0 步：确认电脑能看到设备**

```bash
fastboot devices
```

看不到 → 换 USB 口/换数据线；Windows 装 Google USB Driver 或 zadig（设备名
`Android Bootloader Interface`，VID `18d1` / PID `D00D`）；Linux 看 `lsusb` 有没有
`18d1:d00d`。**看不到设备时，后面所有判断都无从谈起。**

**第 1 步：看到设备后，先判模式**

```bash
fastboot getvar max-fetch-size
```

- 输出 `max-fetch-size: 0x...`（**带值**）→ 已经在 **lk2nd** 的 fastboot；
  此时**不要**执行 `fastboot flash boot`（见 §2 的 512K 偏移说明），刷 system/userdata 就行。
- 输出 `getvar:max-fetch-size FAILED (...)` → 还在**原厂** fastboot，三个分区都可以刷。

**第 2 步：把 v2.3 的 bootfs 重新刷进去**

v2.2 及更早的 bootfs 里的 extlinux.conf 还是 `fdtdir /dtbs`，**必须换成 v2.3 的**：

```bash
fastboot flash system bootfs.img      # v2.3 包里的（内已改 fdt）
fastboot flash userdata rootfs.img
fastboot reboot
```

**第 3 步：进恢复模式 / 抓日志（机器还能进 fastboot 时）**

lk2nd 的 fastboot 自带一堆诊断命令（`lk2nd/fastboot/*`）：

```bash
fastboot oem log                  # 把 lk2nd 的 32KB 日志吐到一个 staging 文件
fastboot get_staged lk2nd-log.txt # 取回来（看里面有没有 "Failed to find matching lk2nd device node"
                                  #   或 "The dtb-files for this device is not set"）
fastboot oem parsed-cmdline       # 上一级 bootloader 给的 cmdline（看有没有 mdss_mdp.panel=）
fastboot oem parsed-tags          # 上一级 bootloader 给的 atags/dtb
fastboot oem dtb                  # 当前设备树
fastboot oem hash                 # 当前镜像 hash
fastboot oem reboot-edl            # 进 EDL（9008）模式，最深的一层救砖手段
```

日志里如果出现 `The dtb-files for this device is not set`，说明你刷的 bootfs 还是
旧的（`fdtdir` 版本）；出现 `Failed to find matching lk2nd device node` 说明 lk2nd
没拿到面板名（这是 cont-splash 构建的正常现象，不影响 v2.3 的 fdt 启动路径）。

**第 4 步：完全没响应（连 fastboot 都进不去）**

1. 关机（长按电源 10 秒以上）；
2. **只按【音量下】** 不放，再按一下电源开机 —— 不要同时按住两个键（同时按会进
   `dload`/EDL 模式）；
3. 一直按住音量下，等电脑识别到设备。

如果这还是不行，用原厂 fastboot 兜底：红米 2 的原厂 aboot 一直在（lk2nd 不覆盖它），
`fastboot flash boot lk2nd-msm8916.img` 重刷引导，或者刷回原厂 ROM。

**第 5 步：进不了 fastboot 但系统可能起来了**

等 1~3 分钟（首次开机会 `autoresize.service` 扩分区），然后：

```bash
ssh umeko@192.168.100.1          # USB 网卡
# 或插 USB 看串口设备：Linux /dev/ttyGS0，Windows 设备管理器里的 COMx，115200 8N1 免密
```

能登录 → 系统是好的，只是内屏没驱动；跑 `redmi2-setup`，然后：

```bash
sudo systemctl reboot bootloader   # 从系统里直接重启进 lk2nd 的 fastboot
```

### 面板支持现状（诚实说明）

- lk2nd 23.1 的 wt88047 设备节点列出 7 个面板子节点（`msm8916-qrd-7+12.dts`）：
  `sharp-r69431` / `auo-nt35521` / `boe-nt35521s` / `ofilm-nt35521` / `auo-r61308` /
  `ebbg-otm1285a`，以及一条 `otm1285a` 被注释为"不支持"。
- 主线内核 6.12 的 rootfs 里有 11 个 `panel-wingtech-*.ko.zst`，但**没有**
  `wingtech,wt88047-panel` 的驱动，也没有 `wingtech,ofilm-nt35521`。
- 想知道自己机器是哪块屏：Android 里 `dmesg | grep -i panel`，或看 `/proc/device-tree`
  的 lk2nd/mdss 命令；知道之后可以去
  <https://github.com/msm8916-mainline/linux/pulls> 找对应驱动补丁。

---

## 3. 自己从官方包生成（或改完重新打包）

**最省事**：直接用仓库 `out/redmi2-wt88047-ubuntu2404-pkg.tar.gz`（已经注入好）。
要自己从官方 v2.0 包重新做一遍：

```bash
# 需要：python3、e2fsprogs(debugfs/e2fsck)、tar、zip（不需要 root，不需要 mount）
bash scripts/redmi2-pack.sh \
     /path/to/umeko-wt88047+vivo-y23l-ubuntu24.04-v2.0-extlinux.zip \
     /path/to/msm8916-firmware.tar.gz \
     ./out
```

这一条命令做五件事：解包官方镜像 → 注入脚本/单元/固件/文档 → 改 bootfs 的
`/extlinux/extlinux.conf`（把 `fdtdir /dtbs` 换成 `fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb`，
原因见下面「刷机后绿屏 / 进不去系统」）→ raw 转 sparse → 组装
`flash.sh`/`flash.bat`/`README.md`/`SHA256SUMS` 并打成 tar.gz。

> 从 v2.3 起这个包**只支持红米 2 (wt88047)**：bootfs 里只引用 wt88047 的 dtb，
> 官方原包附带的 vivo Y23L 不再适用（vivo 机器刷了会起不来）。

固件不随本仓库分发（高通专有，不可再分发），需自行下载：

```bash
# 来源：https://github.com/umeiko/umeko-linux-phones-firmwares/releases/tag/msm8916-20260907
# 文件：msm8916-firmware.tar.gz  (28,496,672 B)
# SHA256: bfc8089a02b3a808d323f0ea5f12aa9d8b702faf0a25af65e7463ffc411f84a1
mkdir -p fw
curl -L -o fw/msm8916-firmware.tar.gz \
  https://github.com/umeiko/umeko-linux-phones-firmwares/releases/download/msm8916-20260907/msm8916-firmware.tar.gz
sha256sum -c <<< "bfc8089a02b3a808d323f0ea5f12aa9d8b702faf0a25af65e7463ffc411f84a1  fw/msm8916-firmware.tar.gz"
```

**只想注入不想打包**：

```bash
bash scripts/redmi2-inject-image.sh <原rootfs.img> ./rootfs-injected.raw
python3 scripts/img2simg.py ./rootfs-injected.raw ./rootfs.img
```

`img2simg.py` 输出前请确认 `sparse 写出: ... N chunks, M blocks` 里的 M 等于原始镜像
的块数（对不上就是 bug，别拿去刷）。

注入的东西：

| 路径 | 作用 |
| --- | --- |
| `/usr/local/sbin/redmi2-charge-limit` | 限充工具（apply / auto / stop / resume / check / restore） |
| `/usr/local/sbin/redmi2-install-docker` | 一键装 docker-ce |
| `/usr/local/bin/redmi2-{health,optimize,net,svc,backup,help}` | 巡检/优化/网络/服务开关/备份/说明 |
| `/etc/systemd/system/redmi2-charge-limit.service` | 开机设 4.00V 浮充，≥80% 停充（含禁自动再充），≤75% 恢复 |
| `/etc/systemd/system/redmi2-charge-limit.timer` | 每 5 分钟纠偏 |
| `/etc/systemd/system/redmi2-zram.service` | 开机建 zram 交换 |
| `/etc/systemd/system/redmi2-health.timer` | 每 10 分钟健康巡检 |
| `/etc/systemd/system/redmi2-optimize.service` | 开机跑一次优化 |
| `/etc/systemd/system.conf.d/10-watchdog.conf` | PM8916 看门狗 30s |
| `/etc/systemd/journald.conf.d/90-redmi2.conf` | 日志内存化（省 eMMC） |
| `/etc/sysctl.d/90-redmi2-{memory,docker}.conf` | swappiness/脏页 + ip_forward |
| `/etc/modules-load.d/redmi2-{charge,docker,zram}.conf` | 开机加载模块 |
| `/usr/lib/firmware/**` | 43 个文件：WiFi 与 modem 固件（**`/lib` 是软链，真实路径在 `/usr/lib`**） |
| `/usr/share/doc/redmi2/README.md` | 手机上能 `redmi2-help` 看的中文说明 |

**实测记录**（在真实 v2.0 镜像上跑过）：注入后 `/usr/lib/firmware/wcnss.mdt`、
`WCNSS_qcom_wlan_nv.bin` 就位，unit 软链建好，脚本权限 0755，rootfs UUID 保持不变
（`93afcbbe-…`，与 extlinux 的 `root=UUID=` 一致），`e2fsck -fn` 通过。

---

## 4. 装好之后：一条命令把机器调成"能长期跑"

第一次登录先跑：

```bash
redmi2-setup            # 交互式；--yes 全自动，check 只查
```

它把下面所有步骤合成一条命令，逐项打印结果、失败不中断、幂等可重跑。
下面是每项的细节，以及不想用一键脚本时的手动做法。

镜像里已经预置了以下工具（都在 `PATH` 里，`redmi2-` 前缀）：

| 命令 | 作用 |
| --- | --- |
| `redmi2-health` | 一屏巡检温度/电池/内存/分区/负载/看门狗；`--watch 5` 刷新，`--json` 机器读 |
| `redmi2-optimize` | 低内存与 eMMC 调优，`apply` / `status` / `revert` 逐项可回滚 |
| `redmi2-charge-limit` | 限充控制，`check` / `auto` / `apply` / `restore` |
| `redmi2-net` | `fix-wifi` 关省电、`ntp` 国内时间源、`info` 看所有登录地址 |
| `redmi2-svc` | 服务开关（`list`/`up`/`down`），1GB 机型按需关服务 |
| `redmi2-backup` | `save`/`restore`/`clean`，备份到独立 /boot 分区 |
| `redmi2-setup` | **首次开机一键初始化**（WiFi/省电/NTP/优化/Docker/限充验证，幂等） |
| `redmi2-help` | 手机上的完整使用说明 |

### 装 Docker

```bash
sudo bash /usr/local/sbin/redmi2-install-docker          # 官方源
sudo MUDA=1 bash /usr/local/sbin/redmi2-install-docker   # 国内镜像源
sudo redmi2-optimize apply                               # 给 dockerd 加内存上限
```

脚本产出的 `daemon.json` 关键项（都有理由，不是堆参数）：

| 项 | 值 | 为什么 |
| --- | --- | --- |
| `storage-driver` | `overlay2` **显式写** | Docker 29+ 全新安装默认 containerd image store，每个镜像存压缩+解压两份，8GB eMMC 受不了 |
| `log-driver` | `local` 5m×2 | `json-file` 默认**不轮转**，是撑爆小盘的头号原因；`local` 还自带压缩 |
| `live-restore` | `true` | daemon 重启/升级时容器继续跑 |
| `default-address-pools` | 172.30.0.0/16 | 避开常见 172.17/18 冲突 |
| `registry-mirrors` | `MUDA=1` 时启用 | 直连 `registry-1.docker.io` 在国内经常 `Client.Timeout` |

### 低内存调优（`redmi2-optimize apply` 做了什么）

| 项 | 动作 | 收益 |
| --- | --- | --- |
| `zram` | ≈50% 内存的 zram 交换，zstd，优先级 100 | 1GB 跑 Docker 必须有 swap；zram 不写 eMMC（内核没开 `ZRAM_WRITEBACK`） |
| `swappiness` | 有 zram 时 `vm.swappiness=100` + 脏页回写参数 | 换到 zram 好过丢 page cache；脏页别攒着一次写盘 |
| `journald` | `Storage=volatile`，上限 64M | journald 是后台最大持续写盘者 |
| `noatime` | remount 根分区 `noatime` | 读文件不再写 inode 时间戳（根是 cmdline 挂的，fstab 改不了，所以用 remount） |
| `fstrim` | 确保每周 fstrim | eMMC 垃圾回收 |
| `watchdog` | `RuntimeWatchdogSec=30s` | PM8916 硬件看门狗，内核 `PM8916_WATCHDOG=y` 已内建，上限 127s；卡死 30 秒自动复位 |
| `trim` | 停 apt-daily / man-db / motd-news / wait-online | 少写盘、少唤醒、启动快约 1 分钟 |
| `docker-limit` | dockerd `MemoryHigh=128M`/`Max=192M`、`OOMScoreAdjust=-500` | 防止 dockerd 把系统拖死；OOM 时先杀容器 |
| `oomscore` | sshd `-500`、journald `-100` | 内存见底时保住远程登录 |

**1GB 机型的现实预期**：能同时跑 2~3 个 alpine 级小容器，别指望数据库+前端一整套。
每个容器都要 `mem_limit`，例如：

```yaml
services:
  app:
    image: xxx
    restart: unless-stopped
    mem_limit: 128m
    memswap_limit: 192m   # 溢出可以用 zram
    cpus: 0.5
```

**关于 earlyoom**：不建议装。本机 `CONFIG_PSI=y`、cgroup v2 齐全，但 systemd-oomd
只对设了 `ManagedOOMMemoryPressure=kill` 的单元生效（默认不含容器），要覆盖容器得
额外写 slice drop-in；而 `redmi2-optimize` 的 dockerd 内存上限 + OOM 优先级
已经覆盖了主要风险，少装一个常驻进程更适合 1GB 机器。

**关于 swap 放 SD 卡**：不推荐。SD 卡随机写比 eMMC 更差、更易坏，反向操作。

---

## 5. 电池鼓包的真正机制与对策

### 硬件事实（都已核对源码）

- 红米 2 用**外置 SMB1360** 充电芯片，I2C 0x14，挂 `blsp_i2c4`
- 设备树默认 `qcom,float-voltage-mv = <4350>`，即充满到 **4.35V**
- 浮充电压寄存器 **0x15**：`电压 = 3460mV + code×10mV`，范围 3460~4730mV
- 充电使能：寄存器 **0x42 bit1**（bit0 是 OTG 升压，绝不能碰）
- **自动再充**：设备树 `qcom,fg-auto-recharge-soc = <95>`，芯片在电量跌回 95% 时会
  **自己重新开始充电**。只清 `0x42 bit1` 挡不住它 —— 必须把 **0x07 bit2**
  (`CFG_AUTO_RECHG_DIS`) 置 1，从硬件上关掉这条路径。这是长时间插电场景的关键一步
- 输入限流：`0x05` bits[3:0]，驱动默认写 `0x06`（约 800mA），长期插电发热主要来自这里
- `qcom,rsense-10mohm`：电流档表 `{450,600,…,1500}` 在 10mΩ 下**实际翻倍**，
  所以最低实际充电电流就是 **900mA** —— 靠降电流护电池这条路走不通
- 内核 `smb1360.c` 只暴露只读属性，改电压必须直接写寄存器（本工具就是这么做的）

### 鼓包的两个成因

1. 长期顶在 4.35V：锂电在高 SOC 高电压下电解液分解加速，产气 → 鼓包
2. 长期满电 + 充电发热：SEI 增厚、内阻上升，进一步发热

### 对策（脚本已实现）

| 档位 | 浮充电压 | 对应电量 | 适用 |
| --- | --- | --- | --- |
| `conservative`（默认） | 4.00V | 约 75~80% | 24×7 插电 |
| `balanced` | 4.10V | 约 85% | 每天用、偶尔拔 |
| `stock` | 4.35V | 100% | 恢复原厂 |

再加两层保护：

1. **电量迟滞**：≥80% 时先置 `0x07 bit2` 关掉自动再充，再清 `0x42 bit1` 停充；
   降到 ≤75% 重新开充。形成 75~80% 的循环，而不是一直顶在 100%。
2. **温度联动**（优先级高于电量）：电池温度 ≥45°C（与设备树软件 JEITA 的
   warm 阈值一致）立刻停充 + 关自动再充 + 浮充降到 3.90V；回落到 40°C 以下
   才恢复正常策略。驱动把 JEITA 调到 4000mV/600mA 只是"限"不是"停"，
   所以这里自己停更保险。长期插电最怕的就是"满电 + 发热"叠加。

> 为什么不是简单地"清掉 CMD_CHG_EN 就完事"：设备树的自动再充阈值是 95%，芯片会在
> 电量回落到 95% 时自行恢复充电。停充必须同时关掉这条硬件路径，否则所谓"停充"
> 只是每 5 分钟被 timer 补一次的假象。

**验证状态（诚实说明）**

| 结论 | 依据 | 状态 |
| --- | --- | --- |
| 寄存器地址/位定义、`3460+code×10` 电压公式、10mΩ 电流翻倍 | 主线 `smb1360.c` 源码 | ✅ 已核对源码 |
| 设备树 `float-voltage-mv=4350`、`fg-auto-recharge-soc=95`、`rsense-10mohm` | 从 v2.0 镜像的 dtb 二进制解出 | ✅ 已解析实物 |
| `0x07 bit2` 可关自动再充 | 驱动按 `qcom,recharge-disabled` 置该位 | ⚠️ 源码推断，**未在真机验证** |
| 清 `0x42 bit1` 能真正停充 | 驱动 `hw_init` 用 `regmap_set_bits` 使能 | ⚠️ **未在真机验证** |
| probe 后 2 秒驱动会重新开充电 | `smb1360.c:1792` `schedule_delayed_work(..., 2000ms)` → `smb1360_delayed_hw_init()` 末尾 `regmap_set_bits(CMD_CHG_REG, CMD_CHG_EN)` | ✅ 已核对源码；服务已加 `wait-settled` 等 6 秒避开 |
| 主线 smb1360 没有任何充电上限接口 | 6.12.1/7.3/7.4-rc1 三个分支 `smb1360.c` md5 相同，仅注册 `get_property` | ✅ 已核对源码 |
| 电池温度可读 | `/sys/class/power_supply/smb1360-battery/temp`（0.1°C） | ✅ 与驱动属性表一致 |

> **为什么必须做 `wait-settled`**：驱动 probe 后 2 秒会异步跑
> `smb1360_delayed_hw_init()`，它末尾会 `regmap_set_bits(CMD_CHG_REG, CMD_CHG_EN)`
> **重新打开充电**。如果我们的服务比它先停充，几秒后就会被它覆盖。
> 服务现在先等 6 秒再操作，5 分钟 timer 再兜底一次。

因为没在真机上跑过，脚本做了两层保险：`auto` 每 5 分钟由 timer 重跑一次，
即便某条路径被芯片自己改写也会被纠回。真机到手后建议先跑：

```bash
sudo redmi2-charge-limit check          # 记录初始值
sudo redmi2-charge-limit stop
sleep 30 && sudo redmi2-charge-limit check   # 确认 charging: disabled 且电流归零
```

```bash
sudo redmi2-charge-limit apply conservative   # 4.00V
sudo redmi2-charge-limit auto                 # 按电量停充/恢复（timer 每 5 分钟自动跑同一服务）
sudo redmi2-charge-limit check                # 看实际电压/电流/电量/温度
sudo redmi2-charge-limit disable-auto-recharge  # 只关芯片自动再充（调试用）
HOT=40 sudo redmi2-charge-limit auto     # 把高温阈值临时降到 40°C，验证温度联动会真的停充
sudo redmi2-charge-limit enable-auto-recharge   # 恢复
sudo redmi2-charge-limit restore              # 回原厂（4.35V + 开充电 + 开自动再充）
```

`check` 的典型输出：

```
i2c bus        : i2c-4  chip 0x14 (SMB1360)
float voltage  : 4000 mV
fast chg reg   : idx 0 -> 实际约 900 mA (10mΩ 翻倍)
charging       : disabled
auto-recharge  : disabled (0x07 bit2=1)
capacity       : 80 %
batt voltage   : 4012000
batt current   : 0
batt temp      : 285
status         : Full
health         : Good
```

### 还有三件物理层面的事（比软件更有效）

1. **别用快充头**：5V/1A 老充电器就够，手机功耗低，1A 完全带得动
2. **别捂着**：红米 2 没有风扇，插电常驻时让背面朝上、别放枕头/盒子里
3. **电池已经鼓了就先换**：软件只能延缓，不能逆转已经产气的电芯

---

## 6. 已知限制（诚实清单）

| 项 | 状态 |
| --- | --- |
| WiFi | 需注入固件（见 §3）；即便注入，2.4G only、吞吐一般 |
| 通话 / 短信 / 移动数据 | ❌ 主线内核 modem 未启用（设备树里 modem 关闭） |
| 摄像头 | ❌ 无驱动 |
| OTG 外设 | ⚠️ 部分可用，供电弱 |
| GPU 加速 | ❌ 无（Adreno 306 无开源驱动），纯软件渲染 |
| 音频 | ⚠️ 可用但需手动调 mixer |
| 频率上限 | ⚠️ 部分镜像锁 998MHz~1GHz |

所以它的合理定位是：**低功耗常驻小服务器**（Docker、Home Assistant 精简版、
MQTT、内网 DNS、Klipper 上位机、定时任务），不是桌面替代品。

---

## 7. 参考

- 主包：<https://github.com/pysn2012/umeko-Linux-phones/releases/tag/v2.0>
- 上游：<https://github.com/umeiko/umeko-Linux-phones>
- 固件：<https://github.com/umeiko/umeko-linux-phones-firmwares/releases/tag/msm8916-20260907>
- 内核：<https://github.com/msm8916-mainline/linux>（v6.12.1-msm8916）
- lk2nd：<https://github.com/msm8916-mainline/lk2nd>（23.1，含 `battery-wt88047.c` 电池识别）
- 充电驱动：`drivers/power/supply/smb1360.c`；设备树：`arch/arm64/boot/dts/qcom/msm8916-wingtech-wt88047.dts`
- 内核真实配置（从 `Image.gz` 里的 IKCFG 段解出）：已逐项确认
  `CONFIG_CGROUPS/NAMESPACES/SECCOMP/MEMCG/BLK_CGROUP/CGROUP_PIDS/CPUSETS=y`，
  `OVERLAY_FS/VETH/BRIDGE/NF_TABLES/NFT_NAT/NFT_MASQ/NFT_COMPAT/XT_*/IP_NF_*=m`
  （与内核自带模块一致），`CONFIG_I2C_QUP=y`、`CONFIG_I2C_CHARDEV=m`、`CONFIG_SMB1360=m`

## 7·5. 上传/发布到 GitHub

刷机包 142MB，**不能进 git**（GitHub 单文件上限 100MB），必须作为 Release 附件（上限 2GB）。
`scripts/redmi2-publish.sh` 把「推代码 + 建 Release + 传附件」合成一条命令：

```bash
# 先有包：bash scripts/redmi2-pack.sh <官方zip> <固件tar.gz> ./out
bash scripts/redmi2-publish.sh --dry-run     # 先看要做什么，不碰远端
bash scripts/redmi2-publish.sh               # 推代码 + 发 Release + 传附件
bash scripts/redmi2-publish.sh --tag v2.1    # 指定 tag
bash scripts/redmi2-publish.sh --asset-only  # 只传附件（代码已推）
```

认证三选一（脚本自动检测，都没有就走降级路径）：

| 方式 | 怎么用 |
| --- | --- |
| `gh` CLI（最省事） | `gh auth login` 后重跑脚本 |
| 环境变量 token | `export GH_TOKEN=ghp_xxx`（需 `repo` 权限） |
| 手动网页上传 | 脚本会打印 3 步 + Release 正文文件路径 + sha256 |

脚本做的事：校验包内 SHA256SUMS → 检查 <2GB → 认证探测 → `git push` →
`gh release create` 或 curl 上传 → 打印 Release URL。
**没有任何凭据时退出码仍为 0**，只打印手动上传指引（不会留下半成品 Release）。

### 手动上传（没有凭据时）

1. 打开 https://github.com/foglamb/redmi2-linux-docker-charge/releases/new
2. Tag 填 `v2.1`，标题、正文照脚本打印的 `RELEASE-<tag>.md` 粘贴
3. 把 `redmi2-wt88047-ubuntu2404-pkg.tar.gz` 拖进 Attach binaries

---

## 8. 测试

```bash
python3 tests/test_charge_limit.py   # 49 项：限充 + 温度联动
python3 tests/test_img2simg.py       # 40 项：sparse 打包
python3 tests/test_optimize.py       # 76 项：优化/备份/健康巡检/服务/网络
python3 tests/test_setup_pack.py     # 79 项：分区映射/刷机流程回归 + setup + 发布脚本
```

共 **244 项断言，全部通过**。

v2.3 新增的回归断言（都对应真实事故）：
- `is_lk2nd()` 必须匹配到 `max-fetch-size: <值>`；只搜字符串会把原厂 fastboot 的
  `getvar:max-fetch-size FAILED` 误判成 lk2nd（v2.1/v2.2 的 bug）。
- 刷机脚本不得再出现"第 2 阶段 / 等待 lk2nd 画面"这类已证伪的说法；
  必须是单会话刷三区 + 检测到 lk2nd 就跳过 boot。
- 打包产物里 extlinux.conf 必须是 `fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb`，
  且没有残留 `fdtdir`。

- `test_charge_limit.py`：用模拟寄存器（`REDMI2_SIM=<json>` 环境变量）跑 49 项断言，
  覆盖档位切换、迟滞停充/恢复、只改 0x42 bit1 不碰 OTG bit0、保留 0x15 bit7、
  自动再充 bit 的开关与恢复、`check` 输出数值等，不接触真实硬件。
- `test_img2simg.py`：8 种边界镜像（全零、全非零、长零夹非零、末尾全零、末尾非整块…），
  每种都校验 头部块数 / chunk 累计块数 / 还原数据 三者一致。

> 这个测试是补上一个真实事故的：早期版本按循环次数当块计数，合并连续零块时一次迭代
> 消耗多块，最终 sparse 声明 524,288 块却写了 951,279 块，**fastboot 会直接拒绝刷写**。
> 当时的往返测试只用了孤立单零块，恰好绕过了该分支。

- `test_optimize.py`：用 `REDMI2_SYSROOT` 把 `/etc`、`/sys`、`/proc` 重定向到临时
  沙箱，验证 `redmi2-optimize` 的 apply / 幂等 / revert 不留残余、`redmi2-backup`
  的 save→破坏→restore 内容与权限都还原、`redmi2-health` 的全部告警阈值与渲染分支。
  另外覆盖了两个真实 bug：
  1. 备份 tar 内路径曾带上 sysroot 前缀（`tmp/bk/etc/...`），恢复会写错位置；
  2. `mask` 曾用 `mkdir`，得到的**目录**而不是指向 `/dev/null` 的符号链接，
     systemd 不认，apt-daily 在 socket 激活时仍会被拉起。

- `test_setup_pack.py`：**分区映射回归**（`flash.sh`/`flash.bat` 里 `bootfs.img` 必须
  映射到 `system`，两个脚本映射必须一致，绝不能出现 `bootfs -> boot`）；
  `redmi2-setup` 在缺命令/无网环境下的降级行为（无 Traceback、有结果汇总、
  `--skip-docker` 生效）；`redmi2-publish.sh` 的 dry-run 与无凭据降级路径（真的跑一遍，
  确认退出码 0 且打印手动上传 3 步）。

---

## 9. 这一版新增了什么（相对 v2.0 原包）

| 类别 | 内容 |
| --- | --- |
| 预置到镜像 | 8 个脚本、5 个 systemd 单元、43 个固件文件、完整中文说明 |
| 充电安全 | 温度联动（≥45°C 停充 + 降 3.9V）；避开驱动 probe 后 2 秒重新开充电的窗口 |
| 低内存 | zram、swappiness、journald 内存化、dockerd 限内存、OOM 优先级 |
| eMMC 延寿 | noatime、fstrim、关无用定时器、日志轮转 |
| 无人值守 | PM8916 硬件看门狗 30s、健康巡检 timer、一键备份/回滚、服务开关 |
| 网络 | 关 WiFi 省电、国内 NTP、登录地址一览 |
| Docker | 显式 overlay2、日志轮转、国内镜像源、compose 冒烟测试 |
| 一键化 | `redmi2-setup` 首次开机一条命令（9 个脚本进镜像）；`redmi2-publish.sh` 一键发 Release |

### v2.3 修了什么（绿屏 / 进不去系统）

| 问题 | 原因 | 修法 |
| --- | --- | --- |
| 刷完重启，绿屏、起不来 | 官方 `extlinux.conf` 是 `fdtdir /dtbs`，需要 lk2nd 按面板名挑 dtb；cont-splash 构建拿不到面板名 → `dtb-files` 为空 → extlinux 放弃 | 打包时把 extlinux.conf 改成 `fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb`，绕开匹配 |
| 阶段二一直 `waiting for device` | v2.2 要求重启后按音量下进 lk2nd 的 fastboot，但 lk2nd 不打菜单/文字，用户盲按不可能稳；lk2nd 起不来时永远等不到 | 改成同一个原厂 fastboot 会话把 boot/system/userdata 一次刷完，不再需要进 lk2nd 的 fastboot |
| 原厂 fastboot 被误判成 lk2nd | `is_lk2nd()` 只 grep `max-fetch-size`，而原厂报 `FAILED` 时输出里也有这个词 | 改成必须匹配 `max-fetch-size: <值>`；同时在 lk2nd 下跳过 `flash boot`（512K 偏移会写坏引导） |
| 刷完屏幕还是不亮 | 主线内核没有 `wingtech,wt88047-panel` 的驱动（红米 2 有 5 种屏），lk2nd 的 cont-splash 也不编面板驱动 | 已知限制，文档写清；验收标准改为**串口/SSH 能登 = 成功**，内屏待后续补驱动 |
| 包只对 wt88047 有效 | bootfs 只引用 wt88047 的 dtb | 文档和 BUILD-INFO 注明 vivo Y23L 不再适用 |
