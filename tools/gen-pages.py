#!/usr/bin/env python3
"""生成 GitHub Pages 下载站（纯静态，不依赖 GitHub API）。

输出目录结构：
  site/index.html          下载页（版本、文件、sha256、下载链接、刷机说明）
  site/fw-<branch>.json    在线升级清单（由 gen-ota-manifest.py 生成后拷进来）
  site/dl/<tag>/*.chk      镜像的 Pages 副本，作为 OTA 的备用下载地址
  site/.nojekyll

用法：
  python3 tools/gen-pages.py --out site \
      --release releases:25.12=v25.12.7=dist/r8500-25.12-releases \
      --release minimal:25.12=v25.12.7=dist/r8500-25.12-minimal \
      --manifest site/fw-25.12.json --manifest site/fw-24.10.json
"""
import argparse
import hashlib
import html
import json
import os
import re
import shutil
import sys
import time

OWNER = "yangziran"
REPO = "r8500-openwrt"
PAGES = "https://%s.github.io/%s" % (OWNER, REPO)
# 外链一律新开标签页，避免把下载站本身替换掉
EXT = ' target="_blank" rel="noopener"'


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def mib(n):
    return "%.1f MiB" % (n / 1048576.0)


def ext_link(url, text):
    """外链：新开标签页，不把下载站本身替换掉。"""
    return '<a href="%s"%s>%s</a>' % (html.escape(url), EXT, html.escape(text))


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
                    help="[channel:]branch=tag=目录，例如 releases:25.12=v25.12.7=images/25.12.7；可多次")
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
            links = "<a href=\"%s%s\"%s>GitHub</a>" % (gh, html.escape(n), EXT)
            if not a.no_mirror and n.endswith(".chk"):
                links += " · <a href=\"dl/%s/%s\">镜像</a>" % (html.escape(tag), html.escape(n))
            trs += ("<tr><td><code>%s</code></td><td>%s</td><td><code>%s…</code></td><td>%s</td></tr>"
                    % (html.escape(n), mib(sz), h[:16], links))
        stamp_txt = ""
        bd = stamp.get("BUILD_DATE", "0")
        if bd.isdigit() and int(bd) > 0:
            stamp_txt = "构建时间 <code>%s</code>（epoch %s）" % (
                time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(int(bd))), bd)
        sections.setdefault(channel, []).append(
            "<h3>OpenWrt %s <span class=\"small\">（%s，%s）</span></h3>\n"
            "<p>%s　·　%s　·　<a href=\"https://github.com/%s/%s/releases/tag/%s\"%s>Release 页面</a></p>\n"
            "<table><tr><th>文件</th><th>大小</th><th>sha256（前 16 位）</th><th>下载</th></tr>%s</table>"
            % (html.escape(branch), html.escape(tag), "内核 6.12" if branch.startswith("25") else "内核 6.6",
               stamp_txt,
               ("<a href=\"%s\"%s>在线升级清单 %s</a>" % (CHANNELS[channel][2].format(branch=branch), EXT, CHANNELS[channel][2].format(branch=branch)))
               if CHANNELS[channel][2] else "无在线升级（手动刷机）",
               OWNER, REPO, html.escape(tag), EXT, trs))

    mans = []
    for m in a.manifest:
        dst = os.path.join(a.out, os.path.basename(m))
        # release.yml 直接把清单生成在 site/ 里再传进来；此时源=目标，跳过拷贝
        if not (os.path.exists(dst) and os.path.samefile(m, dst)):
            shutil.copyfile(m, dst)
        mans.append(os.path.basename(m))

    # 只发布部分分支时，release.yml 会把线上未重建的 fw-*.json 保留到 site/ 里；
    # 这里把它们也渲染进下载区（标注“本次未更新”），避免下载页只剩本次发布的分支。
    fresh = set(mans)
    for fn in sorted(os.listdir(a.out)):
        if not fn.startswith("fw-") or not fn.endswith(".json") or fn in fresh:
            continue
        if fn.startswith("fw-snap-") and fn[len("fw-snap-"):-len(".json")] in ("24.10", "25.12"):
            channel, branch = "snapshots", fn[len("fw-snap-"):-len(".json")]
        elif fn[3:-len(".json")] in ("24.10", "25.12"):
            channel, branch = "releases", fn[3:-len(".json")]
        else:
            continue
        try:
            doc = json.load(open(os.path.join(a.out, fn), encoding="utf-8"))
            entry = (doc.get("netgear,r8500") or [{}])[0]
        except Exception:
            continue
        bd = str(entry.get("build_date", ""))
        h = str(entry.get("sha256sum", ""))
        stamp_txt = ""
        if bd.isdigit() and int(bd) > 0:
            stamp_txt = "构建时间 <code>%s</code>（epoch %s）" % (
                time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime(int(bd))), bd)
        tag, fname, browser_url = "", "", ""
        for u in entry.get("mirror", []) + ([entry.get("url", "")] if entry.get("url") else []):
            m_dl = re.search(r"/releases/download/([^/]+)/([^/?#]+)", u)
            if m_dl and not tag:
                tag, fname, browser_url = m_dl.group(1), m_dl.group(2), u
            elif not fname and "/dl/" in u:
                fname = u.rsplit("/", 1)[-1]
        links = ["在线升级清单 <a href=\"%s\"%s>%s</a>" % (html.escape(fn), EXT, html.escape(fn))]
        if tag:
            links.append(ext_link("https://github.com/%s/%s/releases/tag/%s" % (OWNER, REPO, tag), "Release 页面"))
        if browser_url:
            links.append(ext_link(browser_url, "下载镜像（.chk）"))
        sections.setdefault(channel, []).append(
            "<h3>OpenWrt %s <span class=\"small\">（本次未重新构建，沿用线上已有版本）</span></h3>\n"
            "<p>%s　·　%s</p>\n"
            "<p class=\"small\">sha256（前 16 位）：<code>%s</code></p>"
            % (html.escape(branch), stamp_txt, "　·　".join(links), html.escape(h[:16])))

    body_sections = []
    for ch in CHANNEL_ORDER:
        if ch not in sections:
            continue
        title, desc, _ = CHANNELS[ch]
        body_sections.append("<h2>%s</h2>\n<p class=\"small\">%s</p>\n%s"
                             % (html.escape(title), html.escape(desc), "\n".join(sections[ch])))
    channel_table = (
        "<table><tr><th>通道</th><th>说明</th><th>在线升级</th></tr>"
        "<tr><td><b>正式版 Releases</b></td><td>基于 OpenWrt 最新 Releases tag 与软件包编译，含全部第三方软件（推荐）</td><td>✅</td></tr>"
        "<tr><td><b>轻量版 Minimal</b></td><td>同一 tag，无第三方插件；约 18–20 MiB，小于 nmrpflash 的 32 MiB 上限，救砖时可直接刷</td><td>❌（手动刷机）</td></tr>"
        "<tr><td><b>开发版 Snapshots</b></td><td>基于 openwrt-24.10 / 25.12 分支尖端编译，未真机回归，谨慎刷入（默认不发布）</td><td>✅</td></tr></table>"
        "<p class=\"small\">镜像按 OpenWrt 分支（24.10 内核 6.6 / 25.12 内核 6.12）区分；"
        "按当前运行的分支选择，不跨分支升级。</p>")

    page = """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>NETGEAR R8500 · OpenWrt 自构建固件</title>
<style>%(css)s</style>
</head>
<body>
<h1>OpenWrt for NETGEAR R8500</h1>
<p>适用于 Nighthawk X8 AC5300 三频路由器的 OpenWrt 自构建固件：上游已把 R8500 标为不可选
（<code>DEFAULT := n</code>）、板级无线固件也不在官方树里，本项目补这两件事，其余跟随上游；
由 GitHub Actions 自动构建。源码与构建脚本：%(repo)s。</p>

<h2>版本信息</h2>
%(channels)s

<h2>默认信息</h2>
<table>
<tr><th>项</th><th>值</th></tr>
<tr><td>管理地址</td><td><code>https://192.168.2.1</code>（http:// 会自动跳转；与上级网段冲突时自动换段）</td></tr>
<tr><td>账户 / 密码</td><td><code>root</code> / 无（首次登录时设置）</td></tr>
<tr><td>WiFi</td><td>三频出厂开放、<b>无密码</b>：SSID <code>R8500</code> / <code>R8500-5G-1</code> / <code>R8500-5G-2</code>；首次登录后请在「网络 → 无线」设置密码</td></tr>
<tr><td>界面 / 时区</td><td>简体中文（bootstrap 主题）/ Asia/Shanghai</td></tr>
</table>

<h2>下载</h2>
%(downloads)s

<h2>基本状况</h2>
<table>
<tr><th>基本</th><th>状态</th><th>基本</th><th>状态</th></tr>
<tr><td>三频 WiFi（2.4G / 5G-1 / 5G-2）</td><td>✅</td><td>LAN / WAN / 交换机 7 网口</td><td>✅</td></tr>
<tr><td>USB 2.0 / 3.0 存储（ext4 / exFAT / NTFS3 / BTRFS / VFAT）</td><td>✅</td><td>在线 OTA 升级（正式版）</td><td>✅</td></tr>
<tr><td>MosDNS 分流 + 去广告（默认运行）</td><td>✅</td><td>带宽监控 nlbwmon（默认运行）</td><td>✅</td></tr>
<tr><td>IPv6 自适应（前缀委派 / 中继 / 仅 ULA）</td><td>✅</td><td>自签 HTTPS 证书 9999 年（一次生成）</td><td>✅</td></tr>
<tr><td>保留配置升级（配置 / 证书 / SSH 密钥随升级保留）</td><td>✅</td><td>frpc / 反代下 LuCI 的 HTTPS 修复</td><td>✅</td></tr>
<tr><td>Watchcat</td><td>❌ 双 NAT 下会周期性重启，已移除</td><td>attendedsysupgrade</td><td>❌ 会刷掉板级 blob，已移除</td></tr>
<tr><td>锐捷认证</td><td>❌ 校园网专用，已移除</td><td>sing-box</td><td>❌ PassWall 不含，省约 15 MB</td></tr>
</table>

<h2>内置插件</h2>
<table>
<tr><th>插件</th><th>状态</th><th>插件</th><th>状态</th></tr>
<tr><td>PassWall</td><td>✅</td><td>MosDNS</td><td>✅</td></tr>
<tr><td>动态 DNS</td><td>✅</td><td>KMS 服务器</td><td>✅</td></tr>
<tr><td>FRP 客户端</td><td>✅</td><td>ZeroTier</td><td>✅</td></tr>
<tr><td>网络唤醒</td><td>✅</td><td>AirConnect</td><td>✅</td></tr>
<tr><td>家长控制（应用过滤）</td><td>✅</td><td>IP 限速（EQoS）</td><td>✅</td></tr>
<tr><td>Socat</td><td>✅</td><td>带宽监控（nlbwmon）</td><td>✅</td></tr>
<tr><td>网络共享（SMB）</td><td>✅</td><td>USB 打印机</td><td>✅</td></tr>
<tr><td>TTY 终端</td><td>✅</td><td>自定义命令</td><td>✅</td></tr>
<tr><td>磁盘管理</td><td>✅</td><td>定时重启</td><td>✅</td></tr>
<tr><td>文件管理器</td><td>✅</td><td>释放内存</td><td>✅</td></tr>
<tr><td>UPnP</td><td>✅</td><td>Argon 主题（可选）</td><td>✅</td></tr>
</table>
<p class="small">除 MosDNS、带宽监控与（已配置时的）frpc 外，以上插件均已安装但默认不自启，需要时在「系统 → 启动项」打开；
PassWall 不带节点、ZeroTier 不带 Network ID，需自行配置；UPnP 默认关闭。</p>

<h2>固件刷写</h2>
<div class="warn"><b>刷机前必读</b>：bcm53xx 只有一个 <code>firmware</code> 分区，没有 A/B 回退；
正式版镜像约 48–51 MiB，超过 nmrpflash 的 32 MiB 上限，<b>不能用它自己救自己</b>。
刷之前请先准备一个小于 32 MiB 的已知可用 <code>.chk</code>（原厂 1.0.2.128 约 31.15 MiB，或本站 minimal 通道的镜像），
并确认 <code>board_name</code> 是 <code>netgear,r8500</code>。</div>
<table>
<tr><th>文件</th><th>用途</th></tr>
<tr><td><code>*-squashfs.chk</code></td><td>原厂 Web 界面直接上传；OpenWrt 里 <code>sysupgrade</code>；nmrpflash 恢复</td></tr>
<tr><td><code>*-squashfs.trx</code></td><td>同一镜像去掉 58 字节 NETGEAR 头：<code>sysupgrade</code> / <code>mtd write</code> / CFE TFTP</td></tr>
<tr><td><code>*.manifest</code></td><td>镜像内的软件包清单</td></tr>
</table>
<p>① 原厂固件：「高级 → 管理 → 路由器升级」上传 <code>.chk</code>；
② 已在 OpenWrt：LuCI「系统 → 备份/升级」或 <code>sysupgrade /tmp/xxx.chk</code>（加 <code>-n</code> 不保留配置）；
③ 救砖 / 恢复原厂：nmrpflash（见下节）。完整清单见 %(readme)s。</p>

<h2>恢复官方固件（nmrpflash）</h2>
<p>从 OpenWrt 回原厂只能用 nmrpflash（原厂 Web UI 此时已不存在）。准备：电脑一台、网线接路由器 <b>LAN1</b>、
<code>nmrpflash</code>（Windows 需先装 WinPcap / Npcap）、原厂固件 %(stock)s
（解出 <code>.chk</code>，31.15 MiB，刚好在 32 MiB 上限内；更新的 1.0.2.160 为 32.52 MiB，超限救不了砖）。</p>
<ol>
<li>电脑网卡设 <code>192.168.1.2 / 255.255.255.0</code>，网关 <code>192.168.1.1</code>；</li>
<li><code>nmrpflash -L</code> 记下对应 192.168.1.2 的接口名（如 <code>net21</code>）；</li>
<li>先输好命令但<b>别回车</b>：<code>nmrpflash -i net21 -f R8500-V1.0.2.128_1.0.97.chk -T 1800</code>；</li>
<li>关机 → 开机 → <b>电源灯亮起约 5–7 秒时回车</b>（时机不对就重来，快几秒或慢几秒）；</li>
<li>看到 <code>Reboot your device now.</code> 再断电重启。</li>
</ol>
<p class="small">nmrpflash 的 TFTP 上限约 32 MiB：超过的镜像（含本站正式版）刷不进去也救不回来，
所以回退固件只能用上面这份原厂镜像或本站 minimal 通道。OpenWrt 下 reset 按钮无效，刷挂后直接走本流程。</p>

<h2>在线升级</h2>
<div class="ok">镜像内置「系统 → 在线升级」页面，读取本站的
<code>fw-25.12.json</code> / <code>fw-24.10.json</code> 清单，只在本分支内提示新版本（不跨 24.10 ↔ 25.12）。
清单里的主下载地址是 GitHub Release 资产（走 <code>api.github.com</code>，国内线路可达），
备用地址是本站的 <code>dl/</code> 副本；下载后校验 sha256，再经 <code>sysupgrade -T</code> 预检才刷写。</div>
<p class="small">命令行等价操作：<code>ota check</code>（检查）→ <code>ota download</code>（下载到 /tmp 并校验）→
LuCI 页面点「刷入」。勾选“保留配置”时，<code>/etc/config/*</code>、ZeroTier 节点身份（<code>/etc/zerotier/</code>）、
dropbear 密钥、nginx 证书会随升级保留；不勾选则是全新系统。个人配置请事先用「系统 → 备份/升级 → 生成备份」另行保存。</p>

<footer>
开源地址：%(repo)s · 生成时间 %(generated)s UTC · 清单文件：%(manifests)s<br>
本项目与 NETGEAR / Broadcom 无关；板级无线固件为设备自带专有固件，仅供自有设备使用。
</footer>
</body>
</html>
""" % dict(
        css=CSS,
        repo=ext_link("https://github.com/%s/%s" % (OWNER, REPO),
                      "github.com/%s/%s" % (OWNER, REPO)),
        channels=channel_table,
        downloads="\n".join(body_sections),
        readme=ext_link("https://github.com/%s/%s/blob/main/README.md" % (OWNER, REPO), "README"),
        stock=ext_link("https://www.downloads.netgear.com/files/GDC/R8500/R8500-V1.0.2.128_1.0.97.zip",
                       "R8500-V1.0.2.128_1.0.97.zip"),
        generated=time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime()),
        manifests="、".join("<code>%s</code>" % html.escape(x) for x in mans) or "（无）")

    with open(os.path.join(a.out, "index.html"), "w", encoding="utf-8") as f:
        f.write(page)
    print("Pages 站点已生成: %s（index.html + %d 个清单 + dl/ 镜像）" % (a.out, len(mans)))


if __name__ == "__main__":
    main()
