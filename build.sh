#!/usr/bin/env bash
# Build a self-maintained OpenWrt image for the Netgear R8500.
# Default output is BOTH flashable formats, no serial cable involved:
#   *-squashfs.chk   NETGEAR header (board id U12H334T00_NETGEAR) - stock Web
#                    UI, sysupgrade and nmrpflash all accept this
#   *-squashfs.trx   same image with the 58-byte NETGEAR header stripped -
#                    sysupgrade, mtd write, CFE TFTP
#
#   BRANCH=25.12  (default)  current release branch
#   BRANCH=24.10             maintenance-only branch (security/defect fixes)
#   MODE=flash|initramfs     initramfs = RAM-only image (requires serial + CFE)
#   CHECK_ONLY=1   ALLOW_FLASH=1   VERSION=v24.10.8   SRC=...   JOBS=8
#   SEED=/path/to/seed       (CI can append CONFIG_CCACHE=y to a seed copy)
#   MIRROR=cn|official       device-side opkg/apk feed host (default: Tsinghua TUNA)
#   THIRD_PARTY=0|1          build third-party apps from r8500.packages (default 1)
#   FEEDS=locked|latest      third-party feeds: exact commits from feeds.lock (default,
#                            reproducible) or branch tip via GitHub API (rewrites feeds.lock)
#   PERSONAL=0|1             overlay private/ (gitignored) into the image (default 0)
#   GH_PROXY=<prefix>|none   accelerator for the git-clone fallback of feed fetches
#   FRESH=1                  make clean first: rebuild the kernel and every package from
#                            source (toolchain kept), for release-grade images
#   FWVER=v25.12.7           firmware version written to /etc/r8500-release; the release
#                            workflow passes the tag (default: $VERSION, i.e. OpenWrt tag)
#   GOPROXY=<url>            Go module proxy (default goproxy.cn; releases' toolchains
#                            are too old for rolling Go packages, see GOTOOLCHAIN below)
#
# Host: native x86_64 GNU/Linux or WSL2. macOS is NOT supported (case-insensitive
# APFS + non-GNU toolchain). Keep the source tree under ~/ on WSL2, not /mnt/c/.
# See README.md before running. Docs: openwrt.org/docs/guide-developer/toolchain/install-buildsystem
set -euo pipefail

case "$(uname -s)" in
  Linux) ;;
  *)
    cat >&2 <<EOT
!! OpenWrt buildroot needs Linux: a case-sensitive filesystem and the GNU
   toolchain. Current host is $(uname -s); macOS (APFS) and Windows are not
   supported build hosts. Use a native Linux box, WSL2, a Linux VM, or:
     docker run -it -v "\$PWD":/build -w /build debian:trixie bash
   The blob extractor (extract_blobs.py) is pure Python and works anywhere;
   only the build itself needs Linux.
EOT
    exit 1 ;;
esac

ROOT="$(cd "$(dirname "$0")" && pwd)"
BRANCH="${BRANCH:-25.12}"
case "$BRANCH" in
  24.10)
    DEF_VERSION=v24.10.8; DEF_SRC="$ROOT/openwrt";     DEF_MODE=flash; TAG=" (maintenance)" ;;
  25.12)
    DEF_VERSION=v25.12.7; DEF_SRC="$ROOT/openwrt-2512-7"; DEF_MODE=flash; TAG= ;;
  *) echo "BRANCH must be 24.10 or 25.12" >&2; exit 1 ;;
esac

VERSION="${VERSION:-$DEF_VERSION}"
SRC="${SRC:-$DEF_SRC}"
MODE="${MODE:-$DEF_MODE}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"
SEED="${SEED:-$ROOT/r8500.seed}"
BLOBS="$ROOT/package/r8500-firmware/files/lib/firmware/brcm"
MAKEFILE="$SRC/target/linux/bcm53xx/image/Makefile"

# Release channel (see README):
#   releases   (default) build from the OpenWrt release tag, all third-party
#              packages, OTA page on when OTA_URL is given
#   minimal    same tag, THIRD_PARTY=0: no third-party feeds/plugins and no
#              OTA page (the OTA client itself comes from a third-party feed);
#              upgrades are manual flashes
#   snapshots  build from the openwrt-24.10 / openwrt-25.12 BRANCH TIP instead
#              of a tag (VERSION is overridden); the tree is reset to the tip
#              on every run, so use a scratch SRC locally. Dev channel:
#              image-verified but not hardware-tested.
CHANNEL="${CHANNEL:-releases}"
case "$CHANNEL" in
  releases) ;;
  minimal)  THIRD_PARTY=0 ;;
  snapshots)
    case "$BRANCH" in
      24.10) VERSION=openwrt-24.10 ;;
      25.12) VERSION=openwrt-25.12 ;;
    esac
    ;;
  *) echo "CHANNEL must be releases|minimal|snapshots" >&2; exit 1 ;;
esac

# Distro package feeds on the device. cn = Tsinghua TUNA mirror (China),
# official = downloads.openwrt.org. Written into the r8500-defaults package
# and applied once at first boot.
MIRROR="${MIRROR:-cn}"
case "$MIRROR" in
  cn)       MIRROR_HOST="mirrors.tuna.tsinghua.edu.cn/openwrt" ;;
  official) MIRROR_HOST="downloads.openwrt.org" ;;
  *) echo "MIRROR must be 'cn' or 'official'" >&2; exit 1 ;;
esac

# Online upgrade page (System -> OTA / 在线升级). OTA_URL is the address of the
# update manifest for this branch, e.g. https://<user>.github.io/<repo>/fw-25.12.json
# (format: {"netgear,r8500":[{"build_date","sha256sum","url","mirror":[...]}]}).
# Empty (default): luci-app-ota is NOT packed and no OTA page exists. When set,
# luci-app-ota is added, patched for this board (see 4c) and pointed at the
# manifest. BUILD_DATE is stamped into /etc/r8500-release and must equal the
# manifest's build_date; CI passes one value to both. Never list that file in a
# sysupgrade keep list, or the client would see every build as "newer".
OTA_URL="${OTA_URL:-}"
BUILD_DATE="${BUILD_DATE:-$(date +%s)}"
case "$OTA_URL" in ''|http://*|https://*) ;; *) echo "OTA_URL must be an http(s) URL" >&2; exit 1 ;; esac
case "$BUILD_DATE" in ''|*[!0-9]*) echo "BUILD_DATE must be epoch seconds" >&2; exit 1 ;; esac
# 固件版本号：默认直接用 OpenWrt 版本号（$VERSION，如 v25.12.7）；CI 可通过 FWVER 指定。
# 发布规则：首发跟 OpenWrt 版本号；同名重发删除旧 Release 再发（OTA 靠 BUILD_DATE 递增识别）。
R8500_RELEASE="${FWVER:-$VERSION}"

# Third-party software (passwall stack, mosdns, argon, small tools; selection
# informed by cooluc's published package list). THIRD_PARTY=0 skips the feeds and the package list.
THIRD_PARTY="${THIRD_PARTY:-1}"
case "$THIRD_PARTY" in 0|1) ;; *) echo "THIRD_PARTY must be 0 or 1" >&2; exit 1 ;; esac

# Third-party feed pinning. locked (default): exact commits from feeds.lock,
# bit-identical sources -> reproducible images. latest: branch tip via the
# GitHub API, feeds.lock rewritten so the bump shows up in git diff.
FEEDS="${FEEDS:-locked}"
case "$FEEDS" in locked|latest) ;; *) echo "FEEDS must be 'locked' or 'latest'" >&2; exit 1 ;; esac
LOCK="$ROOT/feeds.lock"

# GitHub accelerator prefix for the git-clone fallback (tarball downloads do
# not need it). GH_PROXY=none or empty clones directly. Example:
# GH_PROXY=https://ghfast.top
GH_PROXY="${GH_PROXY:-none}"
case "$GH_PROXY" in
  none|"") GH_ACCEL="" ;;
  *)       GH_ACCEL="${GH_PROXY%/}/" ;;
esac

# Go-based third-party packages (xray, mosdns, ...) fetch modules via
# proxy.golang.org by default, which is unreachable from CN networks.
# goproxy.cn also proxies the checksum database (/sumdb), so the default
# GOSUMDB keeps working - do NOT set GOSUMDB=off: toolchain modules
# (GOTOOLCHAIN=auto) refuse to download without checksum verification.
GOPROXY="${GOPROXY:-https://goproxy.cn,direct}"
export GOPROXY

case "$MODE" in
  initramfs|flash) ;;
  *) echo "MODE must be 'initramfs' or 'flash'" >&2; exit 1 ;;
esac

MODE_NOTE=
if [ "$MODE" = initramfs ]; then MODE_NOTE=" (RAM boot, no flash write)"; fi
FEEDS_NOTE=
if [ "$THIRD_PARTY" = 1 ]; then
  FEEDS_NOTE="$FEEDS ($(awk '!/^#/ && NF { printf "%s@%s ", $1, substr($4,1,7) }' "$ROOT/feeds.lock" 2>/dev/null))"
fi

cat <<EOT
==> R8500 build
    branch : $BRANCH$TAG
    version: $VERSION
    mode   : $MODE$MODE_NOTE
    source : $SRC
    jobs   : $JOBS
    mirror : $MIRROR_HOST (device package feeds, MIRROR=$MIRROR)
    3rdpty : $([ "$THIRD_PARTY" = 1 ] && echo "on (passwall/mosdns/argon/...)" || echo off)
    feeds  : ${FEEDS_NOTE:-n/a}
    github : ${GH_ACCEL:-direct}
EOT

if [ "$BRANCH" = 25.12 ]; then
  cat <<'EOT'
    Current release branch. Verified identical to 24.10: R8500 device
    definition, DEFAULT := n, upstream DTS, USB PHY modules, 4366
    firmware packages, and the sysupgrade rule
    "netgear,r8500 -> chk U12H334T00_NETGEAR".
    Hardware-verified: tri-band WiFi, USB power, 7 ports,
    WAN/DNS/frpc/LuCI, IPv6 relay cold-boot, OTA end-to-end.
    Branch admission policy: see README section 6.
