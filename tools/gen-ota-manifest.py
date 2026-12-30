#!/usr/bin/env python3
"""生成 R8500 在线升级清单 fw-<branch>.json。

清单格式（build.sh 4c 补丁后的 luci-app-ota 能读懂）：
{
  "netgear,r8500": [
    {
      "build_date": "<epoch 秒>",          # 取自镜像旁边的 .release 戳，与固件 /etc/r8500-release 一致
      "sha256sum": "<.chk 的 sha256>",
      "url": "<主地址>",
      "mirror": ["<备用地址>", ...]        # 主地址失败时依次尝试（可选，最多 4 个）
    }
  ]
}

主地址的选择：
  * 给了 --asset-url（CI 在 GitHub Release 建好后取到的 API 资产端点）→ 用它。
    https://api.github.com/repos/<owner>/<repo>/releases/assets/<id> 是办公室电信线路上
    实测能下载的 GitHub 地址（github.com 本身超时），请求必须带
    Accept: application/octet-stream（固件里的 ota 脚本已加）。
  * 否则用 https://github.com/<owner>/<repo>/releases/download/<tag>/<file>。
备用地址默认带上 GitHub 下载页地址；国内镜像（自建 Caddy/对象存储）用 --mirror 追加。

用法：
  python3 tools/gen-ota-manifest.py --chk <镜像.chk> --release-file <同名.release> \
      --tag v25.12.7 --out fw-25.12.json [--asset-url URL] [--mirror URL]...
"""
import argparse
import hashlib
import json
import os
import sys

OWNER = "yangziran"
REPO = "r8500-openwrt"
PAGES = "https://%s.github.io/%s" % (OWNER, REPO)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def read_stamp(path):
    d = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, v = line.split("=", 1)
                d[k] = v
    return d


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--chk", required=True, help="镜像 .chk 路径")
    ap.add_argument("--release-file", required=True, help="build.sh 生成的同名 .release 戳文件")
    ap.add_argument("--tag", required=True, help="Release 标签，例如 v25.12.7（OpenWrt 版本号）")
    ap.add_argument("--out", required=True, help="输出的 fw-<branch>.json")
    ap.add_argument("--asset-url", default="", help="主地址（CI 传 GitHub API 资产端点）")
    ap.add_argument("--mirror", action="append", default=[], help="额外备用地址，可多次")
    a = ap.parse_args()

    if not os.path.isfile(a.chk):
        sys.exit("!! 镜像不存在: %s" % a.chk)
    if not os.path.isfile(a.release_file):
        sys.exit("!! 戳文件不存在: %s（build.sh 会在 .chk 旁生成同名 .release）" % a.release_file)
    stamp = read_stamp(a.release_file)
    bd = stamp.get("BUILD_DATE", "0")
    if not bd.isdigit() or int(bd) <= 0:
        sys.exit("!! %s 里没有有效的 BUILD_DATE（值=%r）" % (a.release_file, bd))

    name = os.path.basename(a.chk)
    urls = []
    if a.asset_url:
        urls.append(a.asset_url)
    urls.append("https://github.com/%s/%s/releases/download/%s/%s" % (OWNER, REPO, a.tag, name))
    urls.append("%s/dl/%s/%s" % (PAGES, a.tag, name))
    for m in a.mirror:
        if m not in urls:
            urls.append(m)

    entry = {"build_date": bd, "sha256sum": sha256(a.chk), "url": urls[0]}
    if len(urls) > 1:
        entry["mirror"] = urls[1:]
    doc = {"netgear,r8500": [entry]}
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("%s: build_date=%s sha256=%s…" % (a.out, bd, entry["sha256sum"][:16]))
    print("  url    = %s" % urls[0])
    for m in entry.get("mirror", []):
        print("  mirror = %s" % m)


if __name__ == "__main__":
    main()
