#!/usr/bin/env bash
# 生成备份包：仓库配置 + 脚本 + 私有覆盖层 + 本机辅助脚本（不含源码树与镜像）。
#
#   bash tools/make-backup.sh                    默认：配置/脚本/私有层/辅助脚本/SSH 密钥
#   INCLUDE_IMAGES=1 bash tools/make-backup.sh   连 images/ 下四个变体目录一起打包（约 400 MB）
#   INCLUDE_SSH=0    bash tools/make-backup.sh   不带 ~/.ssh 里路由器专用密钥
#   INCLUDE_TOOLS=0  bash tools/make-backup.sh   不带 /tmp/opencode 辅助脚本
#   TOOLS_SRC=/path  bash tools/make-backup.sh   辅助脚本所在目录（默认 /tmp/opencode）
#
# 输出：backup/r8500-self-build-backup-<时间>.tar.gz 与同名 .sha256（目录已 gitignore）。
# 安全：包含 private/（密码、ZeroTier 私钥、FRP 令牌）、SSH 私钥与板级 blob，是明文归档，
#       权限 600；拷到移动存储前先加密：gpg -c <包> （见 docs/备份与还原.md）。
# 本脚本只读仓库，不改任何文件；可在构建进行中运行。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"
umask 077

INCLUDE_IMAGES=${INCLUDE_IMAGES:-0}
INCLUDE_SSH=${INCLUDE_SSH:-1}
INCLUDE_TOOLS=${INCLUDE_TOOLS:-1}
TOOLS_SRC=${TOOLS_SRC:-/tmp/opencode}
IMAGE_DIRS="24.10.8 24.10.8-personal 25.12.6 25.12.6-personal"
TOOL_FILES="release.sh release24.sh verify-v18.sh verify-router.sh flash.sh postflash.py
            killbuild.sh build-v18.sh fwserve.sh ota-probe.sh ota-probe2.sh"

git rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo "!! 必须在仓库内运行" >&2; exit 1; }

STAMP=$(date +%Y%m%d-%H%M)
OUT_DIR="$ROOT/backup"
ARCHIVE="$OUT_DIR/r8500-self-build-backup-$STAMP.tar.gz"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/r8500-backup.XXXXXX")
LIST="$WORK.list"
trap 'rm -rf "$WORK" "$LIST"' EXIT
mkdir -p "$OUT_DIR" "$WORK/repo" "$WORK/tools/reference"

# 1) 仓库文件 = 跟踪文件 + 未跟踪且未忽略的文件 + 明确需要但被 .gitignore 忽略的
#    （private/ 私有覆盖层、package/r8500-firmware 下的板级 blob）。
{
  git ls-files -z                       # 含工作区里已删除但仍在索引中的文件
  git ls-files -z --others --exclude-standard
  find private -type f -print0 2>/dev/null || true
  find package/r8500-firmware/files/lib/firmware/brcm -type f -name '*.bin' -print0 2>/dev/null || true
} | grep -zv '^backup/' | sort -zu \
  | while IFS= read -r -d '' f; do [ -e "$f" ] && printf '%s\0' "$f"; true; done > "$LIST"
tar --null --no-recursion -T "$LIST" -cf - --transform='s,^,repo/,' | tar -xf - -C "$WORK"

# 2) git 状态快照：未提交改动、最近提交、完整历史（含 HEAD 之前的所有提交）
git status --short > "$WORK/repo/_git_status.txt" 2>/dev/null || true
git diff --binary HEAD > "$WORK/repo/_git_diff_tracked.patch" 2>/dev/null || true
git log --oneline -n 30 > "$WORK/repo/_git_log.txt" 2>/dev/null || true
git bundle create "$WORK/repo-history.bundle" --all >/dev/null 2>&1 || echo "!! git bundle 失败（不影响其余内容）" >&2

# 3) 本机辅助脚本（默认在 /tmp/opencode，重启会丢，所以必须进备份）
if [ "$INCLUDE_TOOLS" = 1 ] && [ -d "$TOOLS_SRC" ]; then
  for f in $TOOL_FILES; do
    [ -f "$TOOLS_SRC/$f" ] && cp -p "$TOOLS_SRC/$f" "$WORK/tools/"
  done
  # 参考资料：sbwml/builder 的工作流与 r4s 构建脚本存档（公开内容，用于在线升级设计对照）
  for f in "$TOOLS_SRC"/sbwml-*.yml "$TOOLS_SRC"/r4s_*.sh; do
    [ -f "$f" ] && cp -p "$f" "$WORK/tools/reference/"
  done
fi

# 4) 路由器专用 SSH 密钥（辅助脚本按固定文件名引用）
if [ "$INCLUDE_SSH" = 1 ]; then
  mkdir -p "$WORK/ssh"
  for f in r8500_opencode r8500_opencode.pub known_hosts_r8500; do
    [ -f "$HOME/.ssh/$f" ] && cp -p "$HOME/.ssh/$f" "$WORK/ssh/"
  done
fi

# 5) 可选：当前四个变体的发布产物
if [ "$INCLUDE_IMAGES" = 1 ] && [ -d images ]; then
  for d in $IMAGE_DIRS; do
    [ -d "images/$d" ] || continue
    mkdir -p "$WORK/images/$d"
    cp -p "images/$d"/* "$WORK/images/$d/"
  done
fi

# 6) 包内说明 + 清单 + 归档
cat > "$WORK/README.txt" <<EOF
R8500 自维护固件 —— 配置/脚本备份包（$(date +%F)）

  repo/                 仓库全部文件（含未提交改动）、private/ 私有覆盖层、板级 blob
  repo/_git_*           打包时的 git 状态；repo-history.bundle 为完整提交历史
  tools/                本机辅助脚本（原在 /tmp/opencode，还原时复制回去）
  ssh/                  路由器专用 SSH 密钥
  MANIFEST.sha256       包内每个文件的校验和：sha256sum -c MANIFEST.sha256

操作说明：repo/docs/备份与还原.md（加密、换机还原、构建、校验、刷机）
!! 本包含密码、私钥、令牌，明文存放；拷走前先 gpg -c 加密。
EOF
( cd "$WORK" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z | xargs -0 sha256sum > MANIFEST.sha256 )
tar -C "$WORK" -czf "$ARCHIVE" --owner=0 --group=0 --numeric-owner --sort=name .
sha256sum "$ARCHIVE" > "$ARCHIVE.sha256"
chmod 600 "$ARCHIVE" "$ARCHIVE.sha256"

files=$(wc -l < "$WORK/MANIFEST.sha256")
size=$(du -h "$ARCHIVE" | cut -f1)
cat <<EOF
备份完成：$ARCHIVE
  大小 $size，$files 个文件
  校验 $(cut -c1-16 "$ARCHIVE.sha256")…  （完整值在同名 .sha256）
  内容 repo/（含 private/ 与板级 blob）、repo-history.bundle、tools/、ssh/
$( [ "$INCLUDE_IMAGES" = 1 ] && echo "  以及 images/ 四个变体" )
!! 明文包含密码/私钥/令牌，拷走前请加密：gpg -c "$ARCHIVE"
EOF