EOT
fi

if [ "$MODE" = flash ] && [ "$BRANCH" = 25.12 ]; then
  cat <<'EOT'
    !! 25.12 writes NAND and replaces whatever runs now (bcm53xx sysupgrade
    !! is single-partition, there is no A/B fallback). Without a serial
    !! console there is no initramfs trial boot - this is a blind flash.
    !! Before continuing you MUST have, on a PC wired to LAN1:
    !!   nmrpflash + a KNOWN-GOOD .chk UNDER 32 MiB
    !!   (cooluc minimal 24.10.2 = 19.38 MiB, or stock 1.0.2.128 = 31.15 MiB)
    !! nmrpflash is the ONLY way back if the new image does not boot.
EOT
  if [ "${ALLOW_FLASH:-}" = 1 ]; then
    echo "    ALLOW_FLASH=1 set, skipping prompt"
  elif [ -t 0 ]; then
    read -r -p "    Type YES to continue: " confirm
    [ "$confirm" = YES ] || { echo aborted; exit 1; }
  else
    echo "!! non-interactive shell: set ALLOW_FLASH=1 to confirm" >&2
    exit 1
  fi
fi

# 1. Source tree. The two branches use separate trees so they never pollute
#    each other. Clone by tag; tags v24.10.8 / v25.12.7 both exist upstream.
#    CHANNEL=snapshots uses the branch tip instead: an existing tree is
#    fetched + reset to the tip on every run (tracked files only; feeds.local
#    and the r8500-* package copies are untracked and survive).
if [ ! -e "$SRC/.git" ]; then   # -e: 也接受 git worktree（.git 是文件）
  # CI 的 actions/cache 会先把 dl/ 恢复到 $SRC/openwrt/dl（早于本脚本存在），
  # 而 git clone 拒绝非空目标目录——首次全量缓存命中时必踩。先把 dl 整目录
  # 挪走，clone 完成后再放回：下载缓存不丢，后续 make download 直接复用。
  stash=""
  if [ -d "$SRC" ] && [ -n "$(ls -A "$SRC" 2>/dev/null)" ]; then
    echo "==> $SRC 已存在但不是源码树（应为缓存恢复的 dl），挪开 dl 后重新 clone"
    stash=$(mktemp -d)
    mv "$SRC/dl" "$stash/dl" 2>/dev/null || true
    rm -rf "$SRC"
    mkdir -p "$SRC"
  fi
  echo "==> cloning OpenWrt $VERSION"
  git clone --depth=1 -b "$VERSION" https://github.com/openwrt/openwrt.git "$SRC"
  if [ -n "$stash" ]; then
    mv "$stash/dl" "$SRC/dl" 2>/dev/null || true
    rm -rf "$stash"
    echo "    dl 缓存已放回 $SRC/dl"
  fi
elif [ "$CHANNEL" = snapshots ]; then
  echo "==> snapshot: resetting $SRC to the tip of $VERSION"
  git -C "$SRC" fetch --depth=1 origin "$VERSION"
  git -C "$SRC" reset --hard FETCH_HEAD >/dev/null
  git -C "$SRC" clean -fdq target/linux/bcm53xx 2>/dev/null || true
  echo "    now at $(git -C "$SRC" rev-parse --short HEAD) ($(git -C "$SRC" log -1 --format=%cd --date=short))"
else
  echo "==> reusing existing source tree"
  have="$(git -C "$SRC" describe --tags --always 2>/dev/null || echo unknown)"
  if [ "$have" != "$VERSION" ]; then
    cat >&2 <<EOT
!! existing source tree is at '$have', expected '$VERSION'
   $SRC
   Remove that directory, or set VERSION=$have (or SRC=...) to use it.
EOT
    exit 1
  fi
  echo "    $have (matches $VERSION)"
fi

if [ ! -f "$MAKEFILE" ]; then
  echo "!! $MAKEFILE not found - is $SRC a complete OpenWrt tree?" >&2
  exit 1
fi

# 2. Make the R8500 profile selectable. Verified: 'DEFAULT := n' occurs
#    exactly once in image/Makefile (24.10 line 516 / 25.12 line 532), inside
#    Device/netgear_r8500. Image Builder has no r8500 profile because of this.
count=$(grep -c '^[[:space:]]*DEFAULT := n' "$MAKEFILE" || true)
count=${count:-0}
echo "==> DEFAULT := n occurrences: $count"
if [ "$count" -gt 0 ]; then
  [ "$count" -eq 1 ] || { echo "unexpected DEFAULT := n count; inspect manually" >&2; exit 1; }
  sed -i '/^[[:space:]]*DEFAULT := n[[:space:]]*$/d' "$MAKEFILE"
  if grep -q '^[[:space:]]*DEFAULT := n' "$MAKEFILE"; then
    echo "!! sed did not remove 'DEFAULT := n' from $MAKEFILE" >&2
    echo "   The line may have changed format; inspect it manually." >&2
    exit 1
  fi
  echo "    removed"
fi

# 3. Board-specific proprietary blobs (shared by both branches).
#    Extracted from cooluc's final 24.10.2 image; version-independent.
if [ ! -f "$BLOBS/brcmfmac4366b-pcie.netgear,r8500.bin" ] ||
   [ ! -f "$BLOBS/brcmfmac4366c-pcie.netgear,r8500.bin" ]; then
  echo "!! board-specific blobs missing. Run: python3 extract_blobs.py" >&2
  exit 1
fi
rm -rf "$SRC/package/r8500-firmware"
cp -a "$ROOT/package/r8500-firmware" "$SRC/package/"

# 3b. First-boot defaults package (zh_CN UI, Wi-Fi on, LAN 192.168.2.1 +
#     upstream-conflict guard). The mirror host is injected here so the same
#     package serves both feed formats (opkg /etc/opkg/distfeeds.conf and
#     apk /etc/apk/repositories.d/distfeeds.list - both embed the upstream
#     host, so a plain host substitution covers either branch).
rm -rf "$SRC/package/r8500-defaults"
cp -a "$ROOT/package/r8500-defaults" "$SRC/package/"
sed -i "s|__MIRROR_HOST__|$MIRROR_HOST|" \
  "$SRC/package/r8500-defaults/files/etc/uci-defaults/99-r8500-defaults"

# The menu override is shared by both branches, but a few upstream specs differ:
# on 24.10 the DHCP page depends on dnsmasq only (no odhcpd) and the Routes page
# has no fs dependency. LuCI re-evaluates node.satisfied from the LAST spec that
# touched the node, so carrying the 25.12 shapes into 24.10 would both fail the
# verify script and risk showing a page whose backend is absent. Normalize the
# two entries in the 24.10 tree only.
if [ "$BRANCH" = 24.10 ]; then
  python3 - "$SRC/package/r8500-defaults/files/usr/share/luci/menu.d/zzz-r8500-menu.json" <<'PYJSON'
import json, sys
p = sys.argv[1]
d = json.load(open(p, encoding='utf-8'))
dhcp = d.get('admin/network/dhcp')
if dhcp is not None:
    dhcp.setdefault('depends', {})['fs'] = {'/usr/sbin/dnsmasq': 'executable'}
routes = d.get('admin/status/routes')
if routes is not None and isinstance(routes.get('depends'), dict):
    routes['depends'].pop('fs', None)
with open(p, 'w', encoding='utf-8') as f:
    json.dump(d, f, ensure_ascii=False, indent='\t')
    f.write('\n')
PYJSON
  echo "    menu: 24.10 depends normalized (dhcp=dnsmasq, routes=no fs)"
fi

# 3c. Personal image (PERSONAL=1): overlay private/ (gitignored) into the
#     image root via the buildroot "files/" mechanism. Everything under
#     private/etc/ lands in the ROM - your own network/wireless/shadow/
#     zerotier identity. The universal defaults skip WiFi/LAN setup when the
#     private overlay already provides them (see 99-r8500-defaults).
#     files/ is OWNED by build.sh: a universal build always removes it, so a
#     personal overlay can never leak into an image meant to be public.
PERSONAL="${PERSONAL:-0}"
case "$PERSONAL" in 0|1) ;; *) echo "PERSONAL must be 0 or 1" >&2; exit 1 ;; esac
rm -rf "$SRC/files"
if [ "$PERSONAL" = 1 ]; then
  if [ ! -d "$ROOT/private/etc" ]; then
    echo "!! PERSONAL=1 but $ROOT/private/etc does not exist" >&2
    echo "   (private/ is gitignored - restore it from your own backup)" >&2
    exit 1
  fi
  mkdir -p "$SRC/files"
  cp -a "$ROOT/private/." "$SRC/files/"
  # 目录权限归一 755：umask 002 下 mkdir 出来的是 775（组可写），dropbear 会
  # 逐级检查 authorized_keys 的父目录权限，组可写即拒收公钥（v4 个人版实测踩中）。
  find "$SRC/files" -type d -exec chmod 755 {} +
  echo "    personal: overlaying private/ into the image"
fi

# 3e. OTA stamp + manifest address. /etc/r8500-release is rewritten for every
#     build (BUILD_DATE must be unique per build); the placeholder __OTA_URL__
#     in 99-r8500-defaults becomes the manifest address (empty = no OTA page).
#     Both variants get the same public manifest: a personal image OTA-upgrades
#     to the public image and keeps/restores its own config by hand.
VARIANT=universal; [ "$PERSONAL" = 1 ] && VARIANT=personal
printf 'BUILD_DATE=%s\nR8500_RELEASE=%s\nR8500_BRANCH=%s\nR8500_VARIANT=%s\nR8500_CHANNEL=%s\n' \
  "$BUILD_DATE" "$R8500_RELEASE" "$BRANCH" "$VARIANT" "$CHANNEL" \
  > "$SRC/package/r8500-defaults/files/etc/r8500-release"
# OTA 客户端来自第三方 feed：minimal（THIRD_PARTY=0）不带 OTA 页，地址置空
OTA_ENABLED=0
[ -n "$OTA_URL" ] && [ "$THIRD_PARTY" = 1 ] && OTA_ENABLED=1
[ -n "$OTA_URL" ] && [ "$THIRD_PARTY" = 0 ] && \
  echo "    OTA: 忽略 OTA_URL（CHANNEL=minimal 不含第三方 feed，升级请手动刷机）"
