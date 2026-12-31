#!/usr/bin/env bash
# 镜像级校验：从 .chk 解出 rootfs，按通道核对包集合、关键文件与隐私基线。
#
#   tools/verify-image.sh <releases|minimal> <image.chk>
#
# 依赖：unsquashfs（squashfs-tools）、python3（仅标准库）。
# release.yml 在每个镜像产出后调用；本地发布前也可以手工跑。
#
# 隐私分两层：
#   * 通用基线（任何 clone 的人都能跑）：root 密码必须为空、不得带 WiFi 密码 /
#     ZeroTier 身份 / SSH 授权钥 / 预置证书 / 非样例的 frpc 配置；
#   * 开发机上若存在 private/，再用其中的真实敏感值对整个 rootfs 做全盘扫描。
set -euo pipefail

CHANNEL=${1:-}
IMAGE=${2:-}
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

[ "$CHANNEL" = releases ] || [ "$CHANNEL" = minimal ] || {
  echo "用法: $0 <releases|minimal> <image.chk>" >&2; exit 2; }
[ -f "$IMAGE" ] || { echo "!! 找不到镜像: $IMAGE" >&2; exit 2; }
command -v unsquashfs >/dev/null || {
  echo "!! 需要 unsquashfs（squashfs-tools）。Debian/Ubuntu: apt install squashfs-tools" >&2; exit 2; }

python3 - "$CHANNEL" "$IMAGE" "$ROOT" <<'PY'
import hashlib, importlib.util, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path

channel, image, root = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
fails, notes = [], []

def check(ok, msg):
    (notes if ok else fails).append(("  ok   " if ok else "  FAIL ") + msg)

# --- 1. NETGEAR 头 ---------------------------------------------------------
data = image.read_bytes()
check(data[:4] == b"\x2a\x23\x24\x5e", "NETGEAR 头 magic 0x2a23245e（大端）")
check(b"U12H334T00_NETGEAR" in data[:58], "board_id = U12H334T00_NETGEAR")
check(data[58:62] == b"HDR0", "偏移 58 处是 TRX（HDR0）")

