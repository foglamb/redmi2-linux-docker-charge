# 红米 2 (wt88047) Ubuntu 24.04 长期在线使用说明

这台手机现在跑的是 **Ubuntu 24.04 + 主线 Linux 6.12.1**，主要用途是
**长期插电挂机跑 Docker / 小服务**。这个文件是速查手册。

## 一、先登录

| 方式 | 地址 | 说明 |
| --- | --- | --- |
| USB 串口 | 插 USB 后出现的 ttyGS0 / COMx，115200 8N1 | **免密**直接进 shell，最可靠 |
| USB 网卡 | `ssh umeko@192.168.100.1` | 插 USB 后出现 usb0 网卡 |
| 局域网 SSH | `ssh umeko@<WiFi IP>` | 配好 WiFi 后 |
| webssh | `http://<IP>:8888` | 浏览器里的终端 |

默认账号 `umeko` / 密码 `1234`。**第一次登录后请立刻改密码**：

```bash
passwd
```

看所有可用地址：`redmi2-net info`

## 一·五、一键初始化（推荐）

上面这些步骤可以一条命令做完（幂等，可重复跑）：

```bash
redmi2-setup            # 交互式，逐项确认
sudo redmi2-setup --yes # 非交互全自动
redmi2-setup check      # 只看当前状态，不改任何东西
redmi2-setup docker     # 只装 Docker
```

它会依次做：改密码提示 → WiFi → 关 WiFi 省电 → 国内 NTP → 低内存优化 →
装 Docker → 限充验证 → 健康巡检，最后给出结果汇总。
每一项都会打印底层命令，失败也不会中断后续项。

## 二、配 WiFi

```bash
nmtui          # 图形化文本界面，Add → Wi-Fi → 填 SSID/密码 → Activate
redmi2-net status   # 确认拿到 IP
redmi2-net fix-wifi # 关掉 WiFi 省电（长期在线必须做）
redmi2-net ntp      # 配置国内 NTP（这台机器没有 RTC 电池）
```

> **为什么必须关 WiFi 省电**：镜像默认 `wifi.powersave = 3`（省电开）。
> 长期在线当服务器/热点时会导致延迟抖动、吞吐下降、热点掉客户端。
> `fix-wifi` 会在 `/etc/NetworkManager/conf.d/90-redmi2-wifi-powersave-off.conf`
> 里写 `wifi.powersave = 2`，然后重载 NetworkManager。
> 已经连着的 WiFi 需要重连一次才生效：
> `nmcli connection down <名字> && nmcli connection up <名字>`

> **为什么必须配 NTP**：这台机器没有 RTC 纽扣电池，断电后时间会回到 1970。
> 时间不对会让 apt、docker pull、TLS 全部失败。`redmi2-net ntp` 会换成
> 阿里/腾讯/国家授时中心的源。如果提示没有 systemd-timesyncd：
> `sudo apt update && sudo apt install -y systemd-timesyncd`

## 三、先跑一次优化

```bash
sudo redmi2-optimize apply     # 一次性应用全部优化（可重复执行）
sudo redmi2-optimize status    # 看每一项的状态
```

| 优化项 | 做了什么 | 为什么 |
| --- | --- | --- |
| `zram` | 建 ≈50% 内存的 zram 交换（zstd，优先级 100） | 1GB 内存跑 Docker 必须有 swap；zram 不写 eMMC |
| `swappiness` | 有 zram 时 `vm.swappiness=100` + 脏页参数 | 换到 zram 比丢 page cache 好；脏页别攒着一次写盘 |
| `journald` | 日志放内存（`Storage=volatile`，上限 64M） | journald 是后台最大持续写盘者，省 eMMC |
| `noatime` | remount 根分区 `noatime` | 每次读文件不再写 inode 时间戳 |
| `fstrim` | 确保每周 fstrim.timer 启用 | eMMC 垃圾回收 |
| `rtc` | 每 30 分钟把时间写回 RTC | 兜底 |
| `watchdog` | `RuntimeWatchdogSec=30s`（PM8916 硬件看门狗） | 系统卡死 30 秒后自动复位，不用手动按电源键 |
| `trim` | 停用 apt-daily / man-db / motd-news / wait-online | 少写盘、少唤醒、启动快约 1 分钟 |
| `docker-limit` | dockerd 自身 limit 128M/192M、CPU 权重 50、OOM 保护 -500 | 防止 dockerd 拖垮系统 |
| `oomscore` | sshd -500、journald -100 的 OOM 保护 | OOM 时先杀容器，保住远程登录 |

撤销某一项：`sudo redmi2-optimize revert zram,journald`
撤销全部：`sudo redmi2-optimize revert`

## 四、装 Docker

```bash
sudo bash /usr/local/sbin/redmi2-install-docker
# 国内网络建议用镜像源：
sudo MUDA=1 bash /usr/local/sbin/redmi2-install-docker
```

装完的默认配置（在 `/etc/docker/daemon.json`）：

- `storage-driver: overlay2`（必须显式写：Docker 29+ 全新安装默认 containerd
  镜像存储，会给每个镜像存压缩+解压两份，8GB eMMC 吃不消）
