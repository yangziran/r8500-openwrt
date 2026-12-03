#!/usr/bin/env python3
"""生成 GitHub Pages 下载站（纯静态，不依赖 GitHub API）。

输出目录结构：
  site/index.html          下载页（版本、文件、sha256、下载链接、刷机说明）
  site/fw-<branch>.json    在线升级清单（由 gen-ota-manifest.py 生成后拷进来）
  site/dl/<tag>/*.chk      镜像的 Pages 副本，作为 OTA 的备用下载地址
  site/.nojekyll

用法：
  python3 tools/gen-pages.py --out site \
      --release 25.12=v25.12.6-r25=images/25.12.6 \
      --release 24.10=v24.10.8-r25=images/24.10.8 \
      --manifest images/fw-25.12.json --manifest images/fw-24.10.json
"""
import argparse
import hashlib
import html
import json
import os
import shutil
import sys
import time

OWNER = "yangziran"
REPO = "r8500-openwrt"
PAGES = "https://%s.github.io/%s" % (OWNER, REPO)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def mib(n):
    return "%.1f MiB" % (n / 1048576.0)


def read_stamp(path):
    d = {}
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            if "=" in line and not line.startswith("#"):
                k, v = line.strip().split("=", 1)
                d[k] = v
    return d


# 通道：键 -> (中文名, 说明, 清单文件名模板或 None)
CHANNELS = {
    "releases": ("正式版 Releases", "基于 OpenWrt 最新 Releases 源代码和软件包编译（推荐），带在线升级", "fw-{branch}.json"),
    "minimal": ("轻量版 Minimal", "基于 OpenWrt 最新 Releases 源代码和软件包编译，无内置第三方插件；不带在线升级页，升级请手动刷机", None),
    "snapshots": ("开发版 Snapshots", "基于 openwrt-24.10 / openwrt-25.12 分支尖端编译；只做了镜像级校验，未真机回归，谨慎刷入", "fw-snap-{branch}.json"),
}
CHANNEL_ORDER = ["releases", "minimal", "snapshots"]