# --- 2. 重组 UBI -> squashfs -> rootfs ------------------------------------
spec = importlib.util.spec_from_file_location("extract_blobs", root / "extract_blobs.py")
eb = importlib.util.module_from_spec(spec); sys.modules["extract_blobs"] = eb
spec.loader.exec_module(eb)
with tempfile.TemporaryDirectory(prefix="r8500-verify-") as td:
    sq = Path(td) / "root.squashfs"; sq.write_bytes(eb.reassemble(data))
    out = Path(td) / "root"
    # 非 root 下无法创建 /dev/console 等设备节点（rc=2），不影响校验
    subprocess.run(["unsquashfs", "-no-xattrs", "-no-progress", "-d", str(out), "-f", str(sq)],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
    if not (out / "etc/openwrt_release").is_file():
        sys.exit("!! 解包失败：rootfs 里没有 /etc/openwrt_release（unsquashfs 是否支持 xz？）")

    # --- 3. 身份 -----------------------------------------------------------
    rel = dict(re.findall(r"^(\w+)=(.*)$", (out / "etc/r8500-release").read_text(), re.M))
    distrib = re.search(r"DISTRIB_RELEASE='([^']+)'", (out / "etc/openwrt_release").read_text()).group(1)
    branch = "24.10" if distrib.startswith("24.") else "25.12" if distrib.startswith("25.") else "?"
    notes.append(f"  info  OpenWrt {distrib}，固件版本 {rel.get('R8500_RELEASE')}，"
                 f"BUILD_DATE={rel.get('BUILD_DATE')}")
    check(rel.get("R8500_BRANCH") == branch, f"R8500_BRANCH={rel.get('R8500_BRANCH')} 与 {distrib} 一致")
    check(rel.get("R8500_CHANNEL") == channel, f"R8500_CHANNEL={rel.get('R8500_CHANNEL')} 与参数一致")
    check(rel.get("R8500_VARIANT") == "universal", "R8500_VARIANT=universal（通用镜像）")
    check(re.fullmatch(r"[0-9]+", rel.get("BUILD_DATE", "")) is not None, "BUILD_DATE 是纪元秒")

    # --- 4. 包集合 ---------------------------------------------------------
    pkgs = {}
    apk_db = out / "lib/apk/db/installed"           # 25.12（apk）
    opkg_db = out / "usr/lib/opkg/status"           # 24.10（opkg）
    if apk_db.is_file():
        name = None
        for line in apk_db.read_text().splitlines():
            if line.startswith("P:"): name = line[2:]
            elif line.startswith("V:") and name: pkgs[name] = line[2:]; name = None
    elif opkg_db.is_file():
        name = None
        for line in opkg_db.read_text().splitlines():
            if line.startswith("Package:"): name = line[8:].strip()
            elif line.startswith("Version:") and name: pkgs[name] = line[8:].strip(); name = None
    notes.append(f"  info  包数据库：{'apk' if apk_db.is_file() else 'opkg'}，共 {len(pkgs)} 个包")
    check(len(pkgs) > 150, "包数据库可解析")

    # nginx-mod-ubus r8500 list hardening must be compiled into the module binary
    # (uhttpd's GHSA-788h-w5m4-j5xv fix does not apply to our luci-nginx stack).
    ngx_mod = out / "usr/lib/nginx/modules/ngx_http_ubus_module.so"
    if "luci-nginx" in pkgs or "nginx-mod-ubus" in pkgs:
        check(ngx_mod.is_file() and b"r8500-ubus-hardening" in ngx_mod.read_bytes(),
              "nginx-mod-ubus 模块含 r8500-ubus-hardening 加固标记")

    # ddns-scripts GHSA-69pg-g68q-w734: crafted DNS TXT could run shell commands
    # as root via eval when drill / bind-host / knot-host is installed. We keep
    # `drill` and fix ddns-scripts itself (24.10/25.12.6 backport; 25.12.7 upstream).
    if "ddns-scripts" in pkgs:
        ddnss = out / "usr/lib/ddns/dynamic_dns_functions.sh"
        dtxt = ddnss.read_text(errors="replace") if ddnss.is_file() else ""
        safe_eval = r'eval "$1=\"\$__DATA\"'
        bad_patterns = [r'eval "$1=\"$__DATA\"', r'eval "$1=\"$data\"',
                        r'eval "$1=\"$REGISTERED_IP\"', '{print $5; exit}',
                        '/has/ {print $2; exit}']
        check(bool(dtxt) and safe_eval in dtxt,
              "ddns-scripts 使用安全 eval 赋值（不展开 DNS 文本）")
        check(not any(b in dtxt for b in bad_patterns),
              "ddns-scripts 无未校验 DNS 输出进入 eval")
        dver = pkgs["ddns-scripts"]
        if dver.startswith(("2.8.2-r65", "2.8.4-r9")):
            check("r8500-ddns-ip-validation" in dtxt,
                  "ddns-scripts 含 r8500-ddns-ip-validation 回移植标记")
        else:
            m = re.match(r"2\.8\.7-r(\d+)", dver)
            check(bool(m) and int(m.group(1)) >= 2,
                  f"ddns-scripts 为上游已修复版本（{dver}，>= 2.8.7-r2）")

    curated = [l.strip() for l in (root / "r8500.packages").read_text().splitlines()
               if l.strip() and not l.startswith("#")]
    third_party_daemons = ["mosdns", "vlmcsd", "zerotier", "appfilter", "kmod-oaf",
                           "luci-app-ota", "luci-app-autoreboot", "luci-app-ramfree",
                           "luci-app-eqos", "luci-app-wolplus", "luci-app-socat",
                           "luci-app-usb-printer", "luci-app-airconnect"]
    always = ["base-files", "busybox", "dnsmasq-full", "luci-nginx", "nginx-ssl",
              "luci-i18n-base-zh-cn", "r8500-defaults", "r8500-firmware", "nlbwmon",
              "luci-app-nlbwmon", "frpc", "ethtool", "drill", "iperf3", "tcpdump",
              "block-mount", "kmod-fs-ext4", "kmod-usb-storage", "kmod-usb-storage-uas"]
    never = ["watchcat", "luci-app-watchcat", "luci-app-attendedsysupgrade",
             "luci-app-mentohust", "kmod-brcmfmac-usb"] + (curated + third_party_daemons if channel == "minimal" else [])
    need = always + curated + third_party_daemons[:2] if channel == "releases" else always
    if channel == "releases":
        need += ["luci-theme-argon", "luci-app-argon-config", "luci-app-ota"]
    missing = [p for p in need if p not in pkgs]
    present = sorted(set(p for p in never if p in pkgs))
    check(not missing, f"{channel} 必需包齐全" + (f"，缺: {' '.join(missing)}" if missing else ""))
    check(not present, f"{channel} 不该有的包均不在" + (f"，却出现: {' '.join(present)}" if present else ""))

    # --- 5. 关键文件 -------------------------------------------------------
    for name, digest in {
        "brcmfmac4366b-pcie.netgear,r8500.bin": "fcef1429212f1aa7583f76158c60513454eeffa205003d30f254603a242e5d25",
        "brcmfmac4366c-pcie.netgear,r8500.bin": "d963a1248815f301c5b0f82d751ed89b78911a396e32b56dac134b2761cfb45e",
    }.items():
        f = out / "lib/firmware/brcm" / name
        ok = f.is_file() and hashlib.sha256(f.read_bytes()).hexdigest() == digest
        check(ok, f"板级 blob {name} 哈希正确")
    check((out / "etc/uci-defaults/99-r8500-defaults").is_file(), "首启默认值脚本在镜像里")
    check((out / "etc/init.d/r8500-usb-power").is_file(),
          "USB 供电脚本在镜像里（R8500 的 VBUS 在 GPIO0，DTS 未声明，靠它上电）")
    check("r8500-release" in (out / "lib/upgrade/keep.d/r8500-defaults").read_text() and
          "/etc/r8500-release" not in "\n".join(l for l in (out / "lib/upgrade/keep.d/r8500-defaults").read_text().splitlines() if not l.startswith("#")),
          "构建戳不在保留列表里（否则 OTA 会把每次构建都当成新版）")
    ota_cfg = out / "etc/config/ota"
    if channel == "releases":
        check(ota_cfg.is_file() and "api_url" in ota_cfg.read_text(), "releases 带 OTA 清单地址")
    else:
        check(not ota_cfg.exists(), "minimal 不带 OTA 配置")

    # --- 6. 隐私基线 -------------------------------------------------------
    def uci_get(path, opt):
        if not path.is_file(): return None
        m = re.search(r"^\s*(?:option|list)\s+%s\s+'?([^'\n]+?)'?\s*$" % re.escape(opt),
                      path.read_text(errors="replace"), re.M)
        return m.group(1) if m else None
    shadow = (out / "etc/shadow").read_text(errors="replace") if (out / "etc/shadow").is_file() else ""
    root_pw = next((l.split(":")[1] for l in shadow.splitlines() if l.startswith("root:")), None)
    check(root_pw == "", "root 密码为空（首次登录再设置）")
    frpc = out / "etc/config/frpc"
    frpc_addr = uci_get(frpc, "server_addr") if frpc.is_file() else None
    frpc_token = uci_get(frpc, "token") if frpc.is_file() else None
    check(frpc_addr in (None, "127.0.0.1") and not frpc_token, "frpc 只是样例配置（无服务器地址 / 令牌）")
    wifi = out / "etc/config/wireless"
    check(not wifi.is_file() or not re.search(r"^\s*option\s+key\s+\S", wifi.read_text(errors="replace"), re.M),
          "无线未预置密码")
    check(not (out / "etc/zerotier/identity.secret").exists() and not (out / "etc/zerotier/authtoken.secret").exists(),
          "不带 ZeroTier 节点身份")
    check(not (out / "etc/dropbear/authorized_keys").exists(), "不带 SSH 授权钥")
    check(not list((out / "etc/nginx/conf.d").glob("*.crt")) and not list((out / "etc/nginx/conf.d").glob("*.key")),
          "不预置 TLS 证书（首启生成）")
    lan_ip = uci_get(out / "etc/config/network", "ipaddr")
    check(lan_ip in (None, "192.168.1.1", "192.168.1.1/24", "192.168.2.1", "192.168.2.1/24"),
          f"LAN 是出厂地址（{lan_ip}）")

    priv = root / "private"
    if (priv / "etc/config").is_dir():
        secrets = set()
        def uci_vals(path, keys):
            if not path.is_file(): return
            for line in path.read_text(errors="replace").splitlines():
                m = re.match(r"\s*(?:option|list)\s+(\S+)\s+'?([^'\n]+?)'?\s*$", line)
                if m and m.group(1) in keys and len(m.group(2)) >= 6: secrets.add(m.group(2))
        uci_vals(priv / "etc/config/wireless", {"ssid", "key"})
        uci_vals(priv / "etc/config/network", {"ipaddr", "ula_prefix", "macaddr"})
        uci_vals(priv / "etc/config/zerotier", {"id", "identity", "secret", "token"})
        uci_vals(priv / "etc/config/frpc", {"token", "server_addr", "auth_token"})
        uci_vals(priv / "etc/config/ddns", {"domain", "username", "password"})
        for f in ["etc/shadow", "etc/zerotier/identity.secret", "etc/zerotier/authtoken.secret",
                  "etc/zerotier/identity.public", "blob-passphrase.txt"]:
            p = priv / f
            if p.is_file():
                secrets.update(t for t in re.split(r"[\s:]+", p.read_text(errors="replace")) if len(t) >= 10)
        secrets -= {"127.0.0.1", "255.255.255.0", "255.0.0.0", "192.168.1.1", "192.168.2.1",
                    "119.29.29.29", "223.5.5.5", "223.6.6.6", "8.8.8.8", "8.8.4.4", "1.0.0.1", "180.76.76.76"}
        hits = 0
        for s in secrets:
            r = subprocess.run(["grep", "-rlaF", "--", s, str(out)], capture_output=True, text=True)
            hits += len(r.stdout.splitlines())
            if r.stdout.splitlines():
                fails.append("  FAIL 敏感值命中: " + ", ".join(x.replace(str(out), "") for x in r.stdout.splitlines()[:5]))
        check(hits == 0, f"private/ 的 {len(secrets)} 个真实敏感值全盘 0 命中")
    else:
        notes.append("  info  无 private/，跳过真实敏感值扫描（通用基线已覆盖）")

for n in notes: print(n)
for f in fails: print(f)
print("==> %s %s: %s" % (image.name, channel, "PASS" if not fails else f"FAIL（{len(fails)} 项）"))
sys.exit(1 if fails else 0)
PY