OTA_URL_EFFECTIVE=""; [ "$OTA_ENABLED" = 1 ] && OTA_URL_EFFECTIVE="$OTA_URL"
sed -i "s|__OTA_URL__|$OTA_URL_EFFECTIVE|" \
  "$SRC/package/r8500-defaults/files/etc/uci-defaults/99-r8500-defaults"
if [ "$OTA_ENABLED" = 1 ]; then
  echo "    OTA: luci-app-ota + manifest $OTA_URL (BUILD_DATE=$BUILD_DATE, $VARIANT, $CHANNEL)"
else
  echo "    OTA: off (channel=$CHANNEL)"
fi

# 3d. Third-party feeds. feeds.conf replaces feeds.conf.default, so start from
#     a copy of it. Order matters: with duplicate package names, feeds install
#     picks the FIRST feed in this file (mosdns feed wins over small-package's
#     older copy).
if [ "$THIRD_PARTY" = 1 ]; then
  # github.com git clones are heavily throttled on CN networks, while plain
  # HTTPS GETs to codeload.github.com (tarballs) work. Each feed is fetched
  # as a tarball of an EXACT COMMIT and registered as a local src-cpy feed:
  #   FEEDS=locked (default) commit from feeds.lock  -> bit-identical sources,
  #                                               reproducible images
  #   FEEDS=latest          branch tip via GitHub API, lock file rewritten
  # The cached copy is reused as long as its marker matches the wanted commit
  # (FEEDS / LOCK are validated at the top of the script).
  gh_tip() {   # repo branch -> commit sha (api.github.com is reachable where git clones stall)
    python3 - "$1" "$2" <<'PY'
import json, sys, urllib.request
repo, branch = sys.argv[1:3]
req = urllib.request.Request(f"https://api.github.com/repos/{repo}/commits/{branch}",
                             headers={"User-Agent": "r8500-self-build"})
with urllib.request.urlopen(req, timeout=60) as r:
    print(json.load(r)["sha"])
PY
  }
  lock_get() { awk -v n="$1" '$1==n{print $4}' "$LOCK" 2>/dev/null; }
  lock_set() {   # name repo branch sha - rewrite that line, keep comments and order
    local tmp="$LOCK.tmp"
    { [ -f "$LOCK" ] && awk -v n="$1" '$1!=n' "$LOCK"
      printf '%-13s %-26s %-7s %s  %s\n' "$1" "$2" "$3" "$4" "$(date +%F)"; } > "$tmp" && mv "$tmp" "$LOCK"
  }
  fetch_feed() {
    local name="$1" repo="$2" branch="$3"
    local dir="$SRC/feeds.local/$name"
    local marker="$SRC/feeds.local/.fetched-$name"
    local locked sha
    locked="$(lock_get "$name")"
    if [ "$FEEDS" = latest ] || [ -z "$locked" ]; then
      sha="$(gh_tip "$repo" "$branch")" || { echo "!! cannot resolve $repo@$branch" >&2; return 1; }
      [ -n "$locked" ] && [ "$sha" != "$locked" ] && \
        echo "    $name: bump ${locked:0:12} -> ${sha:0:12}"
      [ -z "$locked" ] && echo "    $name: new lock -> ${sha:0:12}"
    else
      sha="$locked"
    fi
    if [ -d "$dir" ] && [ -f "$marker" ] && [ "$(cat "$marker")" = "$sha" ]; then
      echo "    $name: reuse cached copy @${sha:0:12}"
      return 0
    fi
    rm -rf "$dir" "$marker"
    mkdir -p "$dir"
    local url="https://codeload.github.com/${repo}/tar.gz/$sha"
    local i tgz="$SRC/feeds.local/.fetch-$name.tar.gz"
    rm -f "$tgz"
    for i in 1 2 3; do
      if wget -q --timeout=300 -O "$tgz" "$url" &&
         tar -xzf "$tgz" -C "$dir" --strip-components=1; then
        rm -f "$tgz"
        echo "$sha" > "$marker"
        lock_set "$name" "$repo" "$branch" "$sha"
        echo "    $name <- tarball $repo@${sha:0:12}"
        return 0
      fi
      rm -f "$tgz"
      echo "    $name: tarball attempt $i failed, retrying"
      sleep 8
    done
    echo "    $name <- git clone fallback $repo@$branch"
    if git clone --depth 1 -b "$branch" "${GH_ACCEL}https://github.com/${repo}" "$dir"; then
      sha="$(git -C "$dir" rev-parse HEAD)"
      echo "$sha" > "$marker"
      lock_set "$name" "$repo" "$branch" "$sha"
      return 0
    fi
    echo "!! could not fetch third-party feed $name" >&2
    return 1
  }
  mkdir -p "$SRC/feeds.local"
  fetch_feed mosdns_luci   sbwml/luci-app-mosdns v5   || exit 1
  fetch_feed zerotier_luci zhengmz/luci-app-zerotier master || exit 1
  fetch_feed small         kenzok8/small-package main || exit 1
  # zhengmz's repo is a single LuCI package spread across the feed ROOT
  # (Makefile/luasrc/po/root). This buildroot's feed indexer cannot parse a
  # root-level package: it glues the trailing "#call BuildPackage ... OpenWrt
  # buildroot signature" comment into its file list and the index dies
  # ("target pattern contains no %"), so the feed gets ignored and small's
  # lean luci-app-zerotier ships /etc/init.d/zerotier that clashes with the
  # zerotier daemon. Move the package into a proper subdirectory (also
  # swallowing the stray README-only luci-app-zerotier/ dir).
  if [ -f "$SRC/feeds.local/zerotier_luci/Makefile" ]; then
    mkdir -p "$SRC/feeds.local/zerotier_luci/luci-app-zerotier.new"
    mv "$SRC"/feeds.local/zerotier_luci/Makefile \
       "$SRC"/feeds.local/zerotier_luci/luasrc \
       "$SRC"/feeds.local/zerotier_luci/po \
       "$SRC"/feeds.local/zerotier_luci/root \
       "$SRC/feeds.local/zerotier_luci/luci-app-zerotier.new/"
    rm -rf "$SRC/feeds.local/zerotier_luci/luci-app-zerotier"
    mv "$SRC/feeds.local/zerotier_luci/luci-app-zerotier.new" \
       "$SRC/feeds.local/zerotier_luci/luci-app-zerotier"
    echo "    zerotier_luci: restructured into luci-app-zerotier/"
  fi
  # src-cpy feed updates never wipe the scan cache (feeds/<name>.tmp); a stale
  # .files-packageinfo.mk from an earlier run keeps regenerating a broken
  # index. Clear it so every build rescans from scratch.
  rm -rf "$SRC/feeds/mosdns_luci.tmp" "$SRC/feeds/zerotier_luci.tmp" \
         "$SRC/feeds/small.tmp" "$SRC/feeds/netspeedtest.tmp"
  # small-package ships a few packages TWICE (mentohust in both mentohust/
  # and MentoHUST-OpenWrt-ipk/, natmap in luci-app-natmap/ and openwrt-natmap/).
  # Duplicate Kconfig symbols silently break `select`, leaving luci-app-X
  # installed without its daemon - which then fails at package/install.
  # sunpanel/ carries a Makefile that fails to parse in both branches
  # ("recipe commences before first target") and poisons feed index generation
  # even though we never select it.
  # luci-app-oaf also ships the ACL json that the appfilter daemon package
  # already provides - apk (25.12) treats that as a fatal overwrite conflict.
  rm -rf "$SRC/feeds.local/small/MentoHUST-OpenWrt-ipk" \
         "$SRC/feeds.local/small/openwrt-natmap" \
         "$SRC/feeds.local/small/sunpanel"
  # small-package 还有几组同名包各带两份定义，`feeds install -a` 选中哪份取决于
  # 目录遍历顺序（受文件系统影响）：本地与 CI、甚至 CI 的两次 run 之间都可能不同。
  # v1 首发的 CI 构建就因此先选中过 apk 不认的 small/vlmcsd（svn1113）而失败。
  # 固定保留补丁所依赖的那一份（other/lean、compat），删掉另一份，产物不再漂移。
  #   vlmcsd               -> other/lean/vlmcsd（1113-r3，apk 合法）
  #   luci-app-vlmcsd      -> other/lean/luci-app-vlmcsd（菜单与 uci-defaults 补丁的对象）
  #   luci-app-argon-config-> luci-theme-argon/compat/（与主题同版本的 3.2.0）
  #   luci-app-diskman     -> other/luci-app-diskman（菜单补丁的对象）
  rm -rf "$SRC/feeds.local/small/vlmcsd" \
         "$SRC/feeds.local/small/luci-app-vlmcsd" \
         "$SRC/feeds.local/small/luci-app-argon-config" \
         "$SRC/feeds.local/small/luci-app-diskman"
  rm -f  "$SRC/feeds.local/small/luci-app-oaf/root/usr/share/rpcd/acl.d/luci-app-oaf.json"
  cp "$SRC/feeds.conf.default" "$SRC/feeds.conf"
  cat >> "$SRC/feeds.conf" <<'EOF'
# ---- third-party (r8500 self-build): local copies, fetched as tarballs ----
# Sources live under feeds.local/ because `feeds update` on src-cpy does
# rm -rf feeds/<name> && cp -Rf <src> feeds/<name> - a self-referencing path
# would delete its own source. Duplicate package names resolve to the FIRST
# feed listed (mosdns feed wins over small-package's older mosdns copy).
src-cpy mosdns_luci feeds.local/mosdns_luci
src-cpy zerotier_luci feeds.local/zerotier_luci
src-cpy small feeds.local/small
EOF
fi

# 4. Feeds + config seed.
cd "$SRC"
echo "==> feeds update / install"
attempt=1
while ! ./scripts/feeds update -a; do
  [ "$attempt" -ge 3 ] && { echo "!! feeds update failed $attempt times" >&2; exit 1; }
  echo "    feeds update failed (attempt $attempt), retrying in 10s"
  attempt=$((attempt + 1))
  sleep 10