CSS = """
body{font-family:system-ui,-apple-system,"Segoe UI",Roboto,"Noto Sans SC",sans-serif;max-width:60rem;margin:0 auto;padding:1.2rem;line-height:1.6;color:#1f2933;background:#f7f8fa}
h1{font-size:1.5rem}h2{font-size:1.15rem;margin-top:2rem;border-bottom:1px solid #d9dee3;padding-bottom:.3rem}
table{border-collapse:collapse;width:100%;margin:.6rem 0;background:#fff}
th,td{border:1px solid #d9dee3;padding:.4rem .6rem;text-align:left;font-size:.92rem}
th{background:#eef1f4}
code{background:#eef1f4;padding:.1rem .3rem;border-radius:3px;font-size:.85em}
.warn{background:#fff6e5;border:1px solid #f0c36d;border-radius:6px;padding:.6rem .9rem}
.ok{background:#eaf7ee;border:1px solid #9ad5ab;border-radius:6px;padding:.6rem .9rem}
a{color:#0b62c4;word-break:break-all}
footer{margin-top:2.5rem;font-size:.85rem;color:#6b7280;border-top:1px solid #d9dee3;padding-top:.8rem}
.small{font-size:.85rem;color:#555}
"""


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", required=True)
    ap.add_argument("--release", action="append", default=[],
                    help="branch=tag=目录，例如 25.12=v25.12.6-r25=images/25.12.6；可多次")
    ap.add_argument("--manifest", action="append", default=[], help="fw-<branch>.json，可多次")
    ap.add_argument("--no-mirror", action="store_true", help="不把 .chk 复制进 Pages（省空间）")
    a = ap.parse_args()

    os.makedirs(a.out, exist_ok=True)
    open(os.path.join(a.out, ".nojekyll"), "w").close()

    sections = {}   # channel -> [html]
    for spec in a.release:
        try:
            left, tag, d = spec.split("=", 2)
        except ValueError:
            sys.exit("!! --release 需要 [channel:]branch=tag=目录：%s" % spec)
        if ":" in left:
            channel, branch = left.split(":", 1)
        else:
            channel, branch = "releases", left
        if channel not in CHANNELS:
            sys.exit("!! 未知通道 %r（可选：%s）" % (channel, "/".join(CHANNELS)))
        chk = None
        for f in sorted(os.listdir(d)):
            if f.endswith("-squashfs.chk"):
                chk = os.path.join(d, f)
        if not chk:
            sys.exit("!! %s 里没有 .chk" % d)
        base = os.path.basename(chk)[:-4]
        trx = chk[:-4] + ".trx"
        stamp = read_stamp(chk[:-4] + ".release")
        rows = []
        for f in (chk, trx):
            if not os.path.isfile(f):
                continue
            name = os.path.basename(f)
            rows.append((name, os.path.getsize(f), sha256(f)))
        dl = os.path.join(a.out, "dl", tag)
        if not a.no_mirror:
            os.makedirs(dl, exist_ok=True)
            shutil.copyfile(chk, os.path.join(dl, os.path.basename(chk)))
        gh = "https://github.com/%s/%s/releases/download/%s/" % (OWNER, REPO, tag)
        trs = ""
        for n, sz, h in rows:
            links = "<a href=\"%s%s\">GitHub</a>" % (gh, html.escape(n))
            if not a.no_mirror and n.endswith(".chk"):
                links += " · <a href=\"dl/%s/%s\">镜像</a>" % (html.escape(tag), html.escape(n))
            trs += ("<tr><td><code>%s</code></td><td>%s</td><td><code>%s…</code></td><td>%s</td></tr>"
                    % (html.escape(n), mib(sz), h[:16], links))
        stamp_txt = ""
        if stamp.get("BUILD_DATE", "0").isdigit() and int(stamp["BUILD_DATE"]) > 0:
            stamp_txt = "构建时间 <code>%s</code>（epoch %s）" % (
                time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(int(stamp["BUILD_DATE"]))), stamp["BUILD_DATE"])
        sections.setdefault(channel, []).append(
            "<h3>OpenWrt %s <span class=\"small\">（%s，%s）</span></h3>\n"
            "<p>%s　·　%s　·　<a href=\"https://github.com/%s/%s/releases/tag/%s\">Release 页面</a></p>\n"
            "<table><tr><th>文件</th><th>大小</th><th>sha256（前 16 位）</th><th>下载</th></tr>%s</table>"
            % (html.escape(branch), html.escape(tag), "内核 6.12" if branch.startswith("25") else "内核 6.6",
               stamp_txt,
               ("<a href=\"%s\">在线升级清单 %s</a>" % (CHANNELS[channel][2].format(branch=branch), CHANNELS[channel][2].format(branch=branch)))
               if CHANNELS[channel][2] else "无在线升级（手动刷机）",
               OWNER, REPO, html.escape(tag), trs))

    mans = []
    for m in a.manifest:
        dst = os.path.join(a.out, os.path.basename(m))
        # release.yml 直接把清单生成在 site/ 里再传进来；此时源=目标，跳过拷贝
        if not (os.path.exists(dst) and os.path.samefile(m, dst)):
            shutil.copyfile(m, dst)
        mans.append(os.path.basename(m))

    body_sections = []
    for ch in CHANNEL_ORDER:
        if ch not in sections:
            continue
        title, desc, _ = CHANNELS[ch]
        body_sections.append("<h2>%s</h2>\n<p class=\"small\">%s</p>\n%s"
                             % (html.escape(title), html.escape(desc), "\n".join(sections[ch])))
    page = """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NETGEAR R8500 · OpenWrt 自构建固件</title>
<style>%s</style>
</head>
<body>
<h1>NETGEAR R8500 · OpenWrt 自构建固件</h1>
<p>给 NETGEAR R8500（bcm53xx，三频）的 OpenWrt 镜像：上游已把 R8500 标为不可选（<code>DEFAULT := n</code>），
板级无线固件也不在官方树里；本项目补这两件事，其余跟随上游。源码与构建脚本：
<a href="https://github.com/%s/%s">github.com/%s/%s</a>（GitHub Actions 自动构建）。</p>

<div class="warn"><b>刷机前必读</b>：bcm53xx 只有一个 <code>firmware</code> 分区，没有 A/B 回退；
本镜像约 48–51 MiB，超过 nmrpflash 的 32 MiB 上限，<b>不能用它自己救自己</b>。
刷之前请先准备一个小于 32 MiB 的已知可用 <code>.chk</code>（原厂 1.0.2.128 约 31.15 MiB，或 cooluc minimal 约 19.38 MiB），
并确认 <code>board_name</code> 是 <code>netgear,r8500</code>。</div>

<h2>文件怎么选</h2>
<table>
<tr><th>文件</th><th>用途</th></tr>
<tr><td><code>*-squashfs.chk</code></td><td>原厂 Web 界面直接上传；OpenWrt 里 <code>sysupgrade</code>；nmrpflash 恢复</td></tr>
<tr><td><code>*-squashfs.trx</code></td><td>同一镜像去掉 58 字节 NETGEAR 头：<code>sysupgrade</code> / <code>mtd write</code> / CFE TFTP</td></tr>
<tr><td><code>*.manifest</code></td><td>镜像内的软件包清单</td></tr>
</table>
<p class="small">这里的镜像都是<b>通用版</b>：不含任何个人信息，LAN <code>192.168.2.1</code>，三频开放 WiFi
（SSID <code>R8500</code> / <code>R8500-5G-1</code> / <code>R8500-5G-2</code>），root 无密码（首次登录设置）。
刷完默认运行基础系统 + MosDNS（DNS 分流/去广告）；PassWall、ZeroTier、家长控制、DDNS、KMS、磁盘共享等
已安装但默认不自启，需要时在「系统 → 启动项」打开。</p>

%s

<h2>在线升级</h2>
<div class="ok">镜像内置「系统 → 在线升级」页面，读取本站的
<code>fw-25.12.json</code> / <code>fw-24.10.json</code> 清单，只在本分支内提示新版本（不跨 24.10 ↔ 25.12）。
清单里的主下载地址是 GitHub Release 资产（走 <code>api.github.com</code>，国内线路可达），
备用地址是本站的 <code>dl/</code> 副本；下载后校验 sha256，再经 <code>sysupgrade -T</code> 预检才刷写。</div>
<p class="small">命令行等价操作：<code>ota check</code>（检查）→ <code>ota download</code>（下载到 /tmp 并校验）→
LuCI 页面点「刷入」。勾选“保留配置”时，<code>/etc/config/*</code>、ZeroTier 节点身份（<code>/etc/zerotier/</code>）、
dropbear 密钥会随升级保留；不勾选则是全新系统。个人配置请事先用「系统 → 备份/升级 → 生成备份」另行保存。</p>

<footer>
生成时间 %s UTC · 清单文件：%s · 本项目与 NETGEAR / Broadcom 无关，板级无线固件为设备自带专有固件，仅供自有设备使用。
</footer>
</body>
</html>
""" % (CSS, OWNER, REPO, OWNER, REPO, "\n".join(body_sections),
       time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime()),
       "、".join("<code>%s</code>" % html.escape(x) for x in mans) or "（无）")

    with open(os.path.join(a.out, "index.html"), "w", encoding="utf-8") as f:
        f.write(page)
    print("Pages 站点已生成: %s（index.html + %d 个清单 + dl/ 镜像）" % (a.out, len(mans)))


if __name__ == "__main__":
    main()
