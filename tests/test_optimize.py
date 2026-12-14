#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""redmi2-health / optimize / backup / net / svc 的脚本级测试

这些脚本都靠 sysfs / systemctl，测试统一用 REDMI2_SYSROOT 前缀指向沙箱目录
（生产环境不设该变量，行为不变）。health 没有 sysroot 支持，单独测它的纯
函数与渲染逻辑。

运行：python3 tests/test_optimize.py
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPTS = os.path.join(HERE, "..", "scripts")
OPT = os.path.join(SCRIPTS, "redmi2-optimize")
BACKUP = os.path.join(SCRIPTS, "redmi2-backup")
NET = os.path.join(SCRIPTS, "redmi2-net")
SVC = os.path.join(SCRIPTS, "redmi2-svc")
HEALTH = os.path.join(SCRIPTS, "redmi2-health")

FAIL = []
PASS = 0


def check(name, cond, detail=""):
    global PASS
    if cond:
        PASS += 1
        print("  PASS  " + name)
    else:
        FAIL.append(name)
        print("  FAIL  " + name + (("  <- " + detail) if detail else ""))


def run(script, args, sysroot=None, env_extra=None):
    env = dict(os.environ)
    if sysroot:
        env["REDMI2_SYSROOT"] = sysroot
    if env_extra:
        env.update(env_extra)
    p = subprocess.run([sys.executable, script] + args,
                       capture_output=True, text=True, env=env, timeout=120)
    return p.returncode, p.stdout + p.stderr


def make_sandbox():
    d = tempfile.mkdtemp(prefix="redmi2-test-")
    for sub in ("etc/systemd/system", "etc/systemd/journald.conf.d",
                "etc/sysctl.d", "etc/systemd/system/docker.service.d",
                "usr/local/sbin", "sys/block/zram0", "dev", "proc",
                "root", "boot", "usr/bin"):
        os.makedirs(os.path.join(d, sub), exist_ok=True)
    with open(os.path.join(d, "proc/meminfo"), "w") as f:
        f.write("MemTotal:        1000000 kB\nMemAvailable:    600000 kB\n")
    with open(os.path.join(d, "proc/swaps"), "w") as f:
        f.write("Filename Type Size Used Priority\n")
    open(os.path.join(d, "dev/rtc0"), "w").close()
    open(os.path.join(d, "usr/bin/dockerd"), "w").close()
    # hwclock 存在才启用 RTC 项，沙箱给个假的
    os.makedirs(os.path.join(d, "sbin"), exist_ok=True)
    open(os.path.join(d, "sbin/hwclock"), "w").close()
    return d


# =====================================================================
print("== A. redmi2-optimize ==")
sb = make_sandbox()
rc, out = run(OPT, ["status"], sysroot=sb)
check("status 能跑", rc == 0, out)
check("初始 zram 未启用", "未启用" in out, out)

rc, out = run(OPT, ["apply"], sysroot=sb)
check("apply 退出码 0", rc == 0, out)
for rel, name in [
    ("usr/local/sbin/redmi2-zram-setup", "zram 脚本"),
    ("etc/systemd/system/redmi2-zram.service", "zram 单元"),
    ("etc/sysctl.d/90-redmi2-memory.conf", "sysctl 配置"),
    ("etc/systemd/journald.conf.d/90-redmi2.conf", "journald 配置"),
    ("etc/systemd/system/redmi2-noatime.service", "noatime 单元"),
    ("etc/systemd/system/redmi2-rtc-sync.timer", "rtc timer"),
    ("etc/systemd/system/docker.service.d/10-redmi2-limit.conf", "docker drop-in"),
    ("etc/systemd/system/redmi2-oom-priority.service", "oom 优先级单元"),
]:
    check("生成 " + name, os.path.exists(os.path.join(sb, rel)))

with open(os.path.join(sb, "etc/sysctl.d/90-redmi2-memory.conf")) as f:
    sw = f.read()
check("有 zram 时 swappiness=100", "vm.swappiness = 100" in sw, sw)

with open(os.path.join(sb, "etc/systemd/journald.conf.d/90-redmi2.conf")) as f:
    jd = f.read()
