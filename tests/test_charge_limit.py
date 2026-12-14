#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""redmi2-charge-limit 的逻辑测试：用模拟寄存器验证行为，不接触硬件。

运行：python3 tests/test_charge_limit.py
"""
import json
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "scripts", "redmi2-charge-limit")
FAIL = []


def run(state, *args, hi=None, lo=None, temp=None):
    """在给定模拟状态下执行脚本，返回 (rc, stdout, 新状态)。

    temp: 电池温度（°C）。给了就写进模拟状态（脚本的 SimBackend 会读它
    的 temp 字段）；不给则删掉该字段，模拟"读不到温度"。
    """
    env = dict(os.environ)
    env["REDMI2_SIM"] = state
    env["LOG"] = os.devnull
    if hi:
        env["HI"] = str(hi)
    if lo:
        env["LO"] = str(lo)
    if temp is not None:
        with open(state) as f:
            st0 = json.load(f)
        st0["temp"] = int(round(temp * 10))   # sysfs 单位是 0.1°C
        with open(state, "w") as f:
            json.dump(st0, f)
    p = subprocess.run([sys.executable, SCRIPT] + list(args),
                       capture_output=True, text=True, env=env)
    with open(state) as f:
        return p.returncode, p.stdout + p.stderr, json.load(f)


def newstate(**kw):
    fd, path = tempfile.mkstemp(suffix=".json")
    os.close(fd)
    st = {"regs": {"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, "capacity": 50}
    st.update(kw)
    with open(path, "w") as f:
        json.dump(st, f)
    return path


def mv(reg_val):
    return 3460 + (reg_val & 0x7F) * 10


def reg(st, name):
    v = st["regs"][name]
    return v if isinstance(v, int) else int(v, 16)


def check(name, cond, detail=""):
    print(("  PASS  " if cond else "  FAIL  ") + name + (("  <- " + detail) if not cond else ""))
    if not cond:
        FAIL.append(name)


print("== 1. apply conservative：4350mV -> 4000mV，不碰 0x42 ==")
s = newstate()
rc, out, st = run(s, "apply", "conservative")
check("退出码 0", rc == 0, out)
check("0x15 = 4000mV", mv(reg(st, "0x15")) == 4000, st["regs"]["0x15"])
check("0x42 保持不变 0x03", reg(st, "0x42") == 0x03, st["regs"]["0x42"])

print("== 2. apply balanced / stock ==")
s = newstate()
rc, out, st = run(s, "apply", "balanced")
check("4100mV", mv(reg(st, "0x15")) == 4100, st["regs"]["0x15"])
rc, out, st = run(s, "apply", "stock")
check("恢复 4350mV", mv(reg(st, "0x15")) == 4350, st["regs"]["0x15"])

print("== 3. 无效档位应报错退出 ==")
s = newstate()
rc, out, st = run(s, "apply", "turbo")
check("非零退出", rc != 0, str(rc))

print("== 4. 保留 0x15 的 bit7（其它功能位不能被清掉）==")
s = newstate(regs={"0x15": 0xD9, "0x42": 0x03, "0x13": 0x04})
rc, out, st = run(s, "apply", "conservative")
v = reg(st, "0x15")
check("bit7 仍为 1", v & 0x80, hex(v))
check("电压部分 = 4000mV", mv(v) == 4000, hex(v))

print("== 5. auto：80% 停充，且保留 OTG bit0 ==")
s = newstate(capacity=80)
rc, out, st = run(s, "auto")
m = reg(st, "0x42")
check("充电位被清", not (m & 0x02), hex(m))
check("OTG bit0 保留", m & 0x01, hex(m))

print("== 6. auto：79% 不动（迟滞区间内）==")
s = newstate(capacity=79)
rc, out, st = run(s, "auto")
check("0x42 保持 0x03", reg(st, "0x42") == 0x03, st["regs"]["0x42"])

print("== 7. auto：75% 恢复充电 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x04}, capacity=75)
rc, out, st = run(s, "auto")
check("充电位被置回", reg(st, "0x42") & 0x02, reg(st, "0x42"))

print("== 8. 阈值可用环境变量改（HI=60 LO=55）==")
s = newstate(capacity=60)
rc, out, st = run(s, "auto", hi=60, lo=55)
m = reg(st, "0x42")
check("60% 即停充", not (m & 0x02), hex(m))

print("== 9. stop / resume 只动 bit1 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x04})
rc, out, st = run(s, "stop")
check("stop 后仍停", not (reg(st, "0x42") & 0x02))
rc, out, st = run(s, "resume")
check("resume 后 0x03（OTG 未被误置/清）", reg(st, "0x42") == 0x03, hex(reg(st, "0x42")))

print("== 10. restore 回到原厂 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x04})
rc, out, st = run(s, "restore")
check("4350mV", mv(reg(st, "0x15")) == 4350)
check("充电开启", reg(st, "0x42") & 0x02)

print("== 11. check 输出可读且数值正确 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x03, "0x13": 0x00}, capacity=76)
rc, out, st = run(s, "check")
check("显示 4000 mV", "4000 mV" in out, out)
check("显示 900 mA（idx0 翻倍）", "900 mA" in out, out)
check("显示 enabled", "enabled" in out, out)
check("显示 76 %", "76 %" in out, out)

print("== 12. 无电量文件时 auto 不崩 ==")
s = newstate(capacity=None)
rc, out, st = run(s, "auto")
check("退出码 0", rc == 0, out)
check("给出提示", "读不到电量" in out, out)

print("== 13. auto 停充时同时硬件禁用自动再充（0x07 bit2）==")
s = newstate(capacity=82)
rc, out, st = run(s, "auto")
misc = reg(st, "0x07")
check("bit2 被置 1", misc & 0x04, hex(misc))
check("其它位保留（0x11 -> 0x15）", misc == 0x15, hex(misc))

print("== 14. 恢复原厂时把自动再充打开 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x00, "0x07": 0x15}, capacity=50)
rc, out, st = run(s, "restore")
check("bit2 被清 0", not (reg(st, "0x07") & 0x04), hex(reg(st, "0x07")))
check("0x07 回到 0x11", reg(st, "0x07") == 0x11, hex(reg(st, "0x07")))
check("0x42 恢复 0x03", reg(st, "0x42") == 0x03, hex(reg(st, "0x42")))

print("== 15. 低电量恢复充电时不强改自动再充位 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x00, "0x07": 0x11}, capacity=70)
rc, out, st = run(s, "auto")
check("0x07 保持 0x11", reg(st, "0x07") == 0x11, hex(reg(st, "0x07")))
check("充电位恢复", reg(st, "0x42") & 0x02, hex(reg(st, "0x42")))

print("== 16. 显式开关自动再充 ==")
s = newstate()
rc, out, st = run(s, "disable-auto-recharge")
check("disable 后 bit2=1", reg(st, "0x07") & 0x04, hex(reg(st, "0x07")))
rc, out, st = run(s, "enable-auto-recharge")
check("enable 后 bit2=0", not (reg(st, "0x07") & 0x04), hex(reg(st, "0x07")))

print("== 17. check 显示自动再充状态 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x00, "0x07": 0x15}, capacity=82)
rc, out, st = run(s, "check")
check("显示 auto-recharge disabled", "auto-recharge  : disabled" in out, out)

print("== 18. 电池高温：强制停充 + 关自动再充 + 降浮充电压 ==")
s = newstate(regs={"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, capacity=55)
rc, out, st = run(s, "auto", temp=46.0)
check("退出码 0", rc == 0, out)
check("充电位被清（停充）", not (reg(st, "0x42") & 0x02), hex(reg(st, "0x42")))
check("自动再充被禁（bit2=1）", reg(st, "0x07") & 0x04, hex(reg(st, "0x07")))
check("浮充电压降到 3.9V", mv(reg(st, "0x15")) == 3900, str(mv(reg(st, "0x15"))))
check("OTG bit0 保留（0x42 原为 0x03 -> 0x01）", reg(st, "0x42") & 0x01, hex(reg(st, "0x42")))
check("日志提到高温保护", "触发高温保护" in out, out)

print("== 19. 高温的优先级高于低电量：55% 也停充 ==")
s = newstate(regs={"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, capacity=20)
rc, out, st = run(s, "auto", temp=50.0)
check("低电量也停充", not (reg(st, "0x42") & 0x02), hex(reg(st, "0x42")))

print("== 20. 临界温度 45°C 触发 ==")
s = newstate(regs={"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, capacity=55)
rc, out, st = run(s, "auto", temp=45.0)
check("45.0°C 触发保护", not (reg(st, "0x42") & 0x02), hex(reg(st, "0x42")))

print("== 21. 温度正常（44.9°C）走常规电量策略 ==")
s = newstate(regs={"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, capacity=30)
rc, out, st = run(s, "auto", temp=44.9)
check("30% 时保持充电", reg(st, "0x42") & 0x02, hex(reg(st, "0x42")))
check("浮充电压没有被改成 3.9V", mv(reg(st, "0x15")) == 4350, str(mv(reg(st, "0x15"))))

print("== 22. 读不到温度时不影响原有逻辑 ==")
s = newstate(regs={"0x15": 0x59, "0x42": 0x03, "0x13": 0x04, "0x07": 0x11}, capacity=82)
rc, out, st = run(s, "auto")
check("82% 正常停充", not (reg(st, "0x42") & 0x02), hex(reg(st, "0x42")))
check("没有高温日志", "触发高温保护" not in out, out)

print("== 23. check 显示电池温度 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x00, "0x07": 0x15}, capacity=82)
rc, out, st = run(s, "check", temp=33.5)
check("显示 33.5 °C", "33.5" in out and "batt temp" in out, out)

print("== 24. 高温保护可被 restore 撤回 ==")
s = newstate(regs={"0x15": 0x36, "0x42": 0x01, "0x13": 0x00, "0x07": 0x15}, capacity=55)
rc, out, st = run(s, "restore")
check("浮充回 4350", mv(reg(st, "0x15")) == 4350, str(mv(reg(st, "0x15"))))
check("充电恢复", reg(st, "0x42") & 0x02, hex(reg(st, "0x42")))
check("自动再充恢复", not (reg(st, "0x07") & 0x04), hex(reg(st, "0x07")))

print()
if FAIL:
    print("失败 %d 项：%s" % (len(FAIL), ", ".join(FAIL)))
    sys.exit(1)
print("全部通过")
