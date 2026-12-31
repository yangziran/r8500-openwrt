# NETGEAR R8500 — OpenWrt 自维护构建

上游 OpenWrt 把 R8500 标记为 `DEFAULT := n`，官方固件又缺少两颗板级无线固件，导致所有
通用发行版都出不了 R8500 镜像。本仓库**从零搭建构建环境，独立维护** OpenWrt 24.10 / 25.12
两个分支的自构建镜像，由 GitHub Actions 自动构建。构建方案与第三方软件清单参考了
[cooluc 的 R8500 固件](https://r8500.cooluc.com/)，但**本项目不是 cooluc 的分支、续作或继任项目**，
版本与发布体系也完全独立：

- 对上游只需两处改动：让 R8500 profile 可选 + 注入板级无线 blob；
- push 自动校验配置（`CHECK_ONLY`）；推 OpenWrt 版本 tag（如 `v25.12.7`，或手动触发）完成编译并发布 Release 与在线升级清单。

> ⚠️ **这是社区自维护固件，不是 NETGEAR 或 OpenWrt 官方产物。** 刷机有变砖风险，
> 无串口条件下唯一的后路是 nmrpflash 救砖——刷之前请务必先读「刷机」一节。

**已验证状态**（截至 2026-12）：本项目已成功构建并通过真机测试。24.10.8 与 25.12.6
两个分支均已在真机刷机验证——三频 WiFi、7 网口、WAN/DNS/LuCI、IPv4 + IPv6 中继冷启动、
USB 供电、在线升级端到端（含保留配置刷写）全部通过。**USB 端口供电自 v4 起修复**
（v1–v3 不供电）。

> 说明：v1-25.12.6 的 CI 产物已在真机完成回归：OTA 在线升级（保留配置）、上传镜像
> 清配置刷机、配置备份还原三条路径均通过，升级/还原后网络、无线、DNS、frpc、证书等
> 配置逐项保留并生效。清配置刷机暴露的两个出厂问题（25.12 无线 AP 默认禁用、LAN 未
> 改段）已在 v2 修复；v1 出厂刷入后需在「网络 → 无线」手动启用射频。USB 端口供电
> （R8500 的供电脚 chipcommon GPIO0 上游设备树从未声明）在 **v4** 修复：固件内置
> `r8500-usb-power` 开机自动上电，v1–v3 的 USB 不供电。v4 的四个镜像均已用
> tools/verify-image.sh 做镜像级校验（含隐私基线）；24.10 发布版已在真机清配置刷机
> 验证，minimal 通道的发布版 CI 产物目前只有镜像级校验，尚未上真机。
>
> **版本沿革**：v1 首发；v2 修复 25.12 清配置刷入后无线 AP 默认禁用、LAN 未改段，
> 以及配置还原后 frpc 不自启；v3 无功能变化；**v4 修复 USB 端口供电**。
> 当前发布版本号跟随 OpenWrt 版本 tag，最新版本以 Releases 页为准。

---

## 固件特性

| 类别 | 默认状态 |
|---|---|
| LuCI | 简体中文；bootstrap 主题；菜单整理为状态 / 系统 / 服务 / 网络四组 |
| 网络 | LAN `192.168.2.1`；与上级同段冲突时自动换段（多个候选逐个探测） |
| 无线 | 三频默认开启（`R8500` / `R8500-5G-1` / `R8500-5G-2`，开放网络）；**密码故意不预置**，联网后在 LuCI 设置；root 密码首次登录时强制设置 |
| DNS | MosDNS 分流 + 去广告（geosite 广告库，离线可用）；国内上游腾讯 DoH `doh.pub` + 阿里 DoH `dns.alidns.com`，明文回退 `119.29.29.29` / `223.5.5.5` / `180.76.76.76`；国外明文 `8.8.8.8` / `8.8.4.4` / `1.0.0.1` |
| IPv6 | 自适应：上游委派前缀→服务器模式分 /64；光猫路由模式→中继（NDP 代理）；上游不通→仅 ULA，不产生"有地址却不通"的黑洞 |
| Web | nginx（`luci-nginx`）替代 uhttpd；`/ubus`（`nginx-mod-ubus`）内置 `list` 自研安全加固补丁（去重/512 路径上限/2 MiB 响应与批处理预算/严格类型与判空检查，对应 `nginx` 包 release 比上游 +1）；经反向代理 / 隧道访问 LuCI 时 HTTP 跳转修复；自签 HTTPS 证书有效期至 9999 年，一次生成不再续期 |
| 安全加固 | `ddns-scripts` 已修复 GHSA-69pg-g68q-w734（DNS 应答 TXT 经 `eval` 以 root 执行命令）：24.10.8 / 25.12.6 回移植上游校验补丁（release +1），25.12.7 自带 `2.8.7-r3` 修复；保留 `drill` 排障工具，DDNS 默认关闭 |
| 软件 | 软件源走清华 TUNA 镜像；时区 `Asia/Shanghai`，NTP 用国内源 |
| 服务 | 开机自启白名单：基础系统 + **MosDNS** + **带宽监视**；其余扩展（DDNS、KMS、PassWall、ZeroTier、UPnP、AirConnect、WoL、EQoS、定时重启、网络共享、USB 打印机、DAWN 双频引导等）**已安装、不自启、不运行**，在「系统 → 启动项」打开即用 |
| USB 存储 | `block-mount` + ext4 / exFAT / NTFS3 / BTRFS / VFAT 内核模块齐全；端口供电自 v4 起由固件内置 `r8500-usb-power` 提供，U 盘即插即用；磁盘管理 / 网络共享页面内置 |
| 排障 | `tcpdump` / `ethtool` / `drill` / `iperf3` 已内置；WAN 连接 20 秒后自动生成只读体检报告 `/tmp/r8500-wandiag.log` |
| 在线升级 | LuCI「系统 → 在线升级」（OTA），只在本通道内提示新版本，支持保留配置刷写 |
| 已移除 | watchcat（双 NAT 下会周期性重启整机）、attendedsysupgrade（会刷掉板级 blob）、锐捷认证、USB 无线网卡固件 |

第三方软件清单参考 cooluc 归档的列表，自行增删：PassWall（不含 sing-box）、ZeroTier、KMS、
AirConnect、WoL、家长控制（oaf）、Socat、EQoS、带宽监视（nlbwmon）、frpc、DDNS、
UPnP、TTYD 终端、文件管理器、自定义命令等，见 `r8500.packages`。
PassWall 不带任何节点；ZeroTier 不带 Network ID——都需自行配置。

---

## 下载与升级

- **GitHub Releases**：**每个 OpenWrt 版本一个独立 Release**（tag 与 OpenWrt 版本号一致，
  例如 `v25.12.7`），该分支的 releases / minimal 通道资产放在同一 tag 下，每个变体提供
  `.chk` / `.trx` 与 `SHA256SUMS`（minimal 变体文件名带 `-minimal` 中缀）；
  不把不同 OpenWrt 分支（如 24.10 与 25.12）混进同一个合并 Release
  - `releases` — 完整版：OpenWrt 最新 release tag + 全部第三方软件，带在线升级（推荐）
  - `minimal` — 最小版：同一 tag，无第三方插件（官方源的 ddns / frpc / upnp / ksmbd /
    ttyd 等仍在），无在线升级；约 19 MiB，**小于 32 MiB，nmrpflash 可直接刷**
- **路由器在线升级**：LuCI → 系统 → 在线升级（仅完整版带此页面）。
  检查清单 → 下载 → sha256 校验 → `sysupgrade -T` 预检 → 刷写；
  可勾选保留配置（`/etc/config/*`、SSH 主机密钥等随升级保留）。
- **GitHub Pages 下载站**：按通道分节的静态页面，含文件表、哈希与刷机提示。

---

## 刷机

### `.chk` 与 `.trx` 的区别

| 文件 | 内容 | 用在哪 | 别用在哪 |
|---|---|---|---|
| `*-squashfs.chk` | 58 B NETGEAR 头 + 标准 TRX | 原厂 Web UI、`sysupgrade`、`nmrpflash` | — |
| `*-squashfs.trx` | 同一镜像剥掉 58 B 头 | `sysupgrade`、`mtd write`、CFE TFTP | **原厂 Web UI / nmrpflash 不认** |

sysupgrade 原生接受 `.chk`（`platform.sh` 认 `U12H334T00_NETGEAR`），
不需要 `-F`、不需要 metadata。

### 三条刷入路径（都不需要串口）

**① 从 OpenWrt 用 sysupgrade（最省事）**

```bash
scp openwrt-*-netgear_r8500-squashfs.chk root@192.168.1.1:/tmp/r8500.chk
ssh root@192.168.1.1 'sysupgrade -v -n /tmp/r8500.chk'
```

`-n` 不保留配置——首次刷建议清干净（旧固件的 `/etc/config` 段可能不被认识）；
同分支小版本升级可以去掉 `-n`。若报 `Image check failed`，别加 `-F`，
改走路径 ③。

**② 原厂 Web UI**：高级 → 管理 → 路由器升级 → 上传 `.chk`。
适合从原厂首次刷入。

**③ nmrpflash（网线直连，兼作救砖通道）**：NMRP 在 bootloader 阶段跑，
不需要系统能启动。步骤：

1. 网线接 **LAN1**，电脑网卡设 `192.168.1.2/24`，`nmrpflash -L` 记下接口名；
2. 输好命令别回车：`nmrpflash -i <iface> -f <固件>.chk -T 1800`
3. 关机 → 开机 → **电源灯亮起约 5–7 秒时回车**；
4. 看到 `Reboot your device now.` 再断电重启。

### 刷之前必须备好的回退链

- **32 MiB 硬限制**：nmrpflash 的 TFTP 上限约 32 MiB，超限的镜像刷不进去也传不回来。
  自编完整版约 48–51 MiB，**救砖必须用手里的这两份**：
  - NETGEAR 官方 `R8500-V1.0.2.128_1.0.97.chk`（31.15 MiB，
    [官方下载](https://kb.netgear.com/000060249/R8500-Firmware-Version-1-0-2-128)）；
  - 或本仓库 minimal 通道的镜像（< 32 MiB）。
- **OpenWrt 下 reset 按钮无效**（`gpio-key` 不工作），刷挂后直接上 nmrpflash。
- **从 OpenWrt 回原厂只能用 nmrpflash**（原厂 Web UI 此时已不存在）。
  原厂 1.0.2.160（32.52 MiB）超限且有多枚未修复 CVE，救砖别用它。

> ⚠️ R8500 的 bcm53xx sysupgrade 覆盖单个 `firmware` 分区，没有 A/B 安全网。
> 刷任何镜像前，先把官方 1.0.2.128 的 zip 下载到电脑解出 `.chk` 留好。

---

## 从源码构建

构建必须在 **x86_64 GNU/Linux 或 WSL2**（macOS 不行）。装好
[OpenWrt 官方构建依赖](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem)。

```bash
# ① 只验配置：clone + feeds + defconfig，不下载不编译，几分钟
CHECK_ONLY=1 bash build.sh
#    必须看到 CONFIG_TARGET_bcm53xx_generic_DEVICE_netgear_r8500=y
#    以及 CONFIG_PACKAGE_r8500-firmware=y / r8500-defaults=y

# ② 完整编译（默认 BRANCH=24.10），产物在 openwrt/bin/targets/bcm53xx/generic/
bash build.sh

# ③ 25.12 分支同理
CHECK_ONLY=1 BRANCH=25.12 bash build.sh
BRANCH=25.12 bash build.sh

# 发布前全量重编（保留工具链，内核与全部包从源码重编）
FRESH=1 bash build.sh
```

### build.sh 参数

| 变量 | 默认 | 说明 |
|---|---|---|
| `BRANCH` | `24.10` | `25.12` 为较新分支，自动换源码树与版本 tag |
| `VERSION` | `v24.10.8` / `v25.12.6` | 覆盖 tag |
| `MODE` | `flash` | `initramfs` 只出内存镜像（需串口试机，可忽略） |
| `CHECK_ONLY` | `0` | `1` = 只验配置不编译 |
| `THIRD_PARTY` | `1` | `0` = 最小版，不编第三方软件 |
| `FEEDS` | `locked` | 按 `feeds.lock` 的 commit 取第三方源（可复现）；`latest` 升级并回写 lock |
| `MIRROR` | `cn` | 设备端软件源：清华 TUNA / `official` 官方 |
| `FRESH` | 未设 | `1` = 先 `make clean` 再编（发布用） |
| `GH_PROXY` | 未设 | git clone 回退用的 GitHub 加速前缀 |
| `JOBS` / `SRC` / `SEED` | 自动 | 并行数 / 源码树位置 / 自定义种子 |

产物体积超过 32 MiB（nmrpflash 上限）或 80 MiB（固件分区告警）时脚本会提示。

### GitHub Actions

- **push 自动跑 check**：`CHECK_ONLY` 验证 defconfig 能保住 R8500 profile 与本地包，
  不编译，约 10 分钟。
- **版本号规则**：**首发跟 OpenWrt 版本号**（如 `v25.12.7`），**重发不加后缀，直接删除旧 Release
  用同一版本号重发**（git tag 保留不动）。同名重发后新旧包区分看构建时间与 sha256；OTA 按
  `BUILD_DATE`（epoch 秒）递增判断，不受同名影响。
- **手动跑 Release（也是重发的推荐入口）**：Actions → Release R8500 → Run workflow
  - `version`：OpenWrt 版本 tag（如 `v25.12.7`），会编译同名的 OpenWrt 源码并作为固件版本号；
    重发就填同一个 `v25.12.7`（只接受 `v24.x.x` / `v25.x.x` 格式，不带 `-1` 等后缀）；
  - `branch`：`both` / `25.12` / `24.10`（`both` 会自动按 `version` 收窄到它所属的分支）；
  - `channels`：`releases` / `releases+minimal` / `releases+minimal+snapshots`；
  - `latest`：哪个分支的 Release 标记为 latest。
  改了代码要重发同名版本时：先把代码合到 `main`，再用 `Run workflow`（基于 `main`）填相同 `version` 即可；
  只重跑不改代码时直接重跑或手动触发均可。构建完成后自动删旧 Release 重建、刷新 OTA 清单与 Pages
  下载页（未重新构建分支的 `fw-*.json` 会保留在站内，不会被整站部署抹掉）。
- **推 tag 自动发布**：推 OpenWrt 点版本 tag（如 `v25.12.7`，不支持 `-1` 之类后缀——同名重发请走手动触发），
  只编译该 tag 对应的分支（`v25.*` → `25.12`，`v24.*` → `24.10`）的对应 OpenWrt 源码，通道固定
  `releases+minimal`。`25.12` 的 Release 标 latest，`24.10` 不标；若同名 Release 已存在会先删再建。
  snapshots 滚动开发版单独发 `snap-<branch>-<date>`，需要时走手动触发。

### 关于专有无线固件（blob）

R8500 的三频 WiFi 依赖两颗 Broadcom 板级固件
（`brcmfmac4366b/c-pcie.netgear,r8500.bin`），只能取自 NETGEAR 原厂固件，
**不允许公开再分发**。因此：

- 仓库只携带加密包 `blobs.tar.gz.gpg`，CI 构建时在运行器上解密使用；
- 明文 `.bin` 被 `.gitignore` 排除，workflow 还有一道 guard：
  仓库里出现明文 blob 会直接构建失败；
- 想本地构建的话，用 `extract_blobs.py` 从你合法持有的 R8500 固件镜像中自行提取
  （纯 Python，依赖见 `requirements.txt`，提取完自动比对哈希）。

---

## 仓库结构

```
build.sh                    唯一构建脚本（BRANCH=24.10 / 25.12）
r8500.seed                  .config 种子（target + 最小必需包 + 第三方软件开关）
r8500.packages              第三方软件清单（逐个检查，feed 缺的自动跳过）
feeds.lock                  第三方 feed 的精确 commit 锁定（FEEDS=latest 升级并回写）
extract_blobs.py            从原厂/归档 .chk 提取两颗板级 blob（纯 Python，可选工具）
requirements.txt            extract_blobs.py 的依赖（版本已固定）
blobs.tar.gz.gpg            加密的板级 blob（CI 构建时解密）
package/r8500-firmware/     板级 blob 的 buildroot 本地包定义
package/r8500-defaults/     首次启动默认值（中文、网络、无线、DNS、菜单、nginx 等）
tools/gen-ota-manifest.py   由镜像生成在线升级清单 fw-<branch>.json
tools/gen-pages.py          生成 GitHub Pages 下载站（纯静态页）
.github/workflows/          check.yml（push 验配置）/ release.yml（手动发布）
```

---

## 风险与限制

- **无串口 = 没有 A/B 安全网**：sysupgrade 覆盖单个 `firmware` 分区，
  reset 按钮在 OpenWrt 下无效，唯一后路是 nmrpflash。
- **板级 blob 是 2021 年冻结的闭源固件**，不随内核更新。每次升级都要回归验证
  三频 WiFi、USB 供电、7 网口。
- **上游 diff 不完整**：当年 cooluc 的内核/板级补丁仓库已 404，无法排除还有未复现的
  改动——这是"编译成功却功能不全"最可能的来源。
- **别退回原厂当长期方案**：NETGEAR 已停止支持，且 2024 年披露多枚未修复的
  高危命令注入 CVE。原厂镜像只作救砖回退。
- **天花板**：这条路只是把 24.10.x 的安全维护再延长一段。三频有源天线依赖闭源固件，
  结构性缺口不会消失；中长期更现实的做法是把它降级为纯 AP / 交换机，
  主路由换成有持续支持的设备。

---

## 致谢与参考

- [cooluc R8500 归档站](https://r8500.cooluc.com/)（构建方案与软件清单的参考来源；
  含完整版固件与 [recovery 救砖步骤](https://r8500.cooluc.com/recovery/)）
- [OpenWrt 设备页：Netgear R8500](https://openwrt.org/toh/netgear/r8500)
- [上游 USB 供电问题 openwrt#15115](https://github.com/openwrt/openwrt/issues/15115)（上游未修复；本仓库 v4 起用固件内置 `r8500-usb-power` 解决）
- [恩山原帖（R8500 刷机与更新日志）](https://www.right.com.cn/forum/thread-8362777-1-1.html)
- [nmrpflash](https://github.com/jclehner/nmrpflash)（已测型号含 R8500、32 MiB TFTP 上限）
- [R8000 用 nmrpflash 刷 OpenWrt `.chk` 的实例](https://forum.openwrt.org/t/fixed-23-05-0-netgear-r8000-build/175991/3)
- [NETGEAR 官方固件 1.0.2.128](https://kb.netgear.com/000060249/R8500-Firmware-Version-1-0-2-128)（救砖回退用）
- [`.chk` 头格式（mkchkimg）](https://github.com/openwrt/firmware-utils/blob/master/src/mkchkimg.c)
- [OpenWrt 构建系统文档](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem)

## 许可与免责

- OpenWrt 源码与其含有的软件遵循各自的许可证（主要为 GPL-2.0 / GPL-3.0）；
- 两颗板级 blob 来自 NETGEAR 原厂固件，版权归 Broadcom / NETGEAR 所有，
  本仓库仅以加密形式携带、供自建设备使用；
- 本项目按"现状"提供，无任何担保；刷机前请评估风险并备好回退链。
