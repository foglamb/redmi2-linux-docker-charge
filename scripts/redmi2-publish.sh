#!/bin/bash
# redmi2-publish — 把源码 + 刷机包一键发到 GitHub（git push + Release 附件）
#
# 为什么需要：刷机包 142MB，不能进 git 仓库（GitHub 单文件上限 100MB），
# 必须作为 **Release 附件** 上传（单附件上限 2GB）。
#
# 用法：
#   bash scripts/redmi2-publish.sh                    # 自动找包 + 推 + 发版
#   bash scripts/redmi2-publish.sh --tag v2.1         # 指定 tag
#   bash scripts/redmi2-publish.sh --dry-run          # 只看要做什么
#   bash scripts/redmi2-publish.sh --asset-only       # 只传附件（代码已推）
#
# 认证（任选其一，脚本会自动检测）：
#   1. gh auth login              → 已登录的 gh CLI（最省事）
#   2. export GH_TOKEN=ghp_...    → 个人访问令牌（需要 repo 权限）
#   3. export GITHUB_TOKEN=...
#
# 无凭据时脚本不会瞎报错，而是打印"手动上传"的完整步骤（网页点几下即可）。
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT=$(pwd)
REPO_SLUG=${REPO_SLUG:-foglamb/redmi2-linux-docker-charge}
TAG=""
DRY=0
ASSET_ONLY=0

while [ $# -gt 0 ]; do
	case "$1" in
		--tag) TAG=${2:?}; shift 2 ;;
		--dry-run) DRY=1; shift ;;
		--asset-only) ASSET_ONLY=1; shift ;;
		-h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
	esac
