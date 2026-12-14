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
| 内存只有 1~2GB | zram 1.5G + 限制日志 + 不跑图形界面 |
| 长期插电不鼓包 | SMB1360 浮充电压压到 4.00V（约 75~80%）+ 到 80% 停充、掉到 75% 恢复 |
| WiFi 可用 | 离线注入 wcnss/prima 固件到 `/usr/lib/firmware`（原包自动提取在 wt88047 上失效） |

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

## 2. 刷机

```bash
# 1) 原厂 fastboot（关机，音量下 + 电源）
fastboot flash boot lk2nd-msm8916.img
fastboot reboot        # 重启时按住音量下，进 lk2nd 的 fastboot

# 2) lk2nd fastboot 里
fastboot flash system bootfs.img
fastboot flash userdata rootfs.img      # ← 用注入后的镜像，见 §3
fastboot reboot
```

登录：`umeko` / `1234`。最快的入口是 USB 线接电脑后出现的串口（ttyGS0，免密 shell），
或 USB 网卡 `192.168.100.1` 走 SSH。

镜像 SHA256（原始 v2.0 包，注入前的基线）：

```
0d63d0cb26c843426d99d679bbe45e612892f47bfe771e77eb8b54e3fea853cc
```

---

## 3. 刷机前先在电脑上注入（强烈建议）

原始包的两个硬伤：没有 WiFi 固件；没有限充。下面的脚本离线改 rootfs，不需要挂载、不需要 root：

```bash
# 目录结构（本仓库已备好）：
#   scripts/redmi2-charge-limit
#   scripts/redmi2-install-docker.sh
#   scripts/redmi2-inject-image.sh
#   scripts/img2simg.py
#   files/*.service  files/*.timer

# 固件不随本仓库分发（高通专有，不可再分发），请自行下载到 fw/：
#   来源：https://github.com/umeiko/umeko-linux-phones-firmwares/releases/tag/msm8916-20260907
#   文件：msm8916-firmware.tar.gz  (28,496,672 B)
#   SHA256: bfc8089a02b3a808d323f0ea5f12aa9d8b702faf0a25af65e7463ffc411f84a1
mkdir -p fw
curl -L -o fw/msm8916-firmware.tar.gz \
  https://github.com/umeiko/umeko-linux-phones-firmwares/releases/download/msm8916-20260907/msm8916-firmware.tar.gz
sha256sum -c <<< "bfc8089a02b3a808d323f0ea5f12aa9d8b702faf0a25af65e7463ffc411f84a1  fw/msm8916-firmware.tar.gz"

bash scripts/redmi2-inject-image.sh \
     /path/to/umeko/rootfs.img \
     ./rootfs-injected.raw

python3 scripts/img2simg.py ./rootfs-injected.raw ./rootfs.img
```

`img2simg.py` 的输出可以直接 `fastboot flash userdata ./rootfs.img`。
输出前请确认 `sparse 写出: ... N chunks, M blocks` 里的 M 等于原始镜像的块数
（本脚本会自己打出这行；对不上就是 bug，别拿去刷）。

注入的东西：

| 路径 | 作用 |
| --- | --- |
| `/usr/local/sbin/redmi2-charge-limit` | 限充工具（apply / auto / stop / resume / check / restore） |
| `/usr/local/sbin/redmi2-install-docker` | 一键装 docker-ce + zram + 内核模块配置 |
| `/etc/systemd/system/redmi2-charge-limit.service` | 开机把浮充电压设为 4.00V，≥80% 停充（含禁用自动再充），≤75% 恢复 |
| `/etc/systemd/system/redmi2-charge-limit.timer` | 每 5 分钟再跑一次同一个 service（纠正手动改动/异常复位） |
| `/etc/modules-load.d/redmi2-charge.conf` | 开机加载 `i2c-dev`、`smb1360` |
| `/etc/modules-load.d/redmi2-docker.conf` | 开机加载 overlay/br_netfilter/nf_tables/veth/bridge |
| `/usr/lib/firmware/wcnss.*`、`wlan/prima/*`、`qcom/apq8016/*` | WiFi 与 modem 固件（**注意 `/lib` 是软链，真实路径在 `/usr/lib`**） |

**实测记录**（在真实 v2.0 镜像上跑过）：注入后 `/usr/lib/firmware/wcnss.mdt`、
`WCNSS_qcom_wlan_nv.bin` 就位，unit 软链建好，脚本权限 0755，rootfs UUID 保持不变
（`93afcbbe-…`，与 extlinux 的 `root=UUID=` 一致）。

---

## 4. 装 Docker 与低内存调优

开机联网后：

```bash
sudo /usr/local/sbin/redmi2-install-docker
```

脚本做的事：

- 加 Docker 官方 apt 源（arm64 noble），装 `docker-ce`、`containerd.io`、`compose`、`buildx`
- `modprobe` 并持久化 overlay / br_netfilter / nf_tables / veth / bridge
- `sysctl`：`ip_forward=1`、`vm.overcommit_memory=1`
- zram 用 zstd，占内存 75%（2GB 机器约 1.5GB 交换，比 eMMC swap 快一个量级）
- `daemon.json`：`overlay2`、日志 `local` 驱动 5MB×2（默认 json-file 会把 8GB 盘写满）、`live-restore`
- `umeko` 加入 docker 组（重登生效）

验证：

```bash
docker info | grep -E 'Storage Driver|Cgroup|Total Memory'
docker run --rm hello-world
```

**1GB 机型的现实预期**：能同时跑 2~3 个小容器（alpine 基础、单进程服务），
别指望跑带数据库+前端的一整套。2GB 版本（2014813 等）宽裕些。
镜像层会吃空间，建议：

```bash
# 把 docker 数据放 SD 卡（可选，卡慢但省 eMMC）
sudo systemctl stop docker
sudo mkdir -p /mnt/sd/docker && sudo mount /dev/mmcblk1p1 /mnt/sd
# /etc/docker/daemon.json 里 "data-root": "/mnt/sd/docker"
```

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

再加一层：电量 ≥80% 时先置 `0x07 bit2` 关掉自动再充，再清 `0x42 bit1` 停充；
降到 ≤75% 重新开充。形成 75~80% 的循环，而不是一直顶在 100%。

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

## 8. 测试

```bash
python3 tests/test_charge_limit.py   # 33 项
python3 tests/test_img2simg.py       # 32 项
```

- `test_charge_limit.py`：用模拟寄存器（`REDMI2_SIM=<json>` 环境变量）跑 33 项断言，
  覆盖档位切换、迟滞停充/恢复、只改 0x42 bit1 不碰 OTG bit0、保留 0x15 bit7、
  自动再充 bit 的开关与恢复、`check` 输出数值等，不接触真实硬件。
- `test_img2simg.py`：8 种边界镜像（全零、全非零、长零夹非零、末尾全零、末尾非整块…），
  每种都校验 头部块数 / chunk 累计块数 / 还原数据 三者一致。

> 这个测试是补上一个真实事故的：早期版本按循环次数当块计数，合并连续零块时一次迭代
> 消耗多块，最终 sparse 声明 524,288 块却写了 951,279 块，**fastboot 会直接拒绝刷写**。
> 当时的往返测试只用了孤立单零块，恰好绕过了该分支。