check("journald Storage=volatile", "Storage=volatile" in jd, jd)
check("journald 限 64M", "64M" in jd, jd)

with open(os.path.join(sb, "usr/local/sbin/redmi2-zram-setup")) as f:
    zs = f.read()
check("zram 用 zstd", "echo zstd" in zs, zs)
check("zram 大小按内存一半", "MEM_MB / 2" in zs, zs)
check("zram 脚本可执行", os.access(os.path.join(sb, "usr/local/sbin/redmi2-zram-setup"), os.X_OK))

with open(os.path.join(sb, "etc/systemd/system/redmi2-noatime.service")) as f:
    na = f.read()
check("noatime 用 remount", "remount,noatime" in na, na)
check("noatime 失败不阻断启动", "|| true" in na, na)

rc, out = run(OPT, ["apply"], sysroot=sb)
check("重复 apply 幂等（退出码 0）", rc == 0, out)
check("重复 apply 未报错", "出错" not in out, out)

rc, out = run(OPT, ["revert"], sysroot=sb)
check("revert 退出码 0", rc == 0, out)
leftovers = []
for rel in ("usr/local/sbin/redmi2-zram-setup",
            "etc/systemd/system/redmi2-zram.service",
            "etc/systemd/journald.conf.d/90-redmi2.conf",
            "etc/systemd/system/redmi2-noatime.service",
            "etc/systemd/system/docker.service.d/10-redmi2-limit.conf"):
    if os.path.exists(os.path.join(sb, rel)):
        leftovers.append(rel)
check("revert 清理干净", not leftovers, ",".join(leftovers))

# 没有 zram 时 swappiness 应保持 60
sb2 = make_sandbox()
os.rmdir(os.path.join(sb2, "sys/block/zram0"))
rc, out = run(OPT, ["apply", "swappiness"], sysroot=sb2)
with open(os.path.join(sb2, "etc/sysctl.d/90-redmi2-memory.conf")) as f:
    sw2 = f.read()
check("无 zram 时 swappiness=60", "vm.swappiness = 60" in sw2, sw2)

# 已存在 swap 时 zram 项应跳过（不能破坏别人的 swap）
sb3 = make_sandbox()
with open(os.path.join(sb3, "proc/swaps"), "w") as f:
    f.write("Filename Type Size Used Priority\n/swapfile file 102400 0 -2\n")
rc, out = run(OPT, ["apply", "zram"], sysroot=sb3)
check("已有 swap 时跳过 zram", "已有 swap" in out, out)
check("已有 swap 时不写 zram 单元",
      not os.path.exists(os.path.join(sb3, "etc/systemd/system/redmi2-zram.service")))
shutil.rmtree(sb, ignore_errors=True)
shutil.rmtree(sb2, ignore_errors=True)
shutil.rmtree(sb3, ignore_errors=True)

# =====================================================================
print("== B. redmi2-backup ==")
sb = make_sandbox()
os.makedirs(os.path.join(sb, "etc/systemd/system"), exist_ok=True)
with open(os.path.join(sb, "etc/sysctl.d/90-redmi2-memory.conf"), "w") as f:
    f.write("vm.swappiness = 100\n")
with open(os.path.join(sb, "etc/systemd/system/redmi2-charge-limit.service"), "w") as f:
    f.write("[Unit]\nDescription=charge\n")
with open(os.path.join(sb, "usr/local/sbin/redmi2-charge-limit"), "w") as f:
    f.write("#!/bin/sh\necho ok\n")
os.chmod(os.path.join(sb, "usr/local/sbin/redmi2-charge-limit"), 0o755)

rc, out = run(BACKUP, ["save", "t1"], sysroot=sb)
check("save 退出码 0", rc == 0, out)
check("备份文件生成", "已保存" in out, out)
tar_path = os.path.join(sb, "boot/backups/t1.tar.gz")
check("tar 在 /boot/backups", os.path.exists(tar_path), tar_path)

rc, out = run(BACKUP, ["list"], sysroot=sb)
check("list 能看到备份", "t1" in out, out)