done
# Rebuild every feed symlink from scratch: `feeds install -a` skips packages
# that already have a symlink, so a stale link (e.g. luci-app-zerotier linked
# from small before the zerotier_luci feed was ever added) would shadow the
# higher-priority feed forever.
# 全新 clone（CI）没有 package/feeds 目录，先建出来否则 find 非零退出
mkdir -p "$SRC/package/feeds"
find "$SRC/package/feeds" -mindepth 2 -maxdepth 2 -type l -delete
./scripts/feeds install -a
# Rolling Go packages (mosdns, v2ray-plugin, ...) raise their go.mod past the
# Go version each release ships (24.10 = 1.23.x, 25.12 = 1.26.9 while some
# tips need 1.26.11). With GOTOOLCHAIN=auto the go tool fetches the exact
# toolchain it needs through GOPROXY - which build.sh already points at
# goproxy.cn, a mirror that also serves golang.org/toolchain modules.
if [ "$THIRD_PARTY" = 1 ] &&
   grep -q 'GOTOOLCHAIN=local' "$SRC/feeds/packages/lang/golang/golang-package.mk"; then
  sed -i 's/\bGOTOOLCHAIN=local\b/GOTOOLCHAIN=auto/' \
    "$SRC/feeds/packages/lang/golang/golang-package.mk"
  echo "==> golang: GOTOOLCHAIN local -> auto (needed toolchains via GOPROXY)"
fi
# 4a. 自签证书有效期到 9999-12-31（X.509 ASN.1 时间的上限，实质永不到期）。
#     nginx-util 默认只签 3 年（续期阈值仍是 397 天，但这么长的证书永远不触发）。
#     不能直接写"9999 年"：从 2026 年起算会超出 ASN.1 GeneralizedTime 的年份
#     上限 9999，openssl 会生成失败。按构建当天算出到 9999-12-31 的天数。
#     feeds update 会还原源码，所以每次构建都检查；天数变了才强制重编。
NGXUTIL="$SRC/feeds/packages/net/nginx-util/src/nginx-ssl-util.hpp"
if [ -f "$NGXUTIL" ]; then
  CERT_DAYS=$(python3 - <<'PYEOF'
from datetime import datetime, timezone
print((datetime(9999, 12, 31, 23, 59, 59, tzinfo=timezone.utc) - datetime.now(timezone.utc)).days)
PYEOF
)
  CERT_DAYS_NOW=$(sed -n 's/.*constexpr auto validity_days = \([0-9][0-9]*\);.*/\1/p' "$NGXUTIL")
  if [ "$CERT_DAYS_NOW" != "$CERT_DAYS" ]; then
    # 无论当前是上游表达式（3 * (365 + 31)）、旧的 36500 还是昨天算出的天数，
    # 整行替换成今天算出的值——本地树里 feeds update 不一定还原已打补丁的文件，
    # 只匹配上游表达式会跨天失效。
    sed -i -E "s/^([[:space:]]*constexpr auto validity_days = ).*;$/\1$CERT_DAYS;/" "$NGXUTIL"
    grep -Eq "constexpr auto validity_days = $CERT_DAYS;" "$NGXUTIL" || {
      echo "!! nginx-util 长期证书补丁未命中" >&2; exit 1; }
    rm -rf "$SRC"/build_dir/target-*/nginx-util-*
    echo "==> nginx: 自签证书到 9999-12-31（$CERT_DAYS 天，重编 nginx-util）"
  fi
fi

# LuCI "Save & Apply" always takes the rollback path and clamps the rollback
# timeout to >=90s in two places (header.ut and uci.uc), so a uci value of
# `luci.apply.rollback=0` never disables it: a client that cannot confirm in
# time (uwsgi hiccup, IP change, flaky WiFi) gets its changes silently reverted
# - "settings revert themselves after a few minutes". Patch uci.uc so that 0
# really means no rollback (rpcd apply with rollback:false) while the UI-side
# confirm window stays generous (>=1h) so confirm() never fails spuriously.
UCIUC="$SRC/feeds/luci/modules/luci-base/ucode/controller/admin/uci.uc"
# restore the pristine file first: earlier builds may have left an older
# (incomplete) patch behind, which would make the guard below skip the fix
git -C "$SRC/feeds/luci" checkout -- modules/luci-base/ucode/controller/admin/uci.uc 2>/dev/null || true
if grep -q 'timeout: max(timeout, 90),' "$UCIUC"; then
  sed -i -e 's/timeout: max(timeout, 90),/timeout: timeout,/' \
         -e 's/rollback: true$/rollback: timeout > 0/' \
         -e 's/timeout: time() + timeout/timeout: time() + max(timeout, 3600)/' \
         -e "s#\tif (!ubus_call('uci', 'confirm', { ubus_rpc_session: data.session }))#\tif (+(config?.apply?.rollback ?? 90) !== 0 \&\& !ubus_call('uci', 'confirm', { ubus_rpc_session: data.session }))#" \
     "$UCIUC"
  grep -q 'rollback: timeout > 0' "$UCIUC" && \
  grep -q "rollback ?? 90) !== 0 && !ubus_call" "$UCIUC" || {
    echo "!! luci uci.uc rollback patch did not apply cleanly" >&2; exit 1; }
  echo "==> luci: rollback=0 now really disables apply rollback (uci.uc patched)"
fi

# 4b. LuCI menu (user preference): the top bar keeps Status / System / Services /
#     Network only; entries are re-ordered so that what the router is used for
#     comes first. Two mechanisms:
#       * JSON-defined entries: usr/share/luci/menu.d/zzz-r8500-menu.json (shipped by
#         r8500-defaults) is merged last and overrides "order". Every entry there
#         carries the app's original "depends", because LuCI re-evaluates
#         node.satisfied from the LAST spec that touched the node - an override
#         without depends would make conditionally hidden pages appear.
#       * Lua-controller entries merge after all JSON, so their order/position is
#         patched here with sed (idempotent, asserted). ZeroTier and USB printer
#         move out of their own one-entry top menus ("VPN", "NAS"), Terminal /
#         Network Shares / USB printer move from Services to System.
MENU_CLEAN="package/r8500-defaults/clean"   # 构建戳每次都变，强制重编
# patch_ctrl <feed> <package> <file relative to the feed dir> <sed expr>... -- <must-contain> <label>
#   * src-cpy feeds (small, zerotier_luci): 'feeds update' copies feeds.local/<feed> to
#     feeds/<feed> BEFORE this runs and make compiles the copy, so patch the source
#     under feeds.local (persistent) and then sync the single file into the copy.
#   * git feeds (luci): the working tree is the source; restored from git every run.
#   A package whose source changed is forced to rebuild (make does not reliably
#   re-prepare a package just because a file under feeds/ changed).
patch_ctrl() {
  local feed=$1 pkg=$2 rel=$3; shift 3
  local args=(); while [ "$1" != "--" ]; do args+=("$1"); shift; done; shift
  local must=$1 label=$2 src cp
  if [ "$feed" = luci ]; then
    src="$SRC/feeds/luci/$rel"; cp="$src"
  else
    src="$SRC/feeds.local/$feed/$rel"; cp="$SRC/feeds/$feed/$rel"
  fi
  [ -f "$src" ] || { echo "!! luci menu patch: file not found: $src" >&2; exit 1; }
  [ -f "$cp" ] || { echo "!! luci menu patch: feed copy missing (feeds update not run?): $cp" >&2; exit 1; }
  if ! grep -qF -- "$must" "$src"; then
    sed -i "${args[@]}" "$src"
    grep -qF -- "$must" "$src" || { echo "!! luci menu patch '$label' did not apply cleanly to $src" >&2; exit 1; }
    case "$src" in *.lua)
      # a Lua controller with unbalanced parentheses takes the whole LuCI down (HTTP 500)
      local open close; open=$(tr -cd '(' < "$src" | wc -c); close=$(tr -cd ')' < "$src" | wc -c)
      [ "$open" = "$close" ] || { echo "!! luci menu patch '$label': unbalanced parentheses in $src" >&2; exit 1; } ;;
    esac
    echo "==> luci menu: $label"
  fi
  if [ "$feed" = luci ] || ! cmp -s "$src" "$cp"; then
    [ "$src" != "$cp" ] && cp -f "$src" "$cp"
    MENU_CLEAN="$MENU_CLEAN package/feeds/$feed/$pkg/clean"
  fi
}
# official luci feed: start from the pristine files each run (an older patch variant
# must never survive), so these two are always re-patched and rebuilt
git -C "$SRC/feeds/luci" checkout -- applications/luci-app-ttyd/root/usr/share/luci/menu.d/luci-app-ttyd.json \
                                        applications/luci-app-ksmbd/root/usr/share/luci/menu.d/luci-app-ksmbd.json 2>/dev/null || true
patch_ctrl luci luci-app-ttyd applications/luci-app-ttyd/root/usr/share/luci/menu.d/luci-app-ttyd.json \
  -e 's#"admin/services/ttyd#"admin/system/ttyd#g' -- '"admin/system/ttyd"' 'Terminal -> System'
patch_ctrl luci luci-app-ksmbd applications/luci-app-ksmbd/root/usr/share/luci/menu.d/luci-app-ksmbd.json \
  -e 's#"admin/services/ksmbd"#"admin/system/ksmbd"#' -- '"admin/system/ksmbd"' 'Network Shares -> System'
if [ "$THIRD_PARTY" = 1 ]; then
patch_ctrl zerotier_luci luci-app-zerotier luci-app-zerotier/luasrc/controller/zerotier.lua \
  -e '/entry({"admin", "vpn"}, firstchild()/d' \
  -e 's/{"admin", "vpn"/{"admin", "services"/g' \
  -e 's/"admin", "vpn", "zerotier"/"admin", "services", "zerotier"/g' \
  -e 's/_("ZeroTier"), 99)/_("ZeroTier"), 71)/' \
  -- 'entry({"admin", "services", "zerotier"}, alias("admin", "services", "zerotier", "general"), _("ZeroTier"), 71)' \
  'ZeroTier -> Services (no "VPN" top menu)'