done

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33m  ! %s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31m  x %s\033[0m\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------- 1. 找产物
say "1/5 检查产物"
PKG=${PKG:-}
if [ -z "$PKG" ]; then
	for c in "$REPO_ROOT/../out/redmi2-wt88047-ubuntu2404-pkg.tar.gz" \
	         "$REPO_ROOT/out/redmi2-wt88047-ubuntu2404-pkg.tar.gz" \
	         "$REPO_ROOT/dist/redmi2-wt88047-ubuntu2404-pkg.tar.gz"; do
		[ -f "$c" ] && { PKG=$c; break; }
	done
fi
if [ -z "$PKG" ] || [ ! -f "$PKG" ]; then
	die "找不到刷机包。先跑：bash scripts/redmi2-pack.sh <官方zip> <固件tar.gz> ./out
    或指定：PKG=/path/to/包.tar.gz bash scripts/redmi2-publish.sh"
fi
PKG=$(cd "$(dirname "$PKG")" && pwd)/$(basename "$PKG")
PKG_NAME=$(basename "$PKG")
PKG_SIZE=$(stat -c%s "$PKG")
echo "  包：$PKG"
echo "  大小：$((PKG_SIZE/1048576)) MB"
[ "$PKG_SIZE" -lt 2000000000 ] || die "超过 GitHub Release 单附件 2GB 上限"
[ "$PKG_SIZE" -gt 100000000 ] && echo "  (超过 100MB —— 确认走 Release 而不是 git commit)"

# 校验包内 SHA256SUMS（解到临时目录验一遍再发）
say "2/5 校验包内容"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
tar xzf "$PKG" -C "$TMP"
if [ -f "$TMP/redmi2-package/SHA256SUMS" ]; then
	( cd "$TMP/redmi2-package" && sha256sum -c SHA256SUMS ) || die "包内镜像校验失败，别发出去"
else
	warn "包内没有 SHA256SUMS（跳过）"
fi
PKG_SHA=$(sha256sum "$PKG" | awk '{print $1}')
echo "  包 sha256：$PKG_SHA"

# ---------------------------------------------------------------- 2. 认证
say "3/5 检查 GitHub 认证"
AUTH=""
if [ -n "${GH_TOKEN:-}" ] || [ -n "${GITHUB_TOKEN:-}" ]; then
	AUTH="token"
	echo "  用环境变量里的 token"
elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
	AUTH="gh"
	echo "  用 gh CLI（已登录）"
else
	AUTH="none"
fi

# 仓库连通性（不改任何东西）
if [ "$AUTH" = "token" ]; then
	CODE=$(curl -sS -o /dev/null -w '%{http_code}' -H "Authorization: token ${GH_TOKEN:-${GITHUB_TOKEN}}" \
	       "https://api.github.com/repos/$REPO_SLUG" || echo 000)
elif [ "$AUTH" = "gh" ]; then
	CODE=$(gh api "repos/$REPO_SLUG" --jq .id >/dev/null 2>&1 && echo 200 || echo 000)
else
	CODE=$(curl -sS -o /dev/null -w '%{http_code}' "https://api.github.com/repos/$REPO_SLUG" || echo 000)
fi
echo "  仓库 API: HTTP $CODE"
[ "$CODE" = "200" ] || die "访问不到 $REPO_SLUG（仓库不存在 / 没权限 / 网络问题）"

# ---------------------------------------------------------------- 3. 版本号
if [ -z "$TAG" ]; then
	TAG="v2.1-$(date +%Y%m%d)"
fi
echo "  目标 tag：$TAG"

if [ "$DRY" = "1" ]; then
	say "dry-run：将执行"
	echo "  git push origin main"
	echo "  gh release create $TAG $PKG_NAME --title ... --notes-file ..."
	echo "  附件：$PKG_NAME ($((PKG_SIZE/1048576)) MB)  sha256=$PKG_SHA"
	exit 0
fi

# ---------------------------------------------------------------- 4. 推代码
if [ "$ASSET_ONLY" = "0" ]; then
	say "4/5 推送源码"
	if [ -n "$(git status --porcelain)" ]; then
		git add -A
		git -c user.name="${GIT_AUTHOR_NAME:-redmi2}" \
		    -c user.email="${GIT_AUTHOR_EMAIL:-redmi2@users.noreply.github.com}" \
		    commit -q -m "release $TAG" || true
	fi
	if ! git push origin main 2>&1 | tail -3; then
		warn "git push 失败。常见原因："
		warn "  · 本机没有推送凭据（凭据助手/SSH key）"
		warn "  · 用 gh：gh auth setup-git 后再试"
		warn "  · 或用 token：git -c http.extraHeader=\"Authorization: Bearer \$GH_TOKEN\" push origin main"
		warn "源码没推上去也没关系，先继续传附件。"
	fi
else
	say "4/5 跳过推代码（--asset-only）"
fi

# ---------------------------------------------------------------- 5. 发 Release
say "5/5 创建 Release 并上传附件"

NOTES="$(dirname "$PKG")/RELEASE-$TAG.md"   # 放在包旁边，脚本退出后还在（手动上传要用）
cat > "$NOTES" <<EOF
## 红米 2 (wt88047) Ubuntu 24.04 + Docker + 防鼓包 —— 刷机包 $TAG

### 这一版修复（v2.3）

- **刷完绿屏 / 进不去系统**：官方 \`extlinux.conf\` 是 \`fdtdir /dtbs\`，需要 lk2nd
  按面板名挑 dtb；lk2nd 的 cont-splash 构建拿不到面板名 → \`dtb-files\` 为空 →
  extlinux 放弃启动。本版把 bootfs 里的 extlinux 改成
  \`fdt /dtbs/qcom/msm8916-wingtech-wt88047.dtb\`，彻底绕开匹配。
- **阶段二一直 \`waiting for device\`**：v2.2 要求重启后按音量下进 lk2nd 的 fastboot，
  但 lk2nd 在红米 2 上**不画菜单/文字**（屏幕绿/白/黑都正常）。本版改成
  **同一个 fastboot 会话一次刷完** boot / system / userdata，不用再进 lk2nd 的 fastboot。
- **原厂 fastboot 被误判成 lk2nd**：\`is_lk2nd()\` 原来只 grep \`max-fetch-size\`，
  原厂报 \`FAILED\` 时输出里也有这个词。现在必须匹配到 \`max-fetch-size: <值>\`。
- **已在 lk2nd 里时自动跳过 \`flash boot\`**（lk2nd 下 boot 被拆成 lk2nd[0~512K]+boot[512K 起]，
  此时 flash boot 会写到 512K 偏移把引导写坏）。

**最小修复**（不重下整包）：只取本 Release 的 \`bootfs.img\`，进 fastboot 后
\`fastboot flash system bootfs.img\` → \`fastboot reboot\`。

### 下载后怎么用

\`\`\`bash
tar xzf $PKG_NAME
cd redmi2-package
sha256sum -c SHA256SUMS      # 三个镜像应全部 OK
sudo bash flash.sh           # 或 Windows 双击 flash.bat
\`\`\`

**分区映射（别刷错）**

| 顺序 | 哪个 fastboot | 命令 | 写进 |
| --- | --- | --- | --- |
| ① | 原厂 | \`fastboot flash boot lk2nd-msm8916.img\` | boot |
| ② | 同上 | \`fastboot flash system bootfs.img\` | **system** |
| ③ | 同上 | \`fastboot flash userdata rootfs.img\` | userdata |

> 屏幕不能当判据：\`fastboot getvar max-fetch-size\` 带值 = 已在 lk2nd，FAILED = 原厂 fastboot。
> 若已在 lk2nd，跳过第 ① 步（脚本会自动判断）。

### 包内已预置

- 限充（SMB1360：4.00V 浮充 + ≥80% 停充 + ≤75% 恢复 + 45°C 强制停充）
- 低内存/eMMC 优化（zram、journald 内存化、noatime、看门狗、关无用定时器）
- 健康巡检 / 备份 / 网络 / 服务开关 / 一键初始化 \`redmi2-setup\`
- WiFi + modem 固件（/usr/lib/firmware，43 个文件）
- 中文使用说明：\`redmi2-help\`；\`README.md\` 第十一章有「刷机后绿屏 / 进不去系统」排查

### 首次开机

\`\`\`bash
redmi2-setup          # 一键做完全部初始化（幂等）
redmi2-health         # 看温度/电池/内存
\`\`\`

### 校验

\`\`\`text
$PKG_SHA  $PKG_NAME
\`\`\`

### 已知限制

- **内屏可能不亮**：主线内核没有 \`wingtech,wt88047-panel\` 驱动（红米 2 有 5 种屏）。
  验收看 USB：串口 ttyGS0/COMx（115200 免密）或 \`ssh umeko@192.168.100.1\`。
- **仅支持 wt88047**：bootfs 只引用 wt88047 的 dtb，vivo Y23L 不再适用。
- 无通话/短信/移动数据、无摄像头、无 GPU 加速；WiFi 仅 2.4GHz。
- 限充寄存器操作为源码推断，首次使用请跑 \`sudo redmi2-charge-limit check\` 确认。
EOF

if [ "$AUTH" = "gh" ]; then
	CODE=$(gh api "repos/$REPO_SLUG" --jq .id >/dev/null 2>&1 && echo 200 || echo 000)
else
	CODE=$(curl -sS -o /dev/null -w '%{http_code}' "https://api.github.com/repos/$REPO_SLUG" || echo 000)
fi
echo "  仓库 API: HTTP $CODE"
[ "$CODE" = "200" ] || die "访问不到 $REPO_SLUG（仓库不存在 / 没权限 / 网络问题）"

# ---------------------------------------------------------------- 3. 版本号
if [ -z "$TAG" ]; then
	TAG="v2.1-$(date +%Y%m%d)"
fi
echo "  目标 tag：$TAG"

if [ "$DRY" = "1" ]; then
	say "dry-run：将执行"
	echo "  git push origin main"
	echo "  gh release create $TAG $PKG_NAME --title ... --notes-file ..."
	echo "  附件：$PKG_NAME ($((PKG_SIZE/1048576)) MB)  sha256=$PKG_SHA"
	exit 0
fi

# ---------------------------------------------------------------- 4. 推代码
if [ "$ASSET_ONLY" = "0" ]; then
	say "4/5 推送源码"
	if [ -n "$(git status --porcelain)" ]; then
		git add -A
		git -c user.name="${GIT_AUTHOR_NAME:-redmi2}" \
		    -c user.email="${GIT_AUTHOR_EMAIL:-redmi2@users.noreply.github.com}" \
		    commit -q -m "release $TAG" || true
	fi
	if ! git push origin main 2>&1 | tail -3; then
		warn "git push 失败。常见原因："
		warn "  · 本机没有推送凭据（凭据助手/SSH key）"
		warn "  · 用 gh：gh auth setup-git 后再试"
		warn "  · 或用 token：git -c http.extraHeader=\"Authorization: Bearer \$GH_TOKEN\" push origin main"
		warn "源码没推上去也没关系，先继续传附件。"
	fi
else
	say "4/5 跳过推代码（--asset-only）"
fi

# ---------------------------------------------------------------- 5. 发 Release
say "5/5 创建 Release 并上传附件"

NOTES="$(dirname "$PKG")/RELEASE-$TAG.md"   # 放在包旁边，脚本退出后还在（手动上传要用）
cat > "$NOTES" <<EOF
## 红米 2 (wt88047) Ubuntu 24.04 + Docker + 防鼓包 —— 刷机包 $TAG

### 下载后怎么用

\`\`\`bash
tar xzf $PKG_NAME
cd redmi2-package
sha256sum -c SHA256SUMS      # 三个镜像应全部 OK
sudo bash flash.sh           # 或 Windows 双击 flash.bat
\`\`\`

**分区映射（别刷错）**

| 阶段 | fastboot | 命令 | 写进 |
| --- | --- | --- | --- |
| ① | 原厂 | \`fastboot flash boot lk2nd-msm8916.img\` | boot |
| ② | lk2nd | \`fastboot flash system bootfs.img\` | **system** |
| ③ | lk2nd | \`fastboot flash userdata rootfs.img\` | userdata |

### 包内已预置

- 限充（SMB1360：4.00V 浮充 + ≥80% 停充 + ≤75% 恢复 + 45°C 强制停充）
- 低内存/eMMC 优化（zram、journald 内存化、noatime、看门狗、关无用定时器）
- 健康巡检 / 备份 / 网络 / 服务开关 / 一键初始化 \`redmi2-setup\`
- WiFi + modem 固件（/usr/lib/firmware，43 个文件）
- 中文使用说明：\`redmi2-help\`

### 首次开机

\`\`\`bash
redmi2-setup          # 一键做完全部初始化（幂等）
redmi2-health         # 看温度/电池/内存
\`\`\`

### 校验

\`\`\`text
$PKG_SHA  $PKG_NAME
\`\`\`

### 已知限制

无通话/短信/移动数据、无摄像头、无 GPU 加速；WiFi 仅 2.4GHz。
限充寄存器操作为源码推断，首次使用请跑 \`sudo redmi2-charge-limit check\` 确认。
EOF

if [ "$AUTH" = "gh" ]; then
	if gh release view "$TAG" >/dev/null 2>&1; then
		echo "  Release $TAG 已存在，上传/覆盖附件"
		gh release upload "$TAG" "$PKG" --clobber
	else
		gh release create "$TAG" "$PKG" \
		   --title "红米 2 Linux 刷机包 $TAG" \
		   --notes-file "$NOTES"
	fi
	gh release view "$TAG" --json url --jq .url
elif [ "$AUTH" = "token" ]; then
	TOK=${GH_TOKEN:-${GITHUB_TOKEN}}
	# 1) 建 release（存在则取 upload_url）
	RESP=$(curl -sS -X POST \
	  -H "Authorization: token $TOK" \
	  -H "Accept: application/vnd.github+json" \
	  "https://api.github.com/repos/$REPO_SLUG/releases" \
	  -d "$(python3 - "$TAG" "$TAG" "$NOTES" <<'PY'
import json,sys
tag,title,notes=sys.argv[1],sys.argv[2],open(sys.argv[3]).read()
print(json.dumps({"tag_name":tag,"name":title,"body":notes,"draft":False,"prerelease":False}))
PY
)")
	UP=$(printf '%s' "$RESP" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("upload_url","").split("{")[0])' 2>/dev/null)
	if [ -z "$UP" ]; then
		# 可能已存在
		UP=$(curl -sS -H "Authorization: token $TOK" \
		  "https://api.github.com/repos/$REPO_SLUG/releases/tags/$TAG" \
		  | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d.get("upload_url","").split("{")[0])' 2>/dev/null)
	fi
	[ -n "$UP" ] || die "建 Release 失败：$(printf '%s' "$RESP" | head -c 300)"
	echo "  上传 $PKG_NAME ..."
	curl -sS -X POST \
	  -H "Authorization: token $TOK" \
	  -H "Content-Type: application/octet-stream" \
	  --data-binary @"$PKG" \
	  "$UP?name=$PKG_NAME&label=$PKG_NAME" \
	  | python3 -c 'import sys,json;d=json.load(sys.stdin);print("  上传结果:", d.get("state") or d.get("message"), d.get("browser_download_url",""))'
	echo "  Release 页：https://github.com/$REPO_SLUG/releases/tag/$TAG"
else
	cat <<EOF

  本机没有 GitHub 凭据，无法自动上传。**手动上传只需 3 步**：

  1) 打开 https://github.com/$REPO_SLUG/releases/new
  2) Tag 填 \`$TAG\`，标题填 \`红米 2 Linux 刷机包 $TAG\`，正文粘贴：
     $NOTES
  3) 把下面这个文件拖进 "Attach binaries"：
     $PKG
     （大小 $((PKG_SIZE/1048576)) MB；sha256 见下方）

  sha256: $PKG_SHA

  之后想自动化，二选一：
     gh auth login                       # 然后重跑本脚本
     export GH_TOKEN=ghp_xxx; bash scripts/redmi2-publish.sh
EOF
fi

say "完成"
echo "  仓库：https://github.com/$REPO_SLUG"
echo "  发布：https://github.com/$REPO_SLUG/releases/tag/$TAG"
echo "  包 sha256：$PKG_SHA"