rc, out = run(BACKUP, ["show", "t1"], sysroot=sb)
check("show 列出内容", "etc/sysctl.d/90-redmi2-memory.conf" in out, out)
check("show 包含 SNAPSHOT", "SNAPSHOT.txt" in out, out)
check("tar 内路径不含绝对前缀", "etc/systemd/system" in out and "tmp/" not in out, out)

# 破坏再恢复
with open(os.path.join(sb, "etc/sysctl.d/90-redmi2-memory.conf"), "w") as f:
    f.write("BROKEN\n")
with open(os.path.join(sb, "usr/local/sbin/redmi2-charge-limit"), "w") as f:
    f.write("BROKEN\n")
rc, out = run(BACKUP, ["restore", "t1"], sysroot=sb)
check("restore 退出码 0", rc == 0, out)
with open(os.path.join(sb, "etc/sysctl.d/90-redmi2-memory.conf")) as f:
    check("sysctl 内容恢复", f.read() == "vm.swappiness = 100\n")
with open(os.path.join(sb, "usr/local/sbin/redmi2-charge-limit")) as f:
    check("脚本内容恢复", "echo ok" in f.read())
check("恢复后权限保留 755",
      oct(os.stat(os.path.join(sb, "usr/local/sbin/redmi2-charge-limit")).st_mode & 0o777) == "0o755")
rc, out = run(BACKUP, ["list"], sysroot=sb)
check("restore 前自动做了快照", "pre-restore-" in out, out)

rc, out = run(BACKUP, ["clean"], sysroot=sb)
check("clean 默认 dry-run", "dry-run" in out, out)
rc, out = run(BACKUP, ["save"], sysroot=sb)
check("无名保存也能用", rc == 0 and "已保存" in out, out)
shutil.rmtree(sb, ignore_errors=True)

# =====================================================================
print("== C. redmi2-net（静态部分）==")
rc, out = run(NET, ["status"])
check("status 不崩", rc == 0, out)
rc, out = run(NET, ["info"])
check("info 不崩", rc == 0, out)
check("info 提到默认账号", "umeko" in out, out)
check("info 提到 webssh", "8888" in out, out)
# fix-wifi 配置内容（临时拦截写操作不现实，直接检查脚本里的常量）
with open(NET) as f:
    net_src = f.read()
check("fix-wifi 写 wifi.powersave = 2", "wifi.powersave = 2" in net_src)
check("ntp 用国内源", "ntp.aliyun.com" in net_src and "ntp.ntsc.ac.cn" in net_src)
check("ntp 有 fallback", "FallbackNTP" in net_src and "cn.pool.ntp.org" in net_src)

# =====================================================================
print("== D. redmi2-svc ==")
rc, out = run(SVC, ["list"])
check("list 退出码 0", rc == 0, out)
check("列表含 charge-limit", "charge-limit" in out, out)
check("列表含 zram", "zram" in out, out)
check("说明 charge-limit 是限充", "SMB1360" in out, out)
rc, out = run(SVC, ["up", "不存在的东西"])
check("未知服务被拒绝", rc != 0 and "未知服务" in out, out)
with open(SVC) as f:
    svc_src = f.read()
check("简写表含 charge", '"charge": "charge-limit"' in svc_src)
check("up 用 enable --now", '"enable", "--now"' in svc_src)
check("down 用 disable --now", '"disable", "--now"' in svc_src)

# =====================================================================
print("== E. redmi2-health（纯函数与渲染）==")
sys.path.insert(0, SCRIPTS)
import importlib.util
from importlib.machinery import SourceFileLoader
# 脚本没有 .py 后缀，必须显式给 loader，否则 spec 推断不出来
loader = SourceFileLoader("redmi2_health", HEALTH)
spec = importlib.util.spec_from_loader("redmi2_health", loader)
hm = importlib.util.module_from_spec(spec)
loader.exec_module(hm)

check("alerts 空数据不崩", hm.alerts({
    "cpu_temp_c": None, "battery": {}, "memory": {"available_mb": 500},
    "root": {}, "docker": None, "load": {}}) == [])