patch_ctrl small luci-app-usb-printer luci-app-usb-printer/luasrc/controller/usb_printer.lua \
  -e '/entry({"admin", "nas"}, firstchild()/d' \
  -e 's/{"admin", "nas", "usb_printer"}/{"admin", "system", "usb_printer"}/' \
  -e 's/{"admin", "services", "usb_printer"}/{"admin", "system", "usb_printer"}/' \
  -e 's/_("USB Printer Server"), 50)/_("USB Printer Server"), 53)/' \
  -- '{"admin", "system", "usb_printer"}, cbi("usb_printer"), _("USB Printer Server"), 53)' \
  'USB printer -> System (no "NAS" top menu)'
patch_ctrl small luci-app-oaf luci-app-oaf/luasrc/controller/oaf.lua \
  -e 's/_("Parental Control"), 20)/_("Parental Control"), 60)/' -- '_("Parental Control"), 60)' 'Parental Control order'
patch_ctrl small luci-app-passwall luci-app-passwall/luasrc/controller/passwall.lua \
  -e 's/, _("Pass Wall"), -1)/, _("Pass Wall"), 70)/' -e 's/, nil, -1)$/, nil, 70)/' -- '_("Pass Wall"), 70)' 'Pass Wall no longer pinned first'
patch_ctrl small luci-app-vlmcsd other/lean/luci-app-vlmcsd/luasrc/controller/vlmcsd.lua \
  -e 's/_("KMS Server"), 100)/_("KMS Server"), 80)/' -- '_("KMS Server"), 80)' 'KMS order'
patch_ctrl small luci-app-wolplus luci-app-wolplus/luasrc/controller/wolplus.lua \
  -e 's/_("Wake on LAN"), 95)/_("Wake on LAN"), 82)/' -- '_("Wake on LAN"), 82)' 'Wake on LAN order'
patch_ctrl small luci-app-diskman other/luci-app-diskman/luasrc/controller/diskman.lua \
  -e 's/_("Disk Man"), 55)/_("Disk Man"), 51)/' -- '_("Disk Man"), 51)' 'DiskMan next to Mount Points'
# vlmcsd 的两份定义（small/vlmcsd 的 svn1113 版本与 other/lean/vlmcsd 的 1113 版本）
# 已在 feed 准备阶段去重，只保留 apk 认可的 other/lean 那份，无需再改版本号。
# vlmcsd 的出厂 uci-defaults 会往 WAN zone 加一条 tcp/1688 ACCEPT。本项目不运行
# KMS，这条规则既无用又把端口暴露在公网；首启脚本也会清旧配置里的同名规则。
patch_ctrl small luci-app-vlmcsd other/lean/luci-app-vlmcsd/root/etc/uci-defaults/luci-vlmcsd \
  -e '/^uci -q batch/,/^EOF$/c\# R8500: KMS 默认不运行，不向 WAN 放行 1688' \
  -- '# R8500: KMS 默认不运行，不向 WAN 放行 1688' 'KMS: drop WAN 1688 rule'
else
  echo "    minimal: 第三方 feed 不存在，跳过 small/zerotier 菜单补丁"
fi

# 4c. luci-app-ota (jjm2473, from the small feed): only packed when OTA_URL is set.
#     The stock script cannot run on this board as-is, so patch it here
#     (idempotent, asserted; sources under feeds.local + the src-cpy copy):
#       * `board_name` helper does not exist in this image -> read /tmp/sysinfo/board_name
#       * stock /etc/os-release has no BUILD_DATE -> source /etc/r8500-release (stamped in 3e)
#       * manifest check follows redirects (curl -kL) instead of failing on 301/302
#       * downloads carry `Accept: application/octet-stream` so a GitHub API asset
#         URL (https://api.github.com/repos/.../releases/assets/<id>) returns the
#         binary instead of its metadata JSON - that endpoint is the one reachable
#         from CN lines where github.com itself is blocked
#       * optional "mirror" array in the manifest is tried after the primary URL
#       * the LuCI page only registers when ota.config.api_url is non-empty, so an
#         image without OTA_URL never shows a dead "在线升级" entry
if [ "$OTA_ENABLED" = 1 ]; then
  python3 - "$SRC/feeds.local/small/luci-app-ota/root/bin/ota" \
               "$SRC/feeds.local/small/luci-app-ota/luasrc/controller/admin/ota.lua" \
            "$SRC/feeds/small/luci-app-ota" <<'PYOTA'
import sys, os
bin_p, ctrl_p, feed_copy = sys.argv[1], sys.argv[2], sys.argv[3]
for p in (bin_p, ctrl_p):
    if not os.path.isfile(p):
        raise SystemExit("!! luci-app-ota patch: file not found: %s" % p)

MARK = "Accept: application/octet-stream"
s = open(bin_p, encoding="utf-8").read()
if MARK not in s:
    def sub(old, new, s=s):
        if old not in s:
            raise SystemExit("!! luci-app-ota patch: snippet not found: %r" % old[:70])
        return s.replace(old, new, 1)
    s = sub("WRLOCK=/var/lock/ota_background.lock\n",
            "WRLOCK=/var/lock/ota_background.lock\nboard_name() { cat /tmp/sysinfo/board_name 2>/dev/null; }\n", s)
    s = sub(". /etc/os-release\n", ". /etc/os-release\n. /etc/r8500-release 2>/dev/null\n", s)
    s = sub('url_check=$(curl -I -o /dev/null -s -w %{http_code} "$API")',
            'url_check=$(curl -kL -4 -o /dev/null -s -w "%{http_code}" "$API")', s)
    s = sub('curl -s "$API" > /var/run/ota/fw.json',
            'curl -kL -4 -s "$API" > /var/run/ota/fw.json', s)
    s = sub("curl -kL -4 --user-agent",
            "curl -kL -4 -H 'Accept: application/octet-stream' --user-agent", s)
    s = sub("""FW_URL=$(jsonfilter -i /var/run/ota/fw.json -e "@['$(board_name)'][0]['url']")
}""",
            """FW_URL=$(jsonfilter -i /var/run/ota/fw.json -e "@['$(board_name)'][0]['url']")
    FW_MIRRORS=""
    k=0
    while [ "$k" -lt 4 ]; do
        m=$(jsonfilter -i /var/run/ota/fw.json -e "@['$(board_name)'][0]['mirror'][$k]" 2>/dev/null)
        [ -n "$m" ] && FW_MIRRORS="$FW_MIRRORS $m"
        k=$((k+1))
    done
}""", s)
    s = sub("""download() {
    read_json
    if [ -f /tmp/firmware.img ]""",
            """download() {
    read_json
    download_one && return 0
    for m in $FW_MIRRORS; do
        echo "Primary failed, trying mirror: $m" > /tmp/firmware.img.progress
        FW_URL="$m"
        download_one && return 0
    done
    return 1
}

download_one() {
    if [ -f /tmp/firmware.img ]""", s)
    open(bin_p, "w", encoding="utf-8").write(s)

c = open(ctrl_p, encoding="utf-8").read()
if "api_url" not in c:
    old = '  if nixio.fs.access("/rom/bin/ota") then'
    new = ('  local uci = require("luci.model.uci").cursor()\n'
           '  local api_url = uci:get("ota", "config", "api_url") or ""\n'
           '  if nixio.fs.access("/rom/bin/ota") and api_url ~= "" then')
    if old not in c:
        raise SystemExit("!! luci-app-ota patch: controller snippet not found")
    c = c.replace(old, new, 1)
    if c.count("(") != c.count(")"):
        raise SystemExit("!! luci-app-ota patch: unbalanced parentheses in controller")
    open(ctrl_p, "w", encoding="utf-8").write(c)

# sync the patched files into the src-cpy feed copy that make actually compiles
import shutil
base = os.path.dirname(os.path.dirname(os.path.dirname(bin_p)))   # .../feeds.local/small/luci-app-ota
for rel in ("root/bin/ota", "luasrc/controller/admin/ota.lua"):
    src, cp = os.path.join(base, rel), os.path.join(feed_copy, rel)
    if os.path.isfile(cp) and open(src, "rb").read() != open(cp, "rb").read():
        shutil.copyfile(src, cp)
PYOTA
  [ $? -eq 0 ] || exit 1
  grep -qF 'Accept: application/octet-stream' "$SRC/feeds/small/luci-app-ota/root/bin/ota" \
    || { echo "!! luci-app-ota patch did not reach the feed copy" >&2; exit 1; }
  MENU_CLEAN="$MENU_CLEAN package/feeds/small/luci-app-ota/clean"
  echo "==> luci-app-ota: board_name / BUILD_DATE / redirect / Accept / mirror patches"
fi
# luci-theme-argon 自带的首启脚本在每次 sysupgrade（含保留配置）后都会把主题强制
# 设回 argon（它只看 PKG_UPGRADE，而 sysupgrade 不设这个变量）。用 r8500 的首启标记
# 守住：真正的首次启动（标记还不存在）才设默认主题，保留配置升级尊重用户的选择。
# argon 来自第三方 small feed：minimal 构建不拉取第三方 feed，文件不存在就跳过
# （镜像里也没有 argon，补丁无从谈起）。判断与 patch_ctrl 内部一致；本地源码树
# 有 feeds.local 缓存所以从未暴露，CI 全新 clone 上会硬性失败。
ARGON_UD="luci-theme-argon/root/etc/uci-defaults/30_luci-theme-argon"
if [ -f "$SRC/feeds.local/small/$ARGON_UD" ] && [ -f "$SRC/feeds/small/$ARGON_UD" ]; then
patch_ctrl small luci-theme-argon luci-theme-argon/root/etc/uci-defaults/30_luci-theme-argon \
  -e 's#if \[ "\$PKG_UPGRADE" != 1 \]; then#if [ "$PKG_UPGRADE" != 1 ] \&\& ! uci -q get r8500.defaults.services_done >/dev/null 2>\&1; then#' \
  -- 'services_done' 'argon theme: kept config wins after sysupgrade'
