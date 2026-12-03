#!/usr/bin/env bash
# 把可公开的文件从本仓库（私有开发仓）单向同步到公开发布仓的工作目录。
#
#   bash tools/sync-public.sh [目标目录]      默认 /data/r8500-openwrt-public
#
# 规则：
#   * 只拷 ALLOW 列表里的路径；private/、images/、backup/、openwrt*/、blob 明文永不拷。
#   * 板级 blob 只以 blobs.tar.gz.gpg 出现；口令取自 private/blob-passphrase.txt，
#     没有就生成一个随机口令写进去（该文件随备份包保存，不要提交）。
#   * 目标目录为空则 git init；已有 .git 则校验 remote 指向公开发布仓，防止误推开发仓。
#   * 本脚本不 commit、不 push；最后打印建议命令，由你确认后执行。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
DEST=${1:-/data/r8500-openwrt-public}
PUBLIC_REPO="r8500-openwrt"
BLOBS="$ROOT/package/r8500-firmware/files/lib/firmware/brcm"
PASS_FILE="$ROOT/private/blob-passphrase.txt"

ALLOW=(
  .gitattributes .gitignore README.md
  build.sh r8500.seed r8500.packages feeds.lock
  extract_blobs.py requirements.txt
  package/r8500-firmware/Makefile
  package/r8500-defaults
  tools/gen-ota-manifest.py tools/gen-pages.py tools/sync-public.sh tools/make-backup.sh
  docs/发布与在线升级方案.md docs/备份与还原.md
)

# --- 目标目录安全检查 -------------------------------------------------------
if [ -d "$DEST/.git" ]; then
  url=$(git -C "$DEST" remote get-url origin 2>/dev/null || true)
  if [ -z "$url" ]; then
    # 还没配远端：补上公开发布仓地址（只改本地配置，不联网）
    git -C "$DEST" remote add origin "git@github.com:yangziran/$PUBLIC_REPO.git"
    echo "==> 已设置 origin = git@github.com:yangziran/$PUBLIC_REPO.git（尚未推送）"
  else
    case "$url" in
      *"$PUBLIC_REPO"*) ;;
      *) echo "!! $DEST 已是 git 仓库，但 origin=$url 不像公开发布仓（应含 $PUBLIC_REPO），中止" >&2; exit 1 ;;
    esac
  fi
elif [ -e "$DEST" ] && [ -n "$(ls -A "$DEST" 2>/dev/null)" ]; then
  echo "!! $DEST 非空且不是 git 仓库，中止（避免覆盖别人的东西）" >&2; exit 1
fi
mkdir -p "$DEST"
[ -d "$DEST/.git" ] || git -C "$DEST" init -q -b main

# --- 同步文件 ---------------------------------------------------------------
for p in "${ALLOW[@]}"; do
  [ -e "$ROOT/$p" ] || { echo "!! 缺少 $p" >&2; exit 1; }
  mkdir -p "$DEST/$(dirname "$p")"
  rm -rf "${DEST:?}/$p"
  cp -a "$ROOT/$p" "$DEST/$p"
done
mkdir -p "$DEST/.github/workflows"
cp -a "$ROOT/tools/public-workflows/." "$DEST/.github/workflows/"

# README 里提到的开发仓私有文档（项目纪要等）不在公开发布仓；补一段说明避免悬空引用
cat >> "$DEST/README.md" <<'EOF'

---

## 关于本仓库

这是 **R8500 自构建固件的公开发布仓**：内容由维护者的私有开发仓单向同步
（`tools/sync-public.sh`），GitHub Actions 在这里编译通用版镜像、发布 Release
与 GitHub Pages 下载站，并提供「系统 → 在线升级」。开发仓里的个人版配置、
`private/` 覆盖层、构建记录（`docs/项目纪要.md`）等不进入本仓库；
README 中提到的这些路径属于开发仓。板级无线 blob 以 `blobs.tar.gz.gpg`
加密存放，由 Actions 用 Secret 解开，不公开明文。
EOF

# --- blob：只放加密包 -------------------------------------------------------
if [ ! -s "$PASS_FILE" ]; then
  mkdir -p "$ROOT/private"
  head -c 24 /dev/urandom | base64 | tr -d '\n' > "$PASS_FILE"
  chmod 600 "$PASS_FILE"
  echo "==> 已生成新的 blob 口令：$PASS_FILE（记得随备份保存，并设为 GitHub Secret BLOB_PASSPHRASE）"
fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
tar czf - -C "$BLOBS" brcmfmac4366b-pcie.netgear,r8500.bin brcmfmac4366c-pcie.netgear,r8500.bin \
  | gpg --batch --yes --pinentry-mode loopback --passphrase-file "$PASS_FILE" \
        --symmetric --cipher-algo AES256 -o "$DEST/blobs.tar.gz.gpg"
# 往返校验：解出来的两个文件必须与原文件逐字节一致
gpg --batch --yes --pinentry-mode loopback --passphrase-file "$PASS_FILE" -d "$DEST/blobs.tar.gz.gpg" 2>/dev/null \
  | tar xzf - -C "$tmp"
for b in brcmfmac4366b-pcie.netgear,r8500.bin brcmfmac4366c-pcie.netgear,r8500.bin; do
  cmp -s "$BLOBS/$b" "$tmp/$b" || { echo "!! blob 加解密往返不一致：$b" >&2; exit 1; }
done

# --- 泄漏检查：明文 blob / 私有目录绝不允许出现 ------------------------------
leak=$(find "$DEST" -path "$DEST/.git" -prune -o -type f \( -name '*.bin' -o -path '*private/*' -o -name '*.chk' -o -name '*.trx' \) -print)
[ -z "$leak" ] || { echo "!! 公开发布仓里出现不该有的文件：" >&2; echo "$leak" >&2; exit 1; }

cat <<EOF
==> 已同步到 $DEST
    文件：$(git -C "$DEST" status --porcelain | wc -l) 项变更；blob 加密包 $(du -h "$DEST/blobs.tar.gz.gpg" | cut -f1)
    口令：$PASS_FILE（明文只在本机）

下一步（确认后自己执行，本脚本不碰远端）：
  cd $DEST
  git add -A && git commit -m "R8500 自构建固件：公开发布仓初始提交"
  # 建仓（二选一）：
  gh repo create yangziran/$PUBLIC_REPO --public --source . --push
  # 或在网页建一个同名空仓库，然后：git remote add origin git@github.com:yangziran/$PUBLIC_REPO.git && git push -u origin main
  # 设置解密口令（在本仓库目录执行，口令不会出现在命令行历史里）：
  gh secret set BLOB_PASSPHRASE --repo yangziran/$PUBLIC_REPO < "$PASS_FILE"
  # 然后到 Actions → Release R8500 → Run workflow（suffix 填 r8500-defaults 的 PKG_RELEASE）
EOF