al = hm.alerts({"cpu_temp_c": 86, "battery": {"temp_c": 30},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("CPU 86°C（阈值+10）触发 bad", any(a[0] == "bad" for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 80, "battery": {"temp_c": 30},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("CPU 80°C 只到 warn（bad 要 85°C）", al and all(a[0] == "warn" for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 76, "battery": {"temp_c": 30},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("CPU 76°C 触发 warn", any(a[0] == "warn" for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 50, "battery": {"temp_c": 50},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("电池 50°C 触发 bad", any("电池温度" in a[1] for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 50, "battery": {"temp_c": 30},
                "memory": {"available_mb": 50}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("可用内存 50MB 触发 bad", any("可用内存" in a[1] for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 50, "battery": {"temp_c": 30},
                "memory": {"available_mb": 500}, "root": {"use_pct": 96, "free_gb": 0.2},
                "docker": None, "load": {"load1": 1}})
check("根分区 96% 触发 bad", any("根分区" in a[1] for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 50, "battery": {"temp_c": 30},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 20}})
check("负载 20 触发 warn", any("负载" in a[1] for a in al), str(al))
al = hm.alerts({"cpu_temp_c": 50, "battery": {"health": "Overheat"},
                "memory": {"available_mb": 500}, "root": {"use_pct": 50},
                "docker": None, "load": {"load1": 1}})
check("health=Overheat 触发 bad", any("Overheat" in a[1] for a in al), str(al))

# 渲染：构造完整数据
data = {
    "time": "2026-01-01T00:00:00+0800",
    "temps": [("msm8916:tsens-cpu0_1", 52.0), ("msm8916:tsens-gpu", 48.0)],
    "cpu_temp_c": 52.0,
    "battery": {"capacity": 80, "voltage_v": 4.05, "current_ma": 0,
                "temp_c": 30.0, "status": "Not charging", "health": "Good",
                "charge_full_mah": 2000, "charge_full_design_mah": 2200},
    "memory": {"total_mb": 1000, "available_mb": 400, "used_pct": 60.0,
               "swap_total_mb": 500, "swap_free_mb": 480,
               "zram_orig_mb": 300, "zram_compr_mb": 100, "zram_ratio": 3.0},
    "root": {"total_gb": 7.3, "used_gb": 2.0, "free_gb": 5.3, "use_pct": 27.4},
    "docker": {"use_pct": 30.0, "free_gb": 5.0},
    "load": {"load1": 0.5, "load5": 0.4, "load15": 0.3, "uptime_s": 90061.0,
             "cpu_mhz_max": 1200, "cpu_mhz_avg": 900},
    "watchdog": {"name": "watchdog0", "identity": "pm8916-wdt",
                 "timeout_s": 60, "state": "active"},
    "thermal_policy": [("cpu0-1-thermal", "step_wise")],
    "dirty_mb": 3.2,
}
txt, worst = hm.render(data)
check("渲染不崩", isinstance(txt, str) and len(txt) > 50)
check("渲染显示电池 80%", "80%" in txt, txt)
check("渲染显示电压", "4.05 V" in txt, txt)
check("渲染显示 zram 压缩比", "3.00x" in txt, txt)
check("渲染显示看门狗", "pm8916-wdt" in txt, txt)
check("渲染显示运行时长", "1d 1h" in txt, txt)
check("健康数据判为 ok", worst == "ok", worst)

data2 = dict(data)
data2["cpu_temp_c"] = 88.0
txt2, worst2 = hm.render(data2)
check("88°C 判为 bad", worst2 == "bad", worst2)
check("渲染出现告警文字", "CPU 温度" in txt2, txt2)

check("fmt_uptime 1d 1h 1m", hm.fmt_uptime(90060) == "1d 1h1m", hm.fmt_uptime(90060))
check("bar 边界", hm.bar(0) == "[" + "." * 20 + "]" and hm.bar(100) == "[" + "#" * 20 + "]")
check("bar None 安全", hm.bar(None) == "")

print()
if FAIL:
    print("失败 %d 项 / 共 %d 项：%s" % (len(FAIL), PASS + len(FAIL), ", ".join(FAIL)))
    sys.exit(1)
print("全部通过（%d 项）" % PASS)