else
  echo "    minimal: 无 argon 主题（第三方 feed 未拉取），跳过其首启脚本补丁"
fi
cp "$SEED" .config
# Third-party package list: one name per line in r8500.packages. Anything the
# feeds do not provide (e.g. branch-specific gaps) is skipped with a note
# instead of failing defconfig.
if [ "$THIRD_PARTY" = 1 ]; then
  echo "==> third-party package list (r8500.packages)"
  skipped=""
  while IFS= read -r pkg; do
    case "$pkg" in ''|\#*) continue ;; esac
    found=""
    for d in "$SRC"/package/feeds/*/; do
      [ -e "${d}${pkg}" ] && { found=1; break; }
    done
    if [ -n "$found" ]; then
      echo "CONFIG_PACKAGE_${pkg}=y" >> .config
    else
      skipped="$skipped ${pkg}"
    fi
  done < "$ROOT/r8500.packages"
  if [ -n "$skipped" ]; then
    echo "    feed 里没有，自动跳过:$skipped"
  fi
fi
# Minimal channel: the zerotier daemon lives in the OFFICIAL feed but its LuCI
# page is third-party; a headless daemon would only confuse, so drop it too.
if [ "$CHANNEL" = minimal ]; then
  sed -i '/^CONFIG_PACKAGE_zerotier=/d' .config
  echo "    minimal: zerotier daemon removed (no LuCI page without the third-party feed)"
fi
# Personal image: drop the argon theme (user preference), keep official bootstrap.
# The public/universal build keeps argon so others can pick it in LuCI.
if [ "$PERSONAL" = 1 ]; then
  sed -i '/luci-theme-argon\|luci-app-argon-config\|luci-i18n-argon-config/d' .config
  echo "    personal: argon theme removed from package selection"
fi
# Online upgrade page: only with OTA_URL (see 4c). Personal images get it too -
# they upgrade to the PUBLIC image and keep/restore their own config by hand.
if [ "$OTA_ENABLED" = 1 ]; then
  echo "CONFIG_PACKAGE_luci-app-ota=y" >> .config
fi
if [ "$MODE" = initramfs ]; then
  # ramdisk image: kernel + initramfs in one .trx, loadable over CFE TFTP.
  echo "CONFIG_TARGET_ROOTFS_INITRAMFS=y" >> .config
fi
echo "==> make defconfig"
make defconfig
if [ "${FRESH:-0}" = 1 ]; then
  echo "==> FRESH build: make clean (kernel + all packages rebuilt; toolchain kept)"
  make clean >/dev/null 2>&1 || true
  echo "==> re-applying config after clean"
  make defconfig >/dev/null 2>&1
fi

# 4d. nginx-mod-ubus "list" hardening: applies to ALL channels (including minimal)
#     and BOTH universal and personal builds. R8500 uses luci-nginx, so upstream
#     uhttpd's GHSA-788h-w5m4-j5xv fix never reaches our /ubus handler; meanwhile
#     nginx-mod-ubus is pinned to 2020-09-06 b2d7260d across 24.10 / 25.12.
#     nginx/Makefile's PKG_MOD_PATCHED auto-applies patches/nginx-mod-ubus/*.patch
#     into $(PKG_BUILD_DIR)/nginx-mod-ubus/ during Build/Prepare.
NGX_PKG_DIR="$SRC/feeds/packages/net/nginx"
NGX_PATCH_SRC="$ROOT/patches/packages/nginx/nginx-mod-ubus"
NGX_PATCH_DST="$NGX_PKG_DIR/patches/nginx-mod-ubus"
if [ ! -d "$NGX_PATCH_SRC" ] || ! ls "$NGX_PATCH_SRC"/*.patch >/dev/null 2>&1; then
  echo "!! missing nginx-mod-ubus hardening patch under $NGX_PATCH_SRC" >&2
  exit 1
fi
grep -q 'PKG_MOD_PATCHED' "$NGX_PKG_DIR/Makefile" || {
  echo "!! nginx/Makefile lacks PKG_MOD_PATCHED support; cannot patch nginx-mod-ubus" >&2
  exit 1
}
# Remove stale untracked patches in this subdir BEFORE mkdir (git clean removes empty untracked dirs too)
git -C "$SRC/feeds/packages" clean -fdq -- net/nginx/patches/nginx-mod-ubus >/dev/null 2>&1 || true
mkdir -p "$NGX_PATCH_DST"
for oldpf in "$NGX_PATCH_DST"/*; do
  [ -e "$oldpf" ] || continue
  [ -f "$NGX_PATCH_SRC/$(basename "$oldpf")" ] || rm -f "$oldpf"
done
for pf in "$NGX_PATCH_SRC"/*.patch; do
  cp -f "$pf" "$NGX_PATCH_DST/$(basename "$pf")"
done

# Bump nginx PKG_RELEASE by exactly +1 over the pristine git Makefile value (idempotent:
# always start from pristine git HEAD), and compute patch+Makefile stamp hash.
# Keep the comment on its own line (trailing text after value becomes part of PKG_RELEASE).
NGX_MK="$NGX_PKG_DIR/Makefile"
git -C "$SRC/feeds/packages" show HEAD:net/nginx/Makefile > "$NGX_MK"
NGX_PKG_VER=$(sed -n 's/^PKG_VERSION:=\([^[:space:]#]*\)$/\1/p' "$NGX_MK" | head -1)
ORIG_REL=$(sed -n 's/^PKG_RELEASE:=\([0-9][0-9]*\)$/\1/p' "$NGX_MK" | head -1)
case "$ORIG_REL" in ''|*[!0-9]*) echo "!! cannot parse nginx PKG_RELEASE" >&2; exit 1 ;; esac
NGX_NEW_REL=$((ORIG_REL + 1))
awk -v r="$NGX_NEW_REL" 'BEGIN{done=0} /^PKG_RELEASE:=[0-9]+$/ && !done {print "PKG_RELEASE:=" r; print "# r8500-ubus-hardening release bump"; done=1; next} {print}' "$NGX_MK" > "$NGX_MK.tmp" && mv "$NGX_MK.tmp" "$NGX_MK"
NGX_WANT_SHA=$( { cat "$NGX_MK"; cat "$NGX_PATCH_SRC"/*.patch; } | sha256sum | awk '{print $1}' )
NGX_EXPECT_NGXUBUS_VER="${NGX_PKG_VER}-r${NGX_NEW_REL}"
export NGX_EXPECT_NGXUBUS_VER NGX_WANT_SHA

mkdir -p "$SRC/logs"
NGX_STAMP="$SRC/logs/.r8500-nginx-ubus-patch.sha"
NGX_GOT_SHA=$(cat "$NGX_STAMP" 2>/dev/null || true)
if [ "$NGX_WANT_SHA" != "$NGX_GOT_SHA" ]; then
  MENU_CLEAN="$MENU_CLEAN package/feeds/packages/nginx/clean"
fi
# Self-heal: also clean if unpacked build source exists without our patch
for uh in "$SRC"/build_dir/target-*/nginx-ssl/nginx-*/nginx-mod-ubus/src/ubus_utility.h; do
  [ -f "$uh" ] || continue
  grep -q 'UBUS_MAX_LIST_BLOB_SIZE' "$uh" || MENU_CLEAN="$MENU_CLEAN package/feeds/packages/nginx/clean"
done
echo "==> nginx: 应用 nginx-mod-ubus list 加固补丁（包版本目标 nginx-mod-ubus ${NGX_EXPECT_NGXUBUS_VER}）"

# 4e. ddns-scripts GHSA-69pg-g68q-w734 (crafted DNS TXT -> root eval injection
#     when bind-host / knot-host / drill is installed): applies to ALL channels
#     and BOTH universal and personal builds. We keep `drill` as a diagnostic
#     tool and fix the root cause in ddns-scripts instead of removing it.
#     * 24.10 (2.8.2): minimal backport of upstream f65e2d1 / 38964b2
#     * 25.12.6 (2.8.4): upstream f65e2d1 backport (plus marker)
#     * 25.12.7 (2.8.7): upstream ships the fix already; assert & keep as-is
DDNS_PKG_DIR="$SRC/feeds/packages/net/ddns-scripts"
DDNS_PATCH_DIR="$ROOT/patches/packages/ddns-scripts"
DDNS_MK="$DDNS_PKG_DIR/Makefile"
DDNS_SH="$DDNS_PKG_DIR/files/usr/lib/ddns/dynamic_dns_functions.sh"
DDNS_PRISTINE_MK="$(git -C "$SRC/feeds/packages" show HEAD:net/ddns-scripts/Makefile)"
DDNS_PKG_VER=$(printf '%s\n' "$DDNS_PRISTINE_MK" | sed -n 's/^PKG_VERSION:=\([^[:space:]#]*\)$/\1/p' | head -1)
DDNS_ORIG_REL=$(printf '%s\n' "$DDNS_PRISTINE_MK" | sed -n 's/^PKG_RELEASE:=\([0-9][0-9]*\)$/\1/p' | head -1)
case "$DDNS_PKG_VER:$DDNS_ORIG_REL" in
  2.8.2:*) DDNS_PATCH="$DDNS_PATCH_DIR/100-validate-registered-ip-24.10.patch" ;;
  2.8.4:*) DDNS_PATCH="$DDNS_PATCH_DIR/100-validate-registered-ip-25.12.patch" ;;
  2.8.7:*) DDNS_PATCH="" ;;
  *) echo "!! unsupported ddns-scripts version $DDNS_PKG_VER-$DDNS_ORIG_REL" >&2; exit 1 ;;