- `log-driver: local` + `max-size 5m` / `max-file 2`（每容器日志 ≤10MB 且压缩；
  `json-file` 默认**不轮转**，是撑爆小盘的元凶）
- `live-restore: true`（daemon 重启时容器不跟着停）
- `data-root: /var/lib/docker`
- `MUDA=1` 时加国内 registry-mirrors

**冒烟测试**：

```bash
sudo docker compose -f /opt/docker-compose/hello.yml up -d
curl http://127.0.0.1:8080
sudo docker compose -f /opt/docker-compose/hello.yml down
```

**装完建议**：

```bash
sudo redmi2-optimize apply        # 给 dockerd 加内存上限 + OOM 保护
newgrp docker                     # 让 umeko 用户进 docker 组（或重新 SSH 登录）
```

**每个容器都要设内存上限**，否则一个内存泄漏的容器能把整机拖死：

```yaml
services:
  app:
    image: xxx
    restart: unless-stopped
    mem_limit: 128m
    memswap_limit: 192m     # 溢出时可以用 zram
    cpus: 0.5
```

**省空间**：`sudo docker system df` 看占用，`sudo docker image prune -a` 清不用镜像。

## 五、充电限制（防电池鼓包）

红米 2 的充电芯片是 **SMB1360**，主线内核里没有"充电上限"接口
（驱动只读，没有 `set_property`，对比 6.12.1/7.3/7.4 都一样），
所以这里直接操作寄存器：

```bash
redmi2-charge-limit check                  # 看当前状态
sudo redmi2-charge-limit apply conservative  # 浮充 4.00V（默认）
sudo redmi2-charge-limit apply balanced      # 4.10V
sudo redmi2-charge-limit apply stock         # 4.35V（原厂）
sudo redmi2-charge-limit auto                # 手动跑一次停充判断
sudo redmi2-charge-limit restore             # 完全恢复原厂
```

**自动运行**：`redmi2-charge-limit.service` 开机执行 + `.timer` 每 5 分钟纠偏。

策略（32 位数值见代码注释）：

| 条件 | 动作 |
| --- | --- |
| 电量 ≥ 80% | 关自动再充（寄存器 0x07 bit2）+ **停止充电**（0x42 bit1 清零） |
| 电量 ≤ 75% | 恢复充电 |
| 电池温度 ≥ 45°C | **立刻停充** + 关自动再充 + 浮充降到 3.90V（优先于电量判断） |
| 电量 75~80% 之间 | 保持现状 |
| 温度 < 45°C | 走上面的电量策略 |

**为什么这样能防鼓包**：
1. 锂电长期满电 + 高温是鼓包主因。限制在 80% 以内、浮充 4.0V，正极材料和
   电解液老化速度大幅下降。
2. 芯片自带"电量掉到 95% 就自动再充"（设备树 `qcom,fg-auto-recharge-soc = <95>`），
   只清充电使能位挡不住它——所以同时把 0x07 bit2 置 1 从硬件上关掉这条路。
3. 驱动 probe 后 2 秒会跑 `smb1360_delayed_hw_init()`，末尾会重新开充电；
   服务里先 `wait-settled` 等 6 秒再停充，避开这个窗口。
4. timer 每 5 分钟复查一次，被任何操作改回去都能纠正。

**注意**：长期停充后电池会缓慢自放电。系统在 75% 时恢复充电，所以
长期插电时会维持在 75~80% 之间小幅循环。偶尔一次拔电用满到 100% 没问题。

## 六、日常巡检

```bash
redmi2-health                 # 一屏看全：温度/电池/内存/分区/负载/看门狗
redmi2-health --json          # 机器可读
redmi2-health --watch 5       # 每 5 秒刷新
redmi2-health --guard         # 只在异常时输出（timer 用）
redmi2-health --logfile       # 追加一行历史到 /var/log/redmi2-health.log
```

服务会每 10 分钟自动跑一次 `--guard`，异常写进 journal：
`journalctl -u redmi2-health`

## 七、服务开关

```bash
redmi2-svc list              # 看所有服务状态
redmi2-svc down webssh       # 不用 webssh 就停掉，省内存
redmi2-svc down autocan      # 没接 CAN 适配器就停掉
redmi2-svc down docker       # 暂时不跑容器时停掉整个 Docker
redmi2-svc up docker         # 用的时候再开
redmi2-svc status charge-limit
redmi2-svc logs charge-limit
```

> 1GB 内存的机器**不要把所有服务都开着**。不用服务 `redmi2-svc down`，
> 选择会记住（改的是 systemd enable 状态，重启后保持）。

## 八、备份与清理

```bash
sudo redmi2-backup save           # 备份关键配置到 /boot/backups/
sudo redmi2-backup list           # 看有哪些备份
sudo redmi2-backup restore <名字>  # 恢复（恢复前会自动快照当前状态）
sudo redmi2-backup clean          # 先 dry-run 看能清多少
sudo redmi2-backup clean --yes    # 真正清理
sudo redmi2-backup df             # 磁盘占用汇总
```

