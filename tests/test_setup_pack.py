#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""redmi2-setup / 打包 / 发布 脚本级测试 + flash.sh 分区映射回归测试

重点回归三件事：
  1. flash.sh / flash.bat 的分区映射必须正确（bootfs -> system，不能是 boot）
  2. redmi2-setup 在缺命令/无网环境下必须优雅降级，不能崩
  3. redmi2-publish.sh 的无凭据降级路径能打印手动上传步骤

运行：python3 tests/test_setup_pack.py
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, ".."))
SCRIPTS = os.path.join(ROOT, "scripts")
FILES = os.path.join(ROOT, "files")
SETUP = os.path.join(SCRIPTS, "redmi2-setup")
FLASH = os.path.join(FILES, "flash.sh")
FLASHBAT = os.path.join(FILES, "flash.bat")
PUBLISH = os.path.join(SCRIPTS, "redmi2-publish.sh")
PACK = os.path.join(SCRIPTS, "redmi2-pack.sh")
INJECT = os.path.join(SCRIPTS, "redmi2-inject-image.sh")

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


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


def read_bat(p):
    """flash.bat 是 GBK 编码（中文 Windows 的 cmd 只认 GBK，UTF-8 会乱码
    并把中文片段当命令执行）。旧版用了 UTF-8 → 用户看到
    'heck' 不是内部或外部命令 之类的报错。这里按 GBK 读，读不到再退回 UTF-8。"""
    raw = open(p, "rb").read()
    for enc in ("gbk", "utf-8"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("gbk", "replace")


def sh(cmd, args=None, timeout=120, env=None):
    e = dict(os.environ)
    if env:
        e.update(env)
    return subprocess.run([cmd] + (args or []), capture_output=True, text=True,
                          timeout=timeout, env=e)


def bash_syntax(path):
    return sh("bash", ["-n", path]).returncode == 0


# ====================================================================
print("\n=== 1. flash.sh 分区映射（回归：bootfs 必须刷 system）===")

sh_txt = read(FLASH)
bat_txt = read_bat(FLASHBAT)

# 抽出所有 `fastboot flash <分区> <文件>` 的映射
def mappings(txt):
    out = {}
    for part, img in re.findall(r"fastboot flash\s+(\w+)\s+([\w.\-]+\.img)", txt):
        out.setdefault(part, set()).add(img)
    return out

msh = mappings(sh_txt)
mbat = mappings(bat_txt)

check("flash.sh: lk2nd -> boot", "lk2nd-msm8916.img" in msh.get("boot", set()), str(msh))
check("flash.sh: bootfs -> system", "bootfs.img" in msh.get("system", set()), str(msh))
check("flash.sh: rootfs -> userdata", "rootfs.img" in msh.get("userdata", set()), str(msh))
check("flash.sh: 绝不把 bootfs 刷进 boot", "bootfs.img" not in msh.get("boot", set()), str(msh))
check("flash.sh: 绝不把 rootfs 刷进 system", "rootfs.img" not in msh.get("system", set()), str(msh))

check("flash.bat: lk2nd -> boot", "lk2nd-msm8916.img" in mbat.get("boot", set()), str(mbat))
check("flash.bat: bootfs -> system", "bootfs.img" in mbat.get("system", set()), str(mbat))
check("flash.bat: rootfs -> userdata", "rootfs.img" in mbat.get("userdata", set()), str(mbat))
check("flash.bat: 绝不把 bootfs 刷进 boot", "bootfs.img" not in mbat.get("boot", set()), str(mbat))

# 两脚本映射必须一致
check("两个刷机脚本映射一致", msh == mbat, f"{msh} vs {mbat}")

check("flash.sh 语法正确", bash_syntax(FLASH))
check("flash.bat 非空且含 pause（不会闪退）", "pause" in bat_txt.lower() and len(bat_txt) > 500)

# --- 回归: flash.bat 必须 GBK 编码 + CRLF ---
# 中文 Windows 的 cmd 按 GBK 读 .bat；旧版用 UTF-8/LF，用户会看到
#   'heck' 不是内部或外部命令 / '鍦ㄥ埛' 不是内部或外部命令
# 这类乱码报错，刷机脚本在中途就断了。
_raw_bat = open(FLASHBAT, "rb").read()
try:
    _raw_bat.decode("gbk")
    _gbk_ok = True
except UnicodeDecodeError:
    _gbk_ok = False
check("flash.bat 能用 GBK 解码（中文 Windows 不乱码）", _gbk_ok)
check("flash.bat 不含 UTF-8 BOM", not _raw_bat.startswith(b"\xef\xbb\xbf"))
check("flash.bat 用 CRLF 换行", _raw_bat.count(b"\r\n") > 50
      and _raw_bat.count(b"\n") == _raw_bat.count(b"\r\n"))
# 用了 GBK 就不该再 chcp 65001（会把已经正确的 GBK 输出再解释成 UTF-8）
check("flash.bat 不切 65001 码页", b"chcp 65001" not in _raw_bat)

check("flash.sh 支持 --rootfs-only", "--rootfs-only" in sh_txt)
check("flash.sh 有 lk2nd 模式检测", "is_lk2nd" in sh_txt and "max-fetch-size" in sh_txt)
check("flash.sh 校验 SHA256SUMS", "sha256sum -c" in sh_txt)
check("flash.sh 全片刷写前会等设备", "wait_device" in sh_txt)

# --- v2.3 流程回归：同一个 fastboot 会话把三个分区一起刷 ---
# v2.2 要求"先原厂刷 boot → 重启按住音量下进 lk2nd → 再刷 system/userdata"。
# 但 lk2nd 在红米 2 上不画菜单/文字，屏幕全绿全黑都正常，用户只能盲按；
# 且 lk2nd 起不来时第二阶段永远 waiting for device。v2.3 改成单会话刷完。
check("flash.sh 单会话刷：先等设备再一次刷完", "wait_device" in sh_txt
      and sh_txt.index("fastboot flash boot") < sh_txt.index("fastboot flash userdata"))
check("flash.sh 不再要求重启去按音量下进 lk2nd", "wait_lk2nd" not in sh_txt
      and "第 2 阶段" not in sh_txt)
check("flash.sh 检测到 lk2nd 模式会跳过 boot", "skip" in sh_txt or "跳过 boot" in sh_txt)
check("flash.sh 说明 lk2nd 下 boot 偏移（512K）会写坏引导",
      "512" in sh_txt and "偏移" in sh_txt)
check("flash.sh 提示屏幕不能当判据（绿/白/黑都正常）",
      "不会" in sh_txt and ("绿" in sh_txt or "黑" in sh_txt))
check("flash.bat 单会话刷（无 wait_lk2nd 两阶段）", "wait_lk2nd" not in bat_txt
      and "第 2 阶段" not in bat_txt)
check("flash.bat 也判断 lk2nd 并跳过 boot",
      "getvar max-fetch-size" in bat_txt and "skip_boot" in bat_txt)
check("flash.bat 提示屏幕不能当判据", "屏幕不能当判据" in bat_txt)

# --- v2.3 回归：is_lk2nd 不能只看 "max-fetch-size" 子串 ---
# AOSP fastboot 对未知变量打印的是
#   getvar:max-fetch-size FAILED (remote: 'unknown variable')
# 里面同样含 max-fetch-size，v2.1/v2.2 会把它误判成 lk2nd，进而在原厂
# fastboot 下走错误分支。必须匹配到取值成功的格式 "max-fetch-size: <值>"。
_m = re.search(r"is_lk2nd\(\) \{(.*?)\n\}", sh_txt, re.S)
_body = _m.group(1) if _m else ""
check("is_lk2nd 要求冒号后有值（不是裸子串匹配）",
      "max-fetch-size: " in _body and "*max-fetch-size*" not in _body, _body[:200])
check("flash.bat 的 is_lk2nd 也要带值匹配",
      "max-fetch-size: 0x" in bat_txt)

# --- v2.3 文案：不许再声称 lk2nd 会显示画面/菜单 ---
check("flash.sh 不再说'出现 lk2nd 画面'", "lk2nd 画面" not in sh_txt)
check("flash.bat 不再说'出现 lk2nd 画面'", "lk2nd 画面" not in bat_txt)

# ====================================================================
print("\n=== 2. redmi2-pack.sh 产物与分区 ===")

pack_txt = read(PACK)
check("pack 复制 bootfs 为 system 目标（flash.sh 在内）", "bootfs.img" in pack_txt)
check("pack 包含 flash.sh", "flash.sh" in pack_txt)
check("pack 包含 flash.bat", "flash.bat" in pack_txt)
check("pack 写入 SHA256SUMS", "SHA256SUMS" in pack_txt)
check("pack 语法正确", bash_syntax(PACK))
check("pack 会转 sparse", "img2simg.py" in pack_txt)
check("pack 调 inject 脚本", "redmi2-inject-image.sh" in pack_txt)

check("inject 脚本写入 redmi2-setup", "redmi2-setup" in read(INJECT))
check("inject 语法正确", bash_syntax(INJECT))

# ====================================================================
print("\n=== 3. redmi2-setup 行为 ===")

check("setup 存在且可执行", os.path.isfile(SETUP) and os.access(SETUP, os.X_OK))
check("setup 语法正确（py_compile）",
      sh("python3", ["-m", "py_compile", SETUP]).returncode == 0)

r = sh("python3", [SETUP, "check"], timeout=120)
check("setup check 退出码 0", r.returncode == 0, f"rc={r.returncode} {r.stderr[:150]}")
check("setup check 输出含三大块",
      all(k in r.stdout for k in ("WiFi", "限充", "优化")), r.stdout[:200])
check("setup check 不因缺命令崩溃（无 Traceback）",
      "Traceback" not in (r.stdout + r.stderr))

r = sh("python3", [SETUP, "--yes"], timeout=180,
       env={"PATH": "/usr/bin:/bin"})
check("setup --yes 无 Traceback", "Traceback" not in (r.stdout + r.stderr),
      (r.stdout + r.stderr)[-300:])
check("setup --yes 输出结果汇总", "结果汇总" in r.stdout, r.stdout[-200:])
check("setup --yes 列出待处理项", "需要人工处理" in r.stdout or "全部完成" in r.stdout)

# --skip-docker 生效
r = sh("python3", [SETUP, "--yes", "--skip-docker"], timeout=180,
       env={"PATH": "/usr/bin:/bin"})
check("--skip-docker 时 Docker 被跳过", "已按 --skip-docker 跳过" in r.stdout,
      r.stdout[-300:])

# 源码含关键步骤
st = read(SETUP)
for key in ("redmi2-net", "redmi2-optimize", "redmi2-install-docker",
            "redmi2-charge-limit", "redmi2-health"):
    check(f"setup 调用 {key}", key in st)
check("setup 用 MUDA=1 国内源装 Docker", "MUDA" in st and "skip-docker" not in st.split("MUDA")[0][-50:])
check("setup 幂等说明", "幂等" in st)
check("setup 非 root 会警告", "不是 root" in st)

# ====================================================================
print("\n=== 4. redmi2-publish.sh 行为 ===")

pub = read(PUBLISH)
check("publish 语法正确", bash_syntax(PUBLISH))
check("publish 用 Release 附件（>100MB 不能进 git）", "release" in pub.lower())
check("publish 支持 gh CLI", "gh release" in pub)
check("publish 支持 GH_TOKEN", "GH_TOKEN" in pub and "GITHUB_TOKEN" in pub)
check("publish 有 --dry-run", "--dry-run" in pub)
check("publish 有 --asset-only", "--asset-only" in pub)
check("publish 无凭据时打印手动步骤", "手动上传只需 3 步" in pub)
check("publish 会校验包内 SHA256SUMS", "SHA256SUMS" in pub)
check("publish 检查 2GB 上限", "2000000000" in pub)
check("publish 检查 100MB 分界", "100000000" in pub)
check("publish notes 放包旁边（不会被 trap 删）",
      'NOTES="$(dirname "$PKG")' in pub)

# 实际跑 dry-run（不传任何 token）
r = sh("bash", [PUBLISH, "--dry-run"], timeout=180,
       env={"PATH": "/usr/bin:/bin", "GH_TOKEN": "", "GITHUB_TOKEN": ""})
check("publish --dry-run 退出码 0", r.returncode == 0, f"rc={r.returncode} {r.stderr[:200]}")
check("publish --dry-run 打印将要执行的动作", "将执行" in r.stdout, r.stdout[-200:])

# 无凭据降级：需要真实包存在才走到那一步；没有就跳过
# HOME 也要隔离 —— 否则 gh 会读到真实 ~/.config/gh/hosts.yml 的登录态，
# 测试就从"无凭据"变成"已登录"，这条降级路径反而测不到。
PKG = os.path.abspath(os.path.join(ROOT, "..", "out", "redmi2-wt88047-ubuntu2404-pkg.tar.gz"))
if os.path.isfile(PKG):
    nohome = tempfile.mkdtemp(prefix="nohome-")
    r = sh("bash", [PUBLISH, "--asset-only", "--tag", "v9.9-test"], timeout=300,
           env={"PATH": "/usr/bin:/bin:/usr/local/bin", "HOME": nohome,
                "GH_TOKEN": "", "GITHUB_TOKEN": ""})
    check("publish 无凭据：退出码 0", r.returncode == 0, f"rc={r.returncode}")
    check("publish 无凭据：给出手动上传 3 步",
          "手动上传只需 3 步" in r.stdout and "releases/new" in r.stdout,
          r.stdout[-300:])
    check("publish 无凭据：打印 sha256", "sha256:" in r.stdout)
    # 清理生成的 notes
    note = os.path.join(os.path.dirname(PKG), "RELEASE-v9.9-test.md")
    if os.path.isfile(note):
        os.remove(note)
    shutil.rmtree(nohome, ignore_errors=True)
else:
    print("  SKIP  publish 无凭据实测（包不在 ../out/）")

# ====================================================================
print("\n=== 5. 文档一致性 ===")

rm = read(os.path.join(FILES, "redmi2-README.md"))
check("手机端 README 提到 redmi2-setup", "redmi2-setup" in rm)
check("手机端 README 分区表正确（bootfs -> system）",
      "system" in rm and "bootfs.img" in rm)
check("手机端 README 说明 --rootfs-only", "rootfs-only" in rm)

check("flash.sh 提示 redmi2-setup", "redmi2-setup" in sh_txt)
check("flash.bat 提示 redmi2-setup", "redmi2-setup" in bat_txt)

print()
if FAIL:
    print("失败 %d 项 / 共 %d 项：%s" % (len(FAIL), PASS + len(FAIL), ", ".join(FAIL)))
    sys.exit(1)
print("全部通过（%d 项）" % PASS)