esac
# Always start from pristine git HEAD so repeated builds stay idempotent
git -C "$SRC/feeds/packages" show HEAD:net/ddns-scripts/Makefile > "$DDNS_MK"
git -C "$SRC/feeds/packages" show HEAD:net/ddns-scripts/files/usr/lib/ddns/dynamic_dns_functions.sh > "$DDNS_SH"
DDNS_NEW_REL="$DDNS_ORIG_REL"
if [ -n "$DDNS_PATCH" ]; then
  [ -f "$DDNS_PATCH" ] || { echo "!! missing ddns-scripts patch: $DDNS_PATCH" >&2; exit 1; }
  patch -f -p1 -d "$DDNS_PKG_DIR" < "$DDNS_PATCH" >/dev/null || {
    echo "!! failed to apply $DDNS_PATCH" >&2; exit 1; }
  DDNS_NEW_REL=$((DDNS_ORIG_REL + 1))
  awk -v r="$DDNS_NEW_REL" 'BEGIN{done=0} /^PKG_RELEASE:=[0-9]+$/ && !done {print "PKG_RELEASE:=" r; print "# r8500-ddns-ip-validation release bump"; done=1; next} {print}' "$DDNS_MK" > "$DDNS_MK.tmp" && mv "$DDNS_MK.tmp" "$DDNS_MK"
fi
DDNS_EXPECT_VER="${DDNS_PKG_VER}-r${DDNS_NEW_REL}"
DDNS_PATCHED=0; [ -n "$DDNS_PATCH" ] && DDNS_PATCHED=1
# Static audit of the shipped script: no unvalidated DNS text may reach eval.
if grep -qF 'eval "$1=\"$__DATA\"' "$DDNS_SH" \
   || grep -qF 'eval "$1=\"$data\"' "$DDNS_SH" \
   || grep -qF 'eval "$1=\"$REGISTERED_IP\"' "$DDNS_SH" \
   || grep -qF '{print $5; exit}' "$DDNS_SH" \
   || grep -qF '/has/ {print $2; exit}' "$DDNS_SH"; then
  echo "!! ddns-scripts 仍有未校验 DNS 输出进入 eval 的代码" >&2
  exit 1
fi
grep -qF 'eval "$1=\"\$__DATA\"' "$DDNS_SH" || {
  echo "!! ddns-scripts 缺少安全 eval 写法" >&2; exit 1; }
if [ "$DDNS_PATCHED" = 1 ]; then
  grep -q 'r8500-ddns-ip-validation' "$DDNS_SH" || {
    echo "!! ddns-scripts 缺少加固标记" >&2; exit 1; }
fi
DDNS_WANT_SHA=$( { cat "$DDNS_MK"; cat "$DDNS_SH"; } | sha256sum | awk '{print $1}' )
DDNS_STAMP="$SRC/logs/.r8500-ddns-ip-validation.sha"
if [ "$DDNS_WANT_SHA" != "$(cat "$DDNS_STAMP" 2>/dev/null || true)" ]; then
  MENU_CLEAN="$MENU_CLEAN package/feeds/packages/ddns-scripts/clean"
fi
export DDNS_EXPECT_VER DDNS_WANT_SHA DDNS_PATCHED
echo "==> ddns-scripts: GHSA-69pg-g68q-w734 加固（目标 ddns-scripts ${DDNS_EXPECT_VER}）"

# A sed-patched package is not necessarily re-prepared by make (seen once:
# patched sources, stale controller inside the image), so force every package
# touched in 4b to be rebuilt.
if [ -n "$MENU_CLEAN" ]; then
  make $MENU_CLEAN >/dev/null 2>&1 || true
fi
echo "$NGX_WANT_SHA" > "$NGX_STAMP"

if ! grep -q '^CONFIG_TARGET_bcm53xx_generic_DEVICE_netgear_r8500=y' .config; then
  echo "!! R8500 profile dropped by defconfig - check the DEFAULT := n edit" >&2
  exit 1
fi
if ! grep -q '^CONFIG_PACKAGE_r8500-firmware=y' .config; then
  cat >&2 <<'EOT'
!! local r8500-firmware package was dropped by defconfig.
   The build would succeed but the image would have no board-specific WiFi
   blobs, silently breaking all three radios. Check that:
     * package/r8500-firmware/Makefile was copied into the tree
     * the seed contains CONFIG_PACKAGE_r8500-firmware=y
     * the package name still matches PKG_NAME in that Makefile
EOT
  exit 1
fi
if ! grep -q '^CONFIG_PACKAGE_r8500-defaults=y' .config; then
  cat >&2 <<'EOT'
!! local r8500-defaults package was dropped by defconfig.
   First-boot defaults (zh_CN UI, Wi-Fi on, LAN guard) would be missing.
   Check that package/r8500-defaults/ was copied into the tree and the seed
   contains CONFIG_PACKAGE_r8500-defaults=y.
EOT
  exit 1
fi
if ! grep -q '^CONFIG_PACKAGE_luci-i18n-base-zh-cn=y' .config; then
  cat >&2 <<'EOT'
!! Chinese LuCI translation missing (luci-i18n-base-zh-cn not selected).
   Check that the seed contains CONFIG_LUCI_LANG_zh_Hans=y.
EOT
  exit 1
fi
if [ "$OTA_ENABLED" = 1 ] && ! grep -q '^CONFIG_PACKAGE_luci-app-ota=y' .config; then
  echo "!! OTA_URL given but luci-app-ota did not survive defconfig" >&2
  echo "   (is the small feed present? THIRD_PARTY=1 required)" >&2
  exit 1
fi
if [ "$MODE" = initramfs ] && ! grep -q '^CONFIG_TARGET_ROOTFS_INITRAMFS=y' .config; then
  echo "!! ramdisk option was cleared. Enable it via make menuconfig" >&2
  echo "   (Target Images -> ramdisk), then re-run." >&2
  exit 1
fi
grep -E '^CONFIG_TARGET_|^CONFIG_PACKAGE_r8500-firmware' .config

# 5. Fast sanity check: everything above, none of the hours-long compile.
#    Always do this first on a new host.
if [ "${CHECK_ONLY:-0}" = 1 ]; then
  echo "==> CHECK_ONLY: config OK, stopping before download/build"
  if [ "$BRANCH" = 25.12 ]; then
    echo "    Full build: BRANCH=25.12 bash build.sh"
  else
    echo "    Full build: bash build.sh"
  fi
  exit 0
fi

# 6. Build.
echo "==> make download"
make -j"$JOBS" download || { echo "    parallel download failed, retrying serially"; make -j1 download V=s; }
echo "==> make world (this takes a while)"
# IGNORE_ERRORS="n m": technique borrowed from cooluc/sbwml - a broken non-critical
# feed package fails that package only instead of aborting the whole world
# build. Core assertions after defconfig still guarantee what we require;
# a post-build manifest check below catches anything that silently vanished.
# make 的输出同时落盘：IGNORE_ERRORS 之下坏包只会被跳过而不会让构建报错退出，
# 构建结束后要在日志里把它们找出来点名（见下方关键包断言前的 dropped 检查）。
BUILD_LOG="$SRC/logs/r8500-build.log"
mkdir -p "$SRC/logs"; : > "$BUILD_LOG"
make -j"$JOBS" IGNORE_ERRORS="n m" world 2>&1 | tee -a "$BUILD_LOG" \
  || { echo "    world failed, retrying serially"; make -j1 IGNORE_ERRORS="n m" world V=s 2>&1 | tee -a "$BUILD_LOG"; }

# 7. Report + derive the .trx twin.
#    Device/netgear declares IMAGES := chk only, but the .chk is just a
#    58-byte NETGEAR header in front of a standard TRX. Stripping it yields a
#    valid .trx (verified against the archived 24.10.2 image: magic 0x2a23245e,
#    header_len 58, board_id U12H334T00_NETGEAR, payload starts with 'HDR0').
#    sysupgrade accepts either format; stock Web UI and CFE only take .chk.
echo "==> artefacts"
ls -lh bin/targets/bcm53xx/generic/*netgear_r8500* 2>/dev/null || {
  echo "!! no R8500 image produced" >&2; exit 1
}
shopt -s nullglob
chks=(bin/targets/bcm53xx/generic/*netgear_r8500*.chk)
shopt -u nullglob
if [ ${#chks[@]} -eq 0 ]; then
  echo "!! no .chk produced for netgear_r8500 - nothing flashable" >&2
  exit 1
fi
# Key-package assertion: with IGNORE_ERRORS a broken feed package could
# silently vanish from the image. Fail loudly if any of these is missing.
mf=$(ls bin/targets/bcm53xx/generic/*netgear_r8500*.manifest 2>/dev/null | head -1)
# IGNORE_ERRORS 真正跳过了哪些包：make 自己会打印 "ERROR: package/... failed to
# build"。并行首轮失败、串行重试成功的包会出现在日志里但仍在 manifest 中，不算；
# 只点名确实没进最终镜像的。releases 通道不允许静默缺包。
dropped=""
pkg_out_dir="bin/targets/bcm53xx/generic/packages"
for p in $(grep -oE 'ERROR: package/[^ ]+ failed to build' "$BUILD_LOG" 2>/dev/null \
             | sed 's#.*/##; s# failed to build$##' | sort -u); do
  grep -q "^$p - " "$mf" && continue
  # 该源码包可能有产物编译成功但未被本镜像安装（如 openssl -> libopenssl3），
  # 以包仓库目录里是否有同名产物为准，不误报。
  compgen -G "$pkg_out_dir/${p}-*" >/dev/null 2>&1 && continue
  compgen -G "$pkg_out_dir/${p}_*" >/dev/null 2>&1 && continue
  dropped="$dropped $p"
done
if [ -n "$dropped" ]; then
  echo "!! 编译失败并被 IGNORE_ERRORS 跳过，镜像里没有这些包:$dropped" >&2
  [ "$CHANNEL" = releases ] && { echo "!! releases 通道不允许静默缺包" >&2; exit 1; }
fi
missing=""
want_tp="luci-app-passwall luci-app-mosdns"; [ "$CHANNEL" = minimal ] && want_tp=""
for want in luci-i18n-base-zh-cn r8500-defaults r8500-firmware dnsmasq-full \
            luci-nginx $want_tp \
            ethtool drill iperf3 block-mount kmod-fs-ext4 kmod-usb-storage kmod-usb-storage-uas; do
  grep -q "^$want - " "$mf" || missing="$missing $want"
done