**/boot 是独立分区**（ext2），刷 rootfs 不会动它，所以备份放那儿最安全。

## 九、容量与 eMMC

- rootfs 2GB 镜像，首次开机 `autoresize` 会扩满整个 userdata（8G/16G 机型）。
- 8GB 机型别跑大镜像；Docker 的 `data-root` 可以在装之前用 `DATA_ROOT=/mnt/sd/docker`
  指定，**但不推荐放 SD 卡**（随机写更差、更易坏，eMMC 反而更耐用）。
- 定期清理：`sudo redmi2-backup clean --yes`、`sudo docker system prune -a`。

## 十、故障排查

| 现象 | 排查 |
| --- | --- |
| 连不上 | `redmi2-net status`，看网卡/路由/WiFi 状态 |
| 内存不足/卡死 | `redmi2-health`，看可用内存、zram 压缩比；`redmi2-svc down` 关服务 |
| 温度高 | `redmi2-health` 看哪个传感器；`cat /sys/class/thermal/thermal_zone*/type` |
| 电池不充电 | `redmi2-charge-limit check`；`systemctl status redmi2-charge-limit` |
| 充电被停但想充 | `sudo redmi2-charge-limit resume` |
| Docker 起不来 | `journalctl -u docker -n 50`；`redmi2-svc status docker` |
| 系统卡死没反应 | 等 30 秒，看门狗会自动重启；还不行长按电源键 |
| 时间不对 | `redmi2-net ntp`；`timedatectl` |
| 日志查不到 | 默认日志在内存（`Storage=volatile`），重启就没了。要留痕改成 `Storage=persistent`：`/etc/systemd/journald.conf.d/90-redmi2.conf` |
| 网络"掉线" | `sudo systemctl restart NetworkManager` |

## 十一、重新刷机 / 救砖

刷机包里的 `flash.sh`（Linux）或 `flash.bat`（Windows）会在**同一个 fastboot 会话里**
一次把三个分区刷完（v2.3 起，不用中途重启进 lk2nd 的 fastboot）：

| 顺序 | 命令 | 写进哪 |
| --- | --- | --- |
| 1 | `fastboot flash boot lk2nd-msm8916.img` | `boot`（二级引导 lk2nd） |
| 2 | `fastboot flash system bootfs.img` | `system`（不是 boot！） |
| 3 | `fastboot flash userdata rootfs.img` | `userdata`（清数据） |

刷完后 `fastboot reboot`，lk2nd 会自己从 `system` 里的 extlinux 启动 Linux，**不需要**
你进 lk2nd 的 fastboot 去操作。

> 如果手机已经在 lk2nd 的 fastboot 里，脚本会自动跳过 `flash boot`：lk2nd 下
> `boot` 分区被拆成 `lk2nd`(0~512K)+`boot`(512K 起)，这时 `flash boot` 会写到
> 512K 偏移把引导写坏。

只想换系统、保留 lk2nd：`sudo bash flash.sh --rootfs-only`

### 刷机后绿屏 / 进不去系统

- 先别慌：lk2nd 在红米 2 上**不画菜单、不画文字**，屏幕绿的/白的/黑的都正常。
  判断系统有没有起来看 USB：`ssh umeko@192.168.100.1` 或插 USB 看串口
  （ttyGS0 / COMx，115200 8N1，免密）。能登录就是好的，内屏不亮多半是面板驱动没匹配上。
- 系统起不来、也进不去：长按电源 10 秒关机 → 开机瞬间**只按【音量下】**不放（不按电源）
  → 电脑 `fastboot devices` 能看到设备后，重新跑 `flash.sh`。
- 原厂 bootloader 一直在（lk2nd 不覆盖它），所以**永远能回原厂 fastboot**；
  最差用小米官方线刷包（MiFlash）刷回 Android。
- 诊断（在原厂 fastboot 或 lk2nd fastboot 里都行）：
  `fastboot getvar max-fetch-size`（带值=lk2nd，FAILED=原厂）、
  `fastboot oem log` + `fastboot get_staged lk2nd-log.txt`。
- **不要动 modem 分区**（WiFi/基带固件在里边）。

## 十二、命令速查

| 命令 | 作用 |
| --- | --- |
| `redmi2-health` | 健康巡检 |
| `redmi2-setup` | **首次开机一键初始化**（交互式；`--yes` 全自动，`check` 只查） |
| `redmi2-optimize apply\|status\|revert` | 低内存/eMMC 优化 |
| `redmi2-charge-limit check\|auto\|apply\|restore` | 限充 |
| `redmi2-net status\|fix-wifi\|ntp\|info` | 网络 |
| `redmi2-svc list\|up\|down\|status\|logs` | 服务开关 |
| `redmi2-backup save\|list\|restore\|clean\|df` | 备份/清理 |
| `redmi2-install-docker` | 装 Docker |
| `redmi2-help` | 看本文件 |

技术支持与源码：本文件随镜像注入，位置 `/usr/share/doc/redmi2/README.md`。