# nginx-mod-ubus hardening proof: expected bumped package version in manifest AND
# hardening marker string inside the actual rootfs module binary.
grep -q "^nginx-mod-ubus - ${NGX_EXPECT_NGXUBUS_VER}$" "$mf" || {
  echo "!! manifest 中 nginx-mod-ubus 不是加固构建版本（期望 ${NGX_EXPECT_NGXUBUS_VER}）:" >&2
  grep '^nginx-mod-ubus - ' "$mf" >&2 || true
  exit 1
}
ngx_root_sos=$(ls "$SRC"/build_dir/target-*/root*/usr/lib/nginx/modules/ngx_http_ubus_module.so 2>/dev/null || true)
[ -n "$ngx_root_sos" ] || { echo "!! rootfs 中找不到 ngx_http_ubus_module.so，无法验证加固补丁" >&2; exit 1; }
for so in $ngx_root_sos; do
  grep -aq 'r8500-ubus-hardening' "$so" || {
    echo "!! rootfs 的 ngx_http_ubus_module.so 缺少 r8500-ubus-hardening 标记: $so" >&2; exit 1; }
done
echo "==> nginx-mod-ubus 加固补丁已确认打进镜像（nginx-mod-ubus ${NGX_EXPECT_NGXUBUS_VER}，.so 标记校验通过）"
# ddns-scripts GHSA-69pg-g68q-w734 proof: bumped version in manifest AND the
# installed dynamic_dns_functions.sh has no unvalidated DNS output in eval.
grep -q "^ddns-scripts - ${DDNS_EXPECT_VER}$" "$mf" || {
  echo "!! manifest 中 ddns-scripts 不是加固构建版本（期望 ${DDNS_EXPECT_VER}）:" >&2
  grep '^ddns-scripts - ' "$mf" >&2 || true
  exit 1
}
ddns_root_scripts=$(ls "$SRC"/build_dir/target-*/root*/usr/lib/ddns/dynamic_dns_functions.sh 2>/dev/null || true)
[ -n "$ddns_root_scripts" ] || { echo "!! rootfs 中找不到 dynamic_dns_functions.sh，无法验证 DDNS 加固" >&2; exit 1; }
for dds in $ddns_root_scripts; do
  grep -qF 'eval "$1=\"\$__DATA\"' "$dds" || {
    echo "!! rootfs 的 dynamic_dns_functions.sh 缺少安全 eval 写法: $dds" >&2; exit 1; }
  if grep -qF 'eval "$1=\"$__DATA\"' "$dds" \
     || grep -qF 'eval "$1=\"$data\"' "$dds" \
     || grep -qF 'eval "$1=\"$REGISTERED_IP\"' "$dds" \
     || grep -qF '{print $5; exit}' "$dds" \
     || grep -qF '/has/ {print $2; exit}' "$dds"; then
    echo "!! rootfs 的 dynamic_dns_functions.sh 仍存在未校验 DNS 输出进入 eval: $dds" >&2
    exit 1
  fi
  if [ "$DDNS_PATCHED" = 1 ]; then
    grep -q 'r8500-ddns-ip-validation' "$dds" || {
      echo "!! rootfs 的 dynamic_dns_functions.sh 缺少 r8500-ddns-ip-validation 标记: $dds" >&2
      exit 1; }
  fi
done
echo "==> ddns-scripts GHSA-69pg-g68q-w734 加固已确认打进镜像（ddns-scripts ${DDNS_EXPECT_VER}）"
if [ "$CHANNEL" = minimal ]; then
  # minimal 通道：任何第三方 feed 的包都不该出现
  for pkg in luci-app-passwall luci-app-mosdns mosdns luci-theme-argon luci-app-argon-config \
             luci-app-zerotier zerotier luci-app-oaf appfilter kmod-oaf luci-app-diskman \
             luci-app-ota luci-app-autoreboot luci-app-ramfree luci-app-eqos luci-app-wolplus \
             luci-app-socat luci-app-vlmcsd vlmcsd luci-app-usb-printer luci-app-airconnect; do
    grep -q "^$pkg - " "$mf" && missing="$missing +$pkg(minimal不应有)"
  done
fi
# luci-app-ota belongs in the image exactly when OTA_URL was given (see 4c)
if [ "$OTA_ENABLED" = 1 ]; then
  grep -q '^luci-app-ota - ' "$mf" || missing="$missing luci-app-ota"
fi
[ -n "$missing" ] && { echo "!! 关键包未进镜像:$missing" >&2; exit 1; }
# ...and none of these may ever come back (e.g. pulled in by a new dependency):
#  * watchcat / luci-app-watchcat: stock config = ping_reboot after 6h without
#    a reply from 8.8.8.8 and the init has no "enabled" gate. With ICMP unanswered
#    upstream (double NAT) it reboots the router / bounces WAN on a timer - it
#    caused the real-hardware "WAN restarts every 3 minutes" incident.
#  * luci-app-attendedsysupgrade: "online upgrade" flashes the official ASU image
#    and loses the board blobs.
#  * luci-app-ota: allowed only with OTA_URL (our own manifest, patched in 4c);
#    without OTA_URL it would be a dead or foreign-source page.
banned=""
for pkg in watchcat luci-app-watchcat luci-app-attendedsysupgrade \
           luci-app-mentohust brcmfmac-firmware-usb; do
  grep -q "^$pkg - " "$mf" && banned="$banned $pkg"
done
if [ "$OTA_ENABLED" = 0 ]; then
  grep -q '^luci-app-ota - ' "$mf" && banned="$banned luci-app-ota(该通道不含OTA)"
fi
[ -n "$banned" ] && { echo "!! 不该进镜像的包出现了:$banned" >&2; exit 1; }
for f in "${chks[@]}"; do
  t="${f%.chk}.trx"
  python3 - "$f" "$t" <<'PY'
import struct, sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, "rb") as fp:
    head = fp.read(8)
magic, hdrlen = struct.unpack(">II", head)
if magic != 0x2a23245e or not 40 < hdrlen < 256:
    raise SystemExit("!! not a NETGEAR .chk image: %s" % src)
with open(src, "rb") as fp:
    blob = fp.read(hdrlen)
    payload = fp.read()
board = blob[40:].decode("ascii", "replace").rstrip("\0")
if payload[:4] != b"HDR0":
    raise SystemExit("!! TRX magic not found at header_len %d" % hdrlen)
with open(dst, "wb") as fp:
    fp.write(payload)
print("    board_id=%s  header=%d  ->  %s (%d bytes)" %
      (board, hdrlen, dst.rsplit("/", 1)[-1], len(payload)))
PY
  size=$(wc -c < "$f" | tr -d '[:space:]')
  echo "    $(basename "$f"): $size bytes"
  # build stamp travels with the image so the OTA manifest generator can reuse it
  cp "$SRC/package/r8500-defaults/files/etc/r8500-release" "${f%.chk}.release"
  # Two independent ceilings:
  #  * 32 MiB (33554432 B): nmrpflash TFTP block rollover. Images larger than
  #    this may fail to upload, which also breaks the only serial-free way back.
  #  * 80 MiB: firmware partition sanity (trx-nand reserves 4 MiB for the
  #    kernel, measured 24.10.8 -> 25.12.6 growth is only 384 KiB; package
  #    count, not kernel bloat, is what actually fills the NAND).
  if [ "$size" -gt 33554432 ]; then
    echo "    WARNING: over 32 MiB - nmrpflash may refuse this image." >&2
    echo "             Keep a <32 MiB known-good .chk for recovery." >&2
  fi
  if [ "$size" -gt 83886080 ]; then
    echo "    WARNING: over 80 MiB - verify against the firmware partition" >&2
  fi
done

if [ "$MODE" = initramfs ]; then
  cat <<'EOT'

NEXT: optional zero-risk trial boot (ONLY if you have a USB-TTL serial cable)
----------------------------------------------------------------------------
  This is the one path that needs serial. If you don't have one, re-run with
  MODE=flash and rely on the nmrpflash rollback described in README.md.
  1. Enter CFE>, run `help` to find the TFTP load / boot-from-RAM command.
  2. Serve *netgear_r8500-initramfs.trx from TFTP and boot from RAM.
     NEVER use `flash -noheader ... nflash0.trx` here: that WRITES flash.
  3. Run the acceptance checklist in README.md.
  4. Any failure => power-cycle. Nothing was written; still on 24.10.2.
EOT
else
  cat <<'EOT'

NEXT: flash WITHOUT a serial cable (see README.md for the full procedure)
------------------------------------------------------------------------
  Which file to use:
    .chk  -> stock NETGEAR Web UI, `sysupgrade`, or nmrpflash  (recommended)
    .trx  -> `sysupgrade`, `mtd write`, or CFE TFTP
             (it is the same image with the 58-byte NETGEAR header removed)
  From the running OpenWrt (easiest, no PC-side tooling) - <IP> is the router's
  CURRENT address (stock 192.168.1.1, this build's default 192.168.2.1, or whatever
  you set; personal images use the LAN from private/):
    scp *-squashfs.chk root@<IP>:/tmp/r8500.chk
    ssh root@<IP> 'cat /tmp/sysinfo/board_name'   # netgear,r8500
    ssh root@<IP> 'sysupgrade -v -n /tmp/r8500.chk'
    -n drops the old config (cooluc's build has many 3rd-party sections);
      back up /etc/config first. bcm53xx platform.sh expects the board id
      "chk U12H334T00_NETGEAR" and sets REQUIRE_IMAGE_METADATA=0, so no -F
      and no metadata are needed. If the image is rejected, use nmrpflash
      (path 3 in README.md) instead of forcing with -F.
  From stock firmware: Web UI -> Advanced -> Administration -> Router Update.
  Recovery (NO serial needed, but prepare it BEFORE flashing):
    nmrpflash -i <iface> -f <known-good .chk UNDER 32 MiB> -T 1800
    cooluc minimal 24.10.2 = 19.38 MiB; stock 1.0.2.128 = 31.15 MiB.
    The OpenWrt reset button does NOT work on this device; nmrpflash is the
    only way back if the new image fails to boot.

  !! bcm53xx sysupgrade writes the single "firmware" partition - there is no
  !! A/B fallback. Verify board_name == netgear,r8500 and back up /etc/config
  !! first, then check tri-band WiFi, USB power and all 7 ports after boot.
EOT
fi
