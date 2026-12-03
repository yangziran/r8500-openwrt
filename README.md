# NETGEAR R8500 自维护构建

cooluc 已于 **2025-09-15** 停止 R8500 固件更新，最终版是 OpenWrt 24.10.2。
本目录是在此之后继续自己出镜像的方案：上游把 R8500 标了 `DEFAULT := n`，
私有 blob 与私有补丁没进官方树，所以要补的只有两件事 —— **让 profile 可选** +
**注入板级无线 blob**。

> **这是一套实验框架，不是一键出可用固件的成品。**
> 基础版（仅板级 blob + 最小包集）已在真机刷机验证：24.10.8 / 25.12.6 两版均刷机成功、
> 三频 WiFi 正常（2026-11-30）。功能扩展版的 25.12.6 个人版 r23 也已刷入真机并逐项回归
> （379 个包、三频、WAN/DNS/frpc/LuCI、IPv4 + IPv6 中继），其余三个变体做过镜像级校验。
> r24 的四个变体已于 2026-12-02 全部构建完成并通过镜像级校验（25.12.6 个人 385 / 通用 390，
> 24.10.8 个人 381 / 通用 386 个包）；**r25** 在 r24 基础上加入在线升级（OTA），四个变体
> （387 / 392 / 383 / 388 包）全部通过镜像级校验，25.12.6 个人版 r25 已刷入真机并完成
> OTA 端到端演练（含保留配置刷写）。刷前仍请备好第 4 节的 nmrpflash 回退链。

---

## 1. 成熟度：现在到哪一步

| 层 | 含义 | 状态 |
|---|---|---|
| 0. 取证 | 源码对比、固件解包、blob 落地 | **已完成**（本机实测） |
| 1. 配置能过 | clone / feeds / `make defconfig` 后 R8500 profile 与本地包仍在 | **已验证**（本机 + Actions，两分支） |
| 2. 能编译 | 工具链 + 内核 + 全部包编译成功，产出 `.chk` / `.trx` | **已验证**（24.10.8 / 25.12.6 各出基础版与功能扩展版） |
| 3. 功能可用 | 三频 WiFi、USB 供电、7 网口、长期稳定 | **25.12.6 个人版 r25 已真机验证**（387 包、三频、WAN/DNS/frpc/LuCI、IPv4 + IPv6 中继冷启动、OTA 端到端含保留配置刷写）；r24 个人版也已回归；24.10.8 基础版已刷机 |

准确说法：**取证、配置、编译全部走通；25.12.6 个人版功能扩展镜像已在真机完成一轮完整回归**。
24.10.8 功能扩展版与两个通用版做过镜像级校验，真机回归仍建议按第 11 节清单走一遍；r24 的
全新构建完成后再补一轮。
**串口不是刷机必需的**：作者自己的安装说明就是原厂 Web UI 上传 `.chk`；串口/initramfs 只是
一种可选的"不写 flash 先试机"手段，没有串口时用第 4 节的 nmrpflash 回退链兜底。

---

## 2. 目录

```
README.md          本文：结论、操作、无串口刷机、风险、25.12 实验流程、技术依据
build.sh           唯一构建脚本（BRANCH=24.10 稳定 / 25.12 实验）
r8500.seed         唯一 .config 种子，两版共用（含第三方软件清单第一部分）
r8500.packages     第三方软件清单（THIRD_PARTY=1 时逐个检查、缺失自动跳过）
feeds.lock         第三方 feed 的精确 commit 锁定（FEEDS=locked 默认 / FEEDS=latest 升级并回写）
extract_blobs.py   可选：从归档 .chk 重新解出 2 个专有 blob（纯 Python，跨平台）
requirements.txt   extract_blobs.py 的唯一依赖（PySquashfsImage，版本已固定）
SHA256SUMS         本地 .chk 与 2 个 blob 的校验和
.gitignore         防止把几十 GB 的 openwrt 源码树误提交

.github/workflows/build.yml   GitHub Actions：push 验配置 / 手动触发编译
blobs.tar.gz.gpg             [按需生成] 公开仓库用：加密后的 2 个 blob，见第 5 节

firmware/openwrt-24.10.2-...-netgear_r8500-squashfs.chk   最终 minimal 固件（19.4 MB，仅本地保留）
package/r8500-firmware/Makefile                            buildroot 本地包定义
package/r8500-firmware/files/lib/firmware/brcm/*.bin       2 个板级 blob（专有；.gitignore 默认排除）
package/r8500-defaults/                                    首次启动默认值：中文 UI、软件源镜像、
                                                           LAN 192.168.2.1 + 上级冲突守卫、三频默认开启、
                                                           时区/NTP、主题（默认 bootstrap，通用版可选 argon，详见第 9 节）
private/                [gitignored] 个人版私有覆盖层：自己的网段/SSID/密码/root 哈希/
                       ZeroTier 身份，PERSONAL=1 时整体打进固件（见 9.6）
images/                 [gitignored] 本地产出：images/<版本>/ 通用版、images/<版本>-personal/ 个人版
docs/项目纪要.md        历次会话的结论汇总：为什么这样做、故障档案、默认状态、
                       构建与镜像核验记录、遗留问题
docs/备份与还原.md      备份包内容、加密、换机还原步骤、辅助脚本一览
docs/发布与在线升级方案.md  公共镜像走 GitHub Actions/Releases、下载站与在线升级（方案，未实施）
tools/make-backup.sh    把配置/脚本/私有层打包到 backup/（gitignored）
tools/sync-public.sh    把可公开文件单向同步到公开发布仓（独立仓库，blob 只出 .gpg）
tools/gen-ota-manifest.py  由镜像 + .release 戳生成在线升级清单 fw-<branch>.json
tools/gen-pages.py      生成 GitHub Pages 下载站（静态页 + 清单 + dl/ 镜像）
tools/public-workflows/ 公开发布仓的工作流（check.yml / release.yml），同步时拷到 .github/workflows/
```

两条分支共用 `r8500.seed`、blob 包和构建脚本，源码树彼此独立
（`openwrt/` 与 `openwrt-2512/`），互不污染。核查过程中的 30 多个中间文件
（历史脚本快照、源码对照原件、诊断脚本、重复文档、临时切片）已全部清理，
结论都固化在本文，来源链接见第 10 节。

---

## 3. 快速开始

**构建必须在 x86_64 GNU/Linux 或 WSL2**，macOS 不行（默认 APFS 大小写不敏感 +
非 GNU 工具链），脚本会直接拒绝。WSL2 下源码树放 `~/`，别放 `/mnt/c/`。
装好 [OpenWrt 官方构建依赖](https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem)；
无 Linux 机器时可用 Docker：`docker run -it -v "$PWD":/build -w /build debian:trixie bash`，
或直接用 GitHub Actions（**第 5 节**，免费 runner 即可，但要先处理好专有 blob）。
blob 提取脚本是纯 Python，macOS 也能跑，只有构建不行。

```bash
# 以下命令均在本仓库根目录执行（即 r8500-self-build/，build.sh 所在目录）
sha256sum -c SHA256SUMS         # 校验本地资产（GitHub clone 无 .chk，该行会报缺失，属正常）

# ① 十分钟判定配置能不能过：只做 clone + feeds + defconfig，不下载不编译
CHECK_ONLY=1 bash build.sh 2>&1 | tee check.log
#    必须看到 CONFIG_TARGET_bcm53xx_generic_DEVICE_netgear_r8500=y
#    以及 CONFIG_PACKAGE_r8500-firmware=y / r8500-defaults=y
#    和 CONFIG_PACKAGE_luci-i18n-base-zh-cn=y

# ② 配置过了才编译（默认 BRANCH=24.10 / VERSION=v24.10.8 / MODE=flash）
bash build.sh 2>&1 | tee build.log
#    产物：openwrt/bin/targets/bcm53xx/generic/
#      *-netgear_r8500-squashfs.chk   原厂 Web UI / sysupgrade / nmrpflash
#      *-netgear_r8500-squashfs.trx   sysupgrade / mtd write / CFE TFTP

# ③ 24.10 镜像在真机上验证过三频/USB/网口之后，才碰 25.12
CHECK_ONLY=1 BRANCH=25.12 bash build.sh
BRANCH=25.12 bash build.sh     # 同样直出 .chk + .trx，会要求输入 YES 确认
```

**先把第 ① 步的输出发回来再往下走。** 编译成功 ≠ 镜像可用；别一次跳到 25.12。
刷机方法见**第 4 节**，全程不需要串口。

### build.sh 参数

| 变量 | 默认 | 说明 |
|---|---|---|
| `BRANCH` | `24.10` | `25.12` 为实验分支，自动换源码树与版本 tag |
| `VERSION` | `v24.10.8` / `v25.12.6` | 覆盖 tag（两个 tag 均已核实存在） |
| `MODE` | `flash`（两分支相同） | `initramfs` 只出内存镜像，需串口 + CFE，无串口时不用 |
| `CHECK_ONLY` | `0` | `1` = 只验配置不编译 |
| `ALLOW_FLASH` | 未设 | 非交互环境下跳过 25.12 的盲刷确认（CI 已设） |
| `JOBS` / `SRC` | `nproc` / 独立源码树 | 按需覆盖（CI 把 `SRC` 指到扩容盘） |
| `SEED` | `r8500.seed` | 指向自定义种子（CI 追加 `CONFIG_CCACHE=y` 后传入） |

示例：`VERSION=v24.10.7 JOBS=8 bash build.sh`；
`BRANCH=25.12 ALLOW_FLASH=1 bash build.sh`（明确接受盲刷风险时）。

**产物体积有两道告警**：超过 **32 MiB** 时 `nmrpflash` 的 TFTP 可能 rollover 失败
（也就刷不回来了），超过 80 MiB 时要核对固件分区。最小 seed 通常在 20–30 MiB。

---

## 4. 无串口刷机：`.chk` / `.trx` 怎么用

**串口从来不是这台机器的刷机前提。** 归档站根目录 README 里作者写的安装步骤就是
「网件后台 → 高级 → 管理 → 路由器升级 → 上传 `.chk`」，只字未提串口。
串口 + initramfs 是我为 25.12 实验加的**可选零风险试机**手段，不是刷机通道。
放弃串口是可以的，代价是**失去"不写 flash 先试"这一层**，必须用 nmrpflash 回退链兜底。

### 两个产物的区别

| 文件 | 内容 | 用在哪 | 别用在哪 |
|---|---|---|---|
| `*-squashfs.chk` | 58 B NETGEAR 头 + 标准 TRX | 原厂 Web UI、`sysupgrade`、`nmrpflash` | — |
| `*-squashfs.trx` | 同一镜像剥掉 58 B 头，以 `HDR0` 开头 | `sysupgrade`、`mtd write`、CFE TFTP | **原厂 Web UI / nmrpflash 不认**（缺 board_id 与校验） |

`.chk` 头由 OpenWrt 的 `mkchkimg` 生成，实测归档固件：`magic=0x2a23245e`、
`header_len=58`、`board_id=U12H334T00_NETGEAR`、偏移 58 处即 `HDR0`。
`build.sh` 按 `header_len` 动态剥头生成 `.trx`，不是硬编码 58。
两版 `bcm53xx/base-files/lib/upgrade/platform.sh` 都写着
`"netgear,r8500") echo "chk U12H334T00_NETGEAR"`，且 `REQUIRE_IMAGE_METADATA=0`
—— **sysupgrade 原生接受 `.chk`，不需要 `-F`、不需要 metadata**；它也认纯 `.trx`。

### 三条刷入路径（都不需要串口）

**① 从当前 OpenWrt 用 sysupgrade（最省事，推荐）**

```bash
# PC 侧
scp openwrt-*-netgear_r8500-squashfs.chk root@192.168.1.1:/tmp/r8500.chk
ssh root@192.168.1.1 'cat /tmp/sysinfo/board_name'   # 必须是 netgear,r8500
ssh root@192.168.1.1 'sysupgrade -v -n /tmp/r8500.chk'
```

`-n` 是**不保留配置**：cooluc 版内置几十个第三方插件，`/etc/config` 里有大量我们的
最小镜像不认识的段。首次刷建议清干净，事先在 PC 上留一份
`tar czf etc-config.tgz /etc/config`；以后同分支小版本升级可以去掉 `-n` 保留配置。

`platform_do_upgrade_nand_trx` 会自己拆出内核与 UBI 根，校验 `linux` 分区能否放下，
再写 `firmware` 分区。用 `.trx` 也可以。LuCI 里等价于「系统 → 备份/升级固件 → 刷写新固件」。
若报 `Image check failed`，**别急着加 `-F`**（强制跳过校验风险更高）——
cooluc 是私有构建，它的 `platform.sh` 可能和官方不同；直接改走下面的路径 ③ nmrpflash，
那条路完全绕开系统内的升级校验。

**② 原厂 Web UI（作者验证过的路径）**

先在原厂固件下进「高级 → 管理 → 路由器升级」，上传 `.chk`。作者特别提醒：
刷之前最好先把设备恢复到 **R8500-V1.0.2.128_1.0.97.chk**，避免奇怪状态。
这条适合从原厂首次装，或从 OpenWrt 回原厂后再装。

**③ nmrpflash（网线直连，兼作救砖通道）**

NMRP 协议在 bootloader 阶段跑，**不需要串口、不需要系统能启动**。
[官方 README](https://github.com/jclehner/nmrpflash) 的已测试型号列表里明确含 **R8500**；
它也接受 OpenWrt 的 `.chk`（OpenWrt 论坛有 R8000 用 nmrpflash 刷
`...-netgear_r8000-squashfs.chk` 的完整案例）。所以既能刷入，也能刷回。

### 刷之前必须备好的回退链（这是无串口方案的核心）

归档站 `/recovery/` README 给了作者实测步骤，整理如下：

1. 下载 `nmrpflash.exe`、`WinPcap_4_1_3.exe`（或 Npcap）、
   **`R8500-V1.0.2.128_1.0.97.chk`（31.15 MiB，官方直链见下一节）**，以及本地那份
   **cooluc minimal 24.10.2 `.chk`（19.38 MiB，见 SHA256SUMS）**。
2. 网线接 R8500 的 **LAN1** 与电脑，电脑网卡设 `192.168.1.2 / 255.255.255.0`。
3. `nmrpflash.exe -L` 记下对应 `192.168.1.2` 的接口名（如 `net21`）。
4. **先输好命令但别回车**：`nmrpflash.exe -i net21 -f R8500-V1.0.2.128_1.0.97.chk -T 1800`
5. 关机 → 开机 → **等电源灯亮起约 5–7 秒** → 回车。作者原话：
   「如果你出现了任何错误，基本都是步骤 ⑦ 按下回车的时间不对，你可以快几秒或慢几秒」。
6. 看到 `Reboot your device now.` 再断电重启。`-T 1800` 给写入留 30 分钟，
   大文件可能十几分钟，别提前断电。

> ⚠️ **32 MiB 硬限制**：nmrpflash README 明确写了 TFTP block rollover
> 「`65535 * 512` bytes (almost 32 MiB). Uploading files exceeding this limit might fail …
> your only option is flashing an older image, which is smaller than 32 MiB」。
> 所以**回退固件只能用上面那两份**：minimal 19.38 MiB ✅、原厂 31.15 MiB ✅（贴着上限）；
> 归档**完整版 75.9 MB ❌**，自编镜像一旦超过 32 MiB 也不能靠 nmrpflash 刷回来。
> `build.sh` 会对超过 32 MiB 的产物告警。
>
> ⚠️ **OpenWrt 下 reset 按钮无效**：恩山原帖 2024/09/09 说明 R8500 的 `gpio-key` 不工作，
> 作者改用 U 盘 `recovery.txt` 触发重置。刷挂之后别指望按 reset，直接上 nmrpflash。

### 刷回原厂固件（官方镜像与获取方式）

**从 OpenWrt 或刷挂状态回原厂只能用 nmrpflash**——原厂 Web UI 此时已经不存在，
OpenWrt 的 `sysupgrade` 也不会接受原厂 `.chk`。设备若仍在原厂固件下，
直接在「高级 → 管理 → 路由器升级」上传 `.chk` 即可。

NETGEAR 官方一直提供 R8500 固件，不必依赖第三方归档站：

| 版本 | 官方 zip 直链 | 解出的 `.chk` | 大小 | nmrpflash 能用？ |
|---|---|---|---|---|
| **V1.0.2.128_1.0.97**（本项目回退用） | https://www.downloads.netgear.com/files/GDC/R8500/R8500-V1.0.2.128_1.0.97.zip | `R8500-V1.0.2.128_1.0.97.chk` | 31.15 MiB | ✅ 刚好在 32 MiB 上限内 |
| V1.0.2.160_1.0.107（官方较新） | https://www.downloads.netgear.com/files/GDC/R8500/R8500-V1.0.2.160_1.0.107.zip | `R8500-V1.0.2.160_1.0.107.chk` | 32.52 MiB | ❌ 超限，救砖时别用 |

官方说明页：
https://kb.netgear.com/000060249/R8500-Firmware-Version-1-0-2-128 、
https://kb.netgear.com/000065097/R8500-Firmware-Version-1-0-2-160

**为什么固定用 1.0.2.128**：nmrpflash 的 TFTP 上限是 `65535*512` 字节（约 32 MiB），
1.0.2.160 的 32.52 MiB 已越线，真刷挂时反而传不进去；OpenWrt 的 R8500 issue 也建议
从 1.0.2.128 起步。另外 1.0.2.160 有公开 CVE（如 CVE-2024-50994），
只适合临时救急，不建议长期当日常固件。

**操作步骤**：把上一节回退链命令中的 `.chk` 换成 `R8500-V1.0.2.128_1.0.97.chk`：

```bash
nmrpflash -i <iface> -f R8500-V1.0.2.128_1.0.97.chk -T 1800
```

时序与前面完全一致：网线接 LAN1、电脑设 `192.168.1.2/24`、关机 → 开机 →
电源灯亮起约 5–7 秒时回车；看到 `Reboot your device now.` 再断电重启。
建议在刷任何镜像之前，先把 1.0.2.128 的 zip 下载到 PC 并解出 `.chk` 留好。

### 风险分级（无串口条件下）

| 场景 | 判断 |
|---|---|
| 24.10 自编镜像 `sysupgrade` | **合理**。同分支、同 board_id、blob 已实解；失败可 nmrpflash 刷回 minimal |
| 24.10 全量插件镜像 | 谨慎。先确认 < 32 MiB，否则回退手段失效 |
| **25.12 直接刷 `.chk`** | **25.12.6 个人版 r25 已真机验证**（387 包、三频、DNS/FRP/LuCI、IPv4 + IPv6 中继冷启动、OTA 端到端含保留配置刷写）；r24 个人版与 24.10.8 / 25.12.6 基础版也均刷机成功。刷前按第 11 节清单回归。bcm53xx sysupgrade 写**单个 `firmware` 分区`，没有 A/B 安全网；唯一后路是 nmrpflash。**先把回退链跑通再考虑** |
| 用 `.trx` 走原厂 Web UI | 不行，Web UI 只校验 `.chk` 头 |

刷完立刻按第 6 节验收清单查三频、USB 供电和 7 个网口；任何一项不对，
先存 `dmesg`，再用 nmrpflash 刷回已知可用的 `.chk`。

---

## 5. 用 GitHub Actions 构建

**可以，而且这正是 sbwml 现役项目的做法**（`sbwml/builder` 的 5 个 workflow 全跑在
`ubuntu-24.04` 上，靠 `sbwml/actions@free-disk` 扩容 + `actions/cache` 缓存 ccache）。
放到 Actions 上最大的好处是：不用自己准备 Linux 机器，配置检查还能每次 push 自动跑。

### 先看清硬限制（2026-11 官方数值）

| 项 | 公开仓库 | 私有仓库 | 对本项目的影响 |
|---|---|---|---|
| `ubuntu-latest` 规格 | **4 CPU / 16 GB / 14 GB SSD** | **2 CPU / 8 GB / 14 GB SSD** | 14 GB 是最大障碍 |
| 计算费用 | **免费且不限分钟** | GitHub Free 含 **$12/月**额度，Linux 2 核 **$0.006/分钟** ≈ **2000 分钟/月** | 私有仓库 2 核更慢、一个月约跑 8–10 次全量构建 |
| 单 job 时长 | **6 小时**（硬上限，超时即杀） | 同左 | 首次全量编译 2–4 小时，够用但没太多余量 |
| Artifact 存储 | Free 计划 **500 MB** | 同左 | 一次镜像 20–80 MB，设 14 天保留并定期清理 |
| Cache 存储 | **10 GB/仓库** | 同左 | 缓存 `dl/` 与 `.ccache` 足够 |
| Secret 大小 | **48 KB** | 同左 | 2 MB 的 blob **放不进 secret** |

**14 GB 磁盘不够**：OpenWrt 的交叉工具链 + 内核 + 包源码通常要 20 GB 以上。
workflow 里内联了 sbwml 那套扩容逻辑（删掉预装 Android SDK / .NET / JVM 等，
再把 `/` 和 `/mnt` 两块盘合成 LVM 卷挂到 `/builder`，并加 4 GB swap），
失败时自动回退到工作区目录。再用 `actions/cache` 缓存 `dl/` 和 `.ccache`
并追加 `CONFIG_CCACHE=y`，第二次起会快很多。

### 绕不开的问题：blob 是专有固件

两个 `.bin` 是从 NETGEAR 原厂固件里抠出来的 Broadcom 闭源文件，**提交到公开仓库
属于再分发，有 DMCA/许可证风险**；sbwml 自己也是把真正的构建脚本放在私有 URL +
`secrets.*` 后面。三条路：

| 方案 | 做法 | 代价 |
|---|---|---|
| **A. 私有仓库（最省事）** | 用 `git add -f` 提交两个 `.bin`（`.gitignore` 默认排除，防误公开） | 2 核 8 GB、每月 2000 分钟 |
| **B. 公开仓库 + 加密（推荐）** | 仓库只放 `blobs.tar.gz.gpg`，口令存 `BLOB_PASSPHRASE` secret，CI 里解密 | 4 核 16 GB、免费无限分钟；多两步配置 |
| C. 公开仓库 + CI 现拉 | workflow 从 `r8500.cooluc.com` 下载 minimal `.chk` 再跑 `extract_blobs.py` | 归档站随时可能失效，且仍在 CI 里分发专有文件，不推荐 |

> 无论哪种，**都不要把 `firmware/*.chk` 传上去**（里面同样含专有 blob）；
> `.gitignore` 已默认排除。workflow 还带一道 guard：公开仓库若检出明文 `.bin` 会直接失败。

**方案 B 的准备命令**（已用 gpg 2.4.9 实测加解密链路与 sha256 一致性）：

```bash
# 以下命令均在本仓库根目录执行（即 r8500-self-build/，build.sh 所在目录）
read -rsp 'Passphrase: ' BLOB_PASS; echo        # 口令不进命令历史
tar czf blobs.tar.gz package/r8500-firmware/files/lib/firmware/brcm/*.bin
printf '%s' "$BLOB_PASS" | gpg --batch --yes --pinentry-mode loopback \
  --passphrase-fd 0 --symmetric --cipher-algo AES256 \
  --output blobs.tar.gz.gpg blobs.tar.gz
rm blobs.tar.gz
# 仓库 Settings → Secrets and variables → Actions → New repository secret
#   Name: BLOB_PASSPHRASE   Value: 同一个口令
```

`.gitignore` 默认排除两个明文 `.bin`，所以 `git add .` 不会误传；
公开仓库只需提交 `blobs.tar.gz.gpg`，workflow 里的 guard 会二次拦截。

### 建仓与触发

```bash
git init && git add . && git commit -m "R8500 self-build"
gh repo create r8500-self-build --private --source=. --push   # 方案 A（仓库名可自定）
# 方案 A 额外一步：git add -f package/r8500-firmware/files/lib/firmware/brcm/*.bin
#                  git commit -m "private blobs" && git push
# 方案 B 用 --public，确认 blobs.tar.gz.gpg 已加入、明文 .bin 未加入
```

- **push 到 main**（且改动涉及 `r8500.seed` / `build.sh` / `package/**` / workflow）
  自动跑 `check` job：`CHECK_ONLY=1 bash build.sh`，只验配置，约 5–10 分钟、不编译。
- **Actions → Build R8500 → Run workflow** 手动触发完整构建，可选项：
  `branch`（24.10 / 25.12）、`mode`（`auto` / `check` / `flash` / `initramfs`）、
  `version`（留空用默认 tag）、`release`（是否顺手发 GitHub Release）。
  `auto` 与 `flash` 对两个分支都出 `.chk` + `.trx`；`initramfs` 是给有串口的人的可选项。
- 产物在 **Artifacts** 里下载（保留 14 天），包含 `*-netgear_r8500*` 全部文件
  （`.chk` / `.trx` / `sha256sums` 等）+ `config.buildinfo`；勾了 `release` 会额外建一个 Release。

### 别指望它替你验证

Actions 只能把**第 2 层（编译出镜像）**跑通，**第 3 层（三频 / USB / 7 网口）
永远需要真机**。CI 出的镜像没经过任何硬件验证，别因为它"绿色通过"就直接刷；
按第 4 节先备好 nmrpflash 回退链，25.12 尤其如此。

其他注意：6 小时硬超时无法申请提升（GitHub 明确 storage 与托管 runner 时长不可提额）；
别设高频 `schedule`（既浪费额度，也可能被判定为滥用 Actions 算力）；
公开仓库的日志任何人可见，别在里面打印私有 URL 或凭据。

**还有一个更彻底的选项**：把家里那台 Linux 机器注册成 **self-hosted runner** ——
免费、不限 6 小时、没有额度，而且能直接接 USB-TTL 串口做真机 initramfs 验证。
如果你打算长期维护这台设备，这条路比托管 runner 更合适。

---

## 6. 25.12 实验分支

### 结论

25.12 对 R8500 的**构建系统层障碍与 24.10 完全相同，没有新增**；
"内核膨胀撑爆分区变砖"已被实测证伪。所以技术上值得一试，但这是**未经验证的移植实验**，
不是升级。唯一真未知是 6.12 内核里 `brcmfmac` / `phy-bcm-ns-usb3` 有没有行为回归。

作者在 [issue #15115](https://github.com/openwrt/openwrt/issues/15115) 说的
"USB and Wi-Fi won't work"，语境是**纯官方源码树 + 只删 `DEFAULT := n`**——
既没板级 blob 也没私有补丁，而这个前提在 24.10 上同样会导致三频失效。
无法从公开信息区分他是"没移植过"还是"试过发现回归"，作者是唯一真正维护过这台机器的人，
所以答案是**实测**。另注意：**你手上的 cooluc 24.10.2 本身就是 Linux 6.12.45**
（`/lib/modules/6.12.45/`，含 `brcmfmac-bca/cyw/wcc.ko`），从现状到 25.12 的内核跨代
比"官方 6.6 → 6.12"小得多。

### 逐项对比（2026-11-06 实测）

| 项目 | 24.10 | 25.12 | 判定 |
|---|---|---|---|
| `image/Makefile` 的 `Device/netgear_r8500` | 行 511–518 | 行 527–534，**逐字相同** | 无变化 |
| `DEFAULT := n` | 唯一 1 处 | 唯一 1 处 | 删一行即可 |
| `DEVICE_PACKAGES` / `BRCMFMAC_4366B1` / `USB3_PACKAGES` | — | 完全相同 | 无变化 |
| 上游 `bcm47094-netgear-r8500.dts` | 1796 B | 1796 B，**diff 为空** | 含 `&usb3_phy` |
| USB PHY 模块定义、两版内核 config 的 USB/PHY 项 | — | 逐字相同 / diff 为空 | 无变化 |
| `brcmfmac-firmware-4366b1/c0-pcie` 包集合 | 8869 B | 8869 B，集合一致 | 无变化 |
| `Build/trx-nand` 内核分区 | `-b 0x400000` | `-b 0x400000` | 固定预留 4 MiB |
| 官方 `profiles.json` | 无 r8500 | 36 个 profile，无 r8500 | 同样只能用完整 buildroot |
| 官方 R8000 `squashfs.chk` | 9,044,026 B | 9,437,242 B | **+384 KiB（+4.35%）** |
| 内核（官方分支） / 包格式 / linux-firmware | 6.6 / `opkg` `.ipk` / 20241110 | 6.12 / **`apk` `.apk`** / 20260221 | 生态变化 |
| **内核（你手上的 cooluc 固件）** | **6.12.45** | — | 实测，跨代风险下降 |

**被证伪的风险**："变砖"说来自 issue 里自称 `"idk much about r8500"` 的评论者的通用推测。
`trx-nand` 注释写明给内核固定预留 4 MiB 就是为版本间增长留的余量，而实测只涨 384 KiB，
差一个数量级。R8500 是 128 MiB NAND，cooluc 完整版 75.9 MB 都能刷；体积的决定因素是包数量。

**真实障碍**：① 6.12 驱动是否回归（只能实测）；② 私有 `target_linux_bcm53xx`
仓库在 `git.cooluc.com` 已 404，拿不到完整 diff，无法排除还有未复现的内核/板级补丁；
③ 25.12 换成 apk，`Packages.manifest` 变 404、第三方 feed 要重验，但我们的本地包是
标准 buildroot 包定义，不受影响。

### 两条验证路线

**共同准备 · 备份与回退链**（无论走哪条，都必须先做）

```bash
cat /tmp/sysinfo/board_name                 # 必须是 netgear,r8500
cat /proc/mtd
tar czf /tmp/etc-config.tgz /etc/config     # 传到 PC
```

手边要有 `nmrpflash` 和**两份 < 32 MiB 的已知可用 `.chk`**（cooluc minimal 19.38 MiB、
原厂 1.0.2.128 31.15 MiB），并按第 4 节把 LAN1 网线、静态 IP、`-L` 接口名确认好。
**bcm53xx 的 sysupgrade 写单个 `firmware` 分区，没有 A/B 安全网**；分区表由 CFE 动态提供
（`brcm,bcm947xx-cfe-partitions`），别指望"刷第二分区保底"。从 OpenWrt 回原厂只能走 NMRP。

**路线 A · 有串口：initramfs 内存启动（零风险，优先推荐）**

`BRANCH=25.12 MODE=initramfs bash build.sh` 产出 `*-initramfs.trx`。串口进 `CFE>`，
先 `help` 确认**内存载入/启动**命令，再从 TFTP 拉镜像。整个过程不写 flash，
断电就回到 24.10.2。

> ⚠️ bcm53xx 文档里常见的 `flash -noheader 192.168.1.2:/openwrt.trx nflash0.trx`
> 是**写 flash** 的命令，这条路线绝对不要用。CFE 命令随版本而异，以 `help` 为准。

在这个 RAM 系统里跑完验收清单；**有一项不绿就到此为止**，直接断电。

**路线 B · 无串口：直刷 `.chk` + nmrpflash 回退**

`BRANCH=25.12 bash build.sh`（需输入 `YES`，CI 用 `ALLOW_FLASH=1`）直出 `.chk` + `.trx`，
按第 4 节 `sysupgrade` 刷入。这等于**盲刷**：没有不写 flash 的试机层，
且 6.12 下三频/USB 是否回归无人验证过。所以刷之前务必把回退链的每一环都确认过，
启动后立刻跑验收清单；起不来或任一项不绿 → nmrpflash 刷回 minimal 24.10.2。

代价说清楚：每次试错都要重新接线、断电、掐 5–7 秒的回车时机，写入可能十几分钟；
若 CFE 本身被破坏，NMRP 也救不了（这也是路线 A 更稳妥的原因）。

**验收清单**（两条路线都要全绿）

```bash
dmesg | grep -i brcmfmac     # 应命中 .netgear,r8500. 命名的 blob，而非裸 4366b-pcie.bin
iw dev                       # 应有 3 个 phy：2.4G + 5G-1 + 5G-2
iw phy | grep -E ' phy#|Band'
lsusb                        # 接真实负载看 5V 供电，不只是枚举
dmesg | grep -iE 'xhci|usb 1-|usb 2-'
ip -br link                  # 1 WAN + 6 LAN 全部 link
cat /proc/mtd; uname -a      # 25.12 应为 6.12.x
```

任何一项失败，先把完整 `dmesg` 存下来，与 24.10.2 的同类输出对比，
基本能区分是驱动回归还是 blob 没命中。路线 A 直接断电；路线 B 用 nmrpflash 刷回。

---

## 7. 技术依据

**为什么不用 Image Builder**：官方 `profiles.json` 里没有 R8500，是 IB 只暴露默认启用的
profile（被 `DEFAULT := n` 挡住）；完整 buildroot 可在 `.config` 里显式写
`CONFIG_TARGET_bcm53xx_generic_DEVICE_netgear_r8500=y` 强制选中，cooluc 自己就是这么做的。
实测 23.05.6 / 24.10.2 / 24.10.4 / 24.10.8 / 25.12.0 / 25.12.6 的 `profiles.json`
全都没有 r8500，别照着 issue 里那条建议抄。

**为什么只需两步**：24.10 上游已吸收大部分改动 —— `Device/netgear_r8500` 仍在，
`DEVICE_PACKAGES := $(BRCMFMAC_4366B1) $(USB3_PACKAGES)` 会自动带上 USB 包，
但**只带 4366b1（2.4 GHz）那一颗的官方通用固件，没有 4366c0（5 GHz）**——
这正是本仓库要自己补两个板级 blob 的原因之一；
USB 不供电的修复 2024-04 进了上游；`/etc/board.d/02_network` 里 R8500 的 `et2macaddr`
处理在 24.10 / 25.12 上游都有。所以补的是删 `DEFAULT := n` + 板级 blob。

**blob 的确切来源**：官方 `brcmfmac-firmware-4366b1-pcie` ipk 里**只有一个**
`brcmfmac4366b-pcie.bin`（1,105,361 B），没有 NVRAM `.txt` / `clm_blob` / `txcap_blob`。
cooluc 用的是取自原厂 `R8500-V1.0.2.160` 的自定义包
`brcmfmac-firmware-4366b/c-pcie` `10.10.69.30022-rr795375`，其私有 Gitea 已 404。
解决办法是从归档固件里直接解：`.chk` 结构为 NETGEAR 头 58 B → TRX `0x3a` →
UBI PEB `0x46003a` 起每 `0x20000` 一个 → squashfs 超级块 `0x4a103a`
（2892 inode / xz / `bytes_used=14745782`）。**squashfs 装在 UBI LEB 里**，
每个 128 KiB 擦除块前插 4 KiB EC/VID 头，直接 `dd` 切片会让所有元数据指针错位；
`extract_blobs.py` 先重组 117 段再纯 Python 解包。实测只有 2 个文件，且本来就是板级命名：

| 文件 | 大小 | sha256（前 16） |
|---|---|---|
| `brcmfmac4366b-pcie.netgear,r8500.bin` | 1,033,761 | `fcef1429212f1aa75…` |
| `brcmfmac4366c-pcie.netgear,r8500.bin` | 949,821 | `d963a1248815f301…` |

`brcmfmac` 优先查 `<chip>-pcie.netgear,r8500.<ext>`，所以板级名覆盖通用 blob、
不与官方包冲突，也不需要别名映射。两个文件已落地，**构建前无需再跑提取脚本**；
`extract_blobs.py` 仅用于复现或恢复（依赖固定在 `requirements.txt`，
`pip install -r requirements.txt`；提取完会自动比对 `SHA256SUMS` 的完整 sha256）。

**为什么不用 `config.buildinfo`**：归档的完整 `.config` 有 599 行、432 个
`CONFIG_PACKAGE`，还带 `ALL_KMODS` / `ALL_NONSHARED` / `DEVEL` / CCACHE / GCC 15
和多个第三方 feed，minimal 版也有 233 个包。这是 buildbot 配置，塞进 128 MiB NAND
必然出事。`r8500.seed` 只取 3 行 target 配置 + 最小必需包。

---

## 8. 风险清单

- **编译与真机回归进度。** 24.10.8 / 25.12.6 的基础版（blob + 最小包集）已编译并在真机
  刷机成功、三频正常（2026-11-30）；25.12.6 个人版功能扩展镜像 r23 已刷入并回归
  （379 包、三频、WAN/DNS/frpc/LuCI、IPv4 + IPv6 中继）。24.10.8 功能扩展版和两个通用版
  做过镜像级校验（镜像头、blob 哈希、manifest、隐私隔离），首启默认值与各应用运行建议
  再走一遍第 11 节清单。r24 正在全新构建，包含包增删与 IPv6 修复，构建完成前不宣称已验证。
- **第三方 feed 已锁定 commit（`feeds.lock`）。** 默认构建按锁定值取源码，产物可复现；
  上游某天提交坏包只会在你主动 `FEEDS=latest` 升级时才可能出现，且 `CHECK_ONLY=1` +
  关键包断言能兜住大部分；升级后请重新跑一轮完整构建再发布。
- **私有 diff 拿不到**：`target_linux_bcm53xx` 仓库 404，无法排除还有未复现的
  内核/板级补丁。这是"编译成功却功能不全"最可能的来源。
- **25.12 功能扩展版别当普通升级**：个人版 r23 已验证，但 24.10 扩展版与 r24 仍建议
  有串口先走第 6 节路线 A；无串口直刷前必须备好第 4 节的 nmrpflash 回退链。
- **无串口 = 没有 A/B 安全网**：bcm53xx sysupgrade 覆盖单个 `firmware` 分区，
  reset 按钮在 OpenWrt 下无效，唯一后路是 nmrpflash。
- **nmrpflash 有 32 MiB 上限**：回退固件只能用 cooluc minimal（19.38 MiB）或原厂
  1.0.2.128（31.15 MiB）；自编镜像超限就刷不回来，脚本会对 >32 MiB 告警。
- **别退回原厂当安全方案**：NETGEAR 已 EoS，且 2024 年披露多个未修复高危命令注入 CVE
  （`CVE-2024-52022` 等）。也别刷来路不明的第三方 R8500 镜像。
- **blob 是 2021 年冻结的闭源固件**，不随内核更新。每次升小版本都要回归验证三频、
  USB 供电、7 网口；镜像超 32 / 80 MiB 脚本会告警。
- **许可证**：blob 来自 NETGEAR 原厂固件，属专有文件，
  `package/r8500-firmware/files/` 不要提交到公开仓库。
- **天花板**：这条路只是把 24.10.x 的安全维护再延长一段，24.10 维护窗口本身在收窄。
  R8500 的三频有源天线依赖闭源固件，结构性缺口不会因 fork 消失。中长期更现实的做法是
  把它降成纯 AP / 交换机，主路由换成有持续支持的设备。

---

## 9. 固件默认值、第三方软件与环境开关

### 9.1 首次启动默认值（`package/r8500-defaults`，uci-defaults 只跑一次）

| 默认值 | 说明 |
|---|---|
| LuCI 简体中文 | `CONFIG_LUCI_LANG_zh_Hans` 自动为每个已装应用带出翻译包；`luci.main.lang=zh_cn` |
| 无线默认开启 | 三频 SSID：`R8500` / `R8500-5G-1` / `R8500-5G-2`，开放网络；国家码 `CN` |
| LAN `192.168.2.1` | 光猫在 `192.168.1.x` 时不再同段冲突；DHCP 段自动跟随 |
| 上级冲突守卫 | WAN 拿到网关后检查一次：上级与 LAN 同 /24 时，按候选列表（192.168.2.1 → 30.1 → 31.1 → 50.1 → 100.1 → 10.0.0.1 → 10.1.0.1）逐个「探测」——通过上级网络 ping 该候选 IP，通 = 已被占用则跳过换下一个，全占用的兜底是 `192.168.99.1`；只处理一次，之后不再动用户配置 |
| Web 服务器 | nginx（官方 `luci-nginx` 套件，`PKG_PROVIDES:=luci-ssl-nginx`），替代 uhttpd。主题：**默认 bootstrap**；通用版保留 argon 供手动切换，个人版不含 argon；**个人版**构建时剔除 argon，用官方 bootstrap |
| 应用回滚关闭 | LuCI「保存并应用」不再自动撤销改动，改 IP 等设置保存即生效。**仅设 uci 不够**：上游 `uci.uc` 把回滚超时硬钳在 ≥90 秒且无条件走回滚路径，`build.sh` 在构建期给 `uci.uc` 打了四行补丁让 `luci.apply.rollback=0` 真正生效：rpcd 以 `rollback:false` 应用（不再有 `apply_sid`，也就不会有"未确认 apply 挂着 → 后续保存全部 Permission denied"的陷阱），确认阶段跳过 rpcd 的 confirm 调用直接成功（v15 曾漏掉这一步导致页面死循环） |
| mosdns 接管 DNS | 默认启用：广告过滤走内置 geosite 广告库（离线可用）。上游按 2026-12-02 真机实测选定（见下方「公共 DNS 实测」）：国内 `local_dns`（按用户截图，5 条）= 腾讯 DoH `doh.pub` + 阿里 DoH `dns.alidns.com`，明文回退 `119.29.29.29` / `223.5.5.5` / `180.76.76.76`；国外 `remote_dns` = 明文 `8.8.8.8` / `8.8.4.4` / `1.0.0.1`；bootstrap **只能是单个 IP** `119.29.29.29`（mosdns 用 ParseAddr 解析，多值会 FATAL 进入崩溃循环——v12 的教训）；dnsmasq 转发到 `127.0.0.1#5335`，**兜底 `119.29.29.29` / `223.5.5.5` / `114.114.114.114` 放在 `/etc/dnsmasq.d/`（conf-dir）**——mosdns 的 init 每次启动都会 `sed` 删光 uci 里的 `list server`，写在 uci 里的兜底会消失（v12 的教训），`strict-order` 保证逐个回退；geodata 更新改为每周一 04:00（上游默认每天 06:00 并重启 mosdns） |
| 日志落盘 | 系统日志写到 `/tmp/system.log`（512 KB），排障有据可查。"半夜不定时断网"的缓解措施（watchcat ping 不通重启 WAN、公网 IP 变化 / WAN 重连 / 每夜清空连接跟踪）**已从镜像整体移除**：真机实测 watchcat 的 `ping -I wan` 探测在双 NAT 下持续失败，每 3 分钟重启一次 WAN，反而制造断网；根因至今未确认 |
| WAN 体检日志 | WAN 连上 20 秒后做一轮**只读**连通性检查（网关/公网 ping、到第一跳的 TCP、公网 TCP、DNS、traceroute、WAN 口抓包），写到 `/tmp/r8500-wandiag.log`——换一个上级后排障，不用敲命令；不改任何状态 |
| 软件源国内镜像 | opkg/apk 源写入清华 TUNA（见 9.3 的 `MIRROR`） |
| 时区 / NTP | `Asia/Shanghai`（CST-8）；`ntp.aliyun.com` 等 |
| 默认运行的服务 | 开机只保留基础系统（网络 / WiFi / DHCP / 防火墙 / LuCI / TTYD / 日志 / 定时 / NTP）、**mosdns**、**带宽监视（nlbwmon，只读监控例外）** 和**个人版带自己配置时的 frpc**。其余扩展服务一律**已安装、不自启、不运行**：DDNS、KMS（vlmcsd）、passwall / xray / haproxy、ZeroTier、应用过滤（oaf）、UPnP、SMB（ksmbd）、USB 打印机、socat、airconnect、wsdd2、eqos、smartdns、自动重启——需要时在「系统 → 启动项」里开。通用版的 frpc 是出厂示例配置（指向 `127.0.0.1:7000`，会无限崩溃刷日志），同样停用；个人版的 frpc 配置只存在于 `private/`，通用版镜像里是原厂文件（校验脚本按哈希比对） |
| LuCI 菜单 | 一级菜单只有状态 / 系统 / 服务 / 网络：`luci-app-zerotier` 自建的 "VPN" 和 `luci-app-usb-printer` 自建的 "网络存储" 各只有一个二级菜单，并入「服务」/「系统」；终端（ttyd）、网络共享（ksmbd）、USB 打印机从「服务」挪到「系统」（和外设、存储放一起）。二级菜单按"常用的在前"重排——**状态**：概览 → 实时监控 → 信道分析 → 路由 → 防火墙 → 日志 → 进程 → 释放内存；**系统**：系统 → 管理权 → 终端 → 软件包 → 文件管理器 → 启动项 → 计划任务 → 备份/升级 → 挂载点 → 磁盘管理 → 网络共享 → USB 打印机 → LED → OTA（仅配置了 OTA_URL 时）→ 自定义命令 → 计划重启 → Argon 主题设置（仅通用版）→ 重启；**服务**：MosDNS → frp → DDNS → UPnP → 带宽监视 → 家长控制 → PassWall（不再钉在第一位）→ ZeroTier → KMS → AirConnect → WoL（frp 显示为 "FRP 客户端"）；**网络**：接口 → 无线 → 交换机 → DHCP → DNS → 路由 → 防火墙 → 诊断 → Socat → IP 限速。实现：JSON 定义的条目靠 `zzz-r8500-menu.json`（合并顺序在最后、只改 `order`，并原样带上各自的 `depends`——否则条件隐藏的页面会冒出来）；Lua 控制器定义的条目在 JSON 之后合并，`build.sh` 用 sed 改它们的顺序并同步到 `src-cpy` feed 的副本 |
| IPv6 | `wan6`（DHCPv6 客户端）默认启用并请求前缀委派；`lan.ip6assign=64`；WAN 侧 `relay + master`。内网模式由 `99-r8500-ipv6mode` 在 wan6 连上后**按上游决定**——见下方「IPv6 策略」。**个人版覆盖层替换 network 文件时必须带上 wan6**，v12 曾因此丢失 |

无线的密码**故意不预置**（出厂开放、首次联网后在 LuCI 设置），root 密码保持为空
（首次登录强制设置）。

#### 公共 DNS 实测（2026-12-02，电信线路，从路由器上测）

| 服务 | 明文 53 | DoH 443 | DoT 853 | 采用 |
|---|---|---|---|---|
| 阿里 223.5.5.5 / 223.6.6.6 / 2400:3200::1 / baba::1 | ✓ 9 ms | ✓ `dns.alidns.com/dns-query`（v4、v6 都通，证书校验过） | `dns.alidns.com:853` ✗ | 国内备用 DoH + 明文回退（免费版限速） |
| 腾讯 119.29.29.29（182.254.116.116 无应答） | ✓ 7 ms | ✓ `doh.pub/dns-query`；按 IP 直连已停服（官方 2024-09） | `dot.pub:853` ✗ | 国内主 DoH + 明文回退 + bootstrap |
| 360 101.226.4.6 / 123.125.81.6 | ✓ 27 / 37 ms | ✓ `doh.360.cn/dns-query` | `dot.360.cn:853` ✗ | 国内辅 DoH |
| 百度 180.76.76.76 | ✓ 9 ms | ✗ `doh.baidu.com` 不可用 | 无 | 仅明文回退 |
| 114 114.114.114.114 | ✓ 2 ms | 无 | 无 | dnsmasq 最后兜底 |
| 谷歌 8.8.8.8 / 8.8.4.4 | ✓ 155 ms | ✗ `dns.google/dns-query` 全封 | `dns.google:853` ✗ | 国外明文 |
| Cloudflare 1.1.1.1 / 1.0.0.1 | 1.1.1.1 **无应答**；1.0.0.1 ✓ 47 ms | ✗ `cloudflare-dns.com/dns-query` | `one.one.one.one:853` ✗ | 国外明文（只用 1.0.0.1） |

阿里、腾讯、360 的 DoH/DoT 都是"一个主机名、两种协议"（DoH 走 443、DoT 走 853），官方页面只按 IP 列普通 DNS 入口。

结论：这条线路上 **853 整个被封、国外 DoH 全封**，国内 DoH 可用的只有阿里 / 腾讯 / 360；对被墙域名，国内明文 / DoH、国外明文 / TCP 拿到的全是污染结果——没有代理时这是线路现实，被墙域名交给 passwall 的远端 DNS。腾讯免费版单域名 20 QPS，阿里免费版自 2024-09 起对单 IP 智能限速——所以腾讯为主、360 为辅、阿里降为备用。

#### IPv6 策略（结合国内运营商）

`wan6` 始终启用并请求前缀委派（`reqprefix auto`），内网模式由 `99-r8500-ipv6mode` 在 wan6 连上后按上游决定，覆盖国内常见的几种上游：

| 上游情况（国内） | 判定 | 内网模式 | 说明 |
|---|---|---|---|
| 运营商直接委派前缀：PPPoE 拨号常见 /60（电信），/56 或 /60（联通、移动，因地区而异）；光猫开启 PD 后委派的 /64 | `ifstatus wan6` 有 `ipv6-prefix` | 服务器（`ra`/`dhcpv6` = server） | 内网从委派前缀里分 /64，标准路由，防火墙完整可控；移动"只给前缀不给 WAN 地址"也归这一类 |
| 光猫路由模式的默认行为：不向下委派，WAN 只拿到光猫自己 /64 里的一个地址；企业网、部分定制网关同理 | 无委派前缀，路由器自身 ping 通国内 IPv6 目标 | 中继（`ra`/`dhcpv6`/`ndp` = relay，WAN 侧 `master`） | 把上游 RA/DHCPv6 转进内网，NDP 代理让上游"看见"内网设备；首次连新目标慢 ~1.5 秒（真机实测：公司的华硕就是这种） |
| 上游"半开"：WAN 有地址、路由器自己 ping 不通 | 无委派前缀，自身不通 | 服务器，内网仅 ULA | odhcpd 不通告默认路由，内网设备不会去试 IPv6——避免国内最常见的"有 IPv6 地址却不通"黑洞 |
| 上游不支持 IPv6 | wan6 起不来 | 不动作 | 内网仅 ULA，IPv4 不受影响 |

中继模式下脚本每次 wan6 起来都会 `restart` odhcpd（即使模式没变）：odhcpd 开机时 WAN 还没有 IPv6，中继主接口建不起来（日志 `Failed to send to ff02::2%wan: Address not available`），之后上游 RA 再也转发不进内网，`reload` 救不回来——真机实测。

不采用的做法：一刀关闭 `wan6`（丢掉运营商已给的公网 IPv6）；纯 `hybrid`（LAN 上有 ULA 时恒为服务器模式，无委派时内网拿不到公网 IPv6——v15/v16 的真机现象）；NAT66（非标准、性能差）；过滤 AAAA（IPv6 可用时反而拖慢）。光猫路由模式下想要标准路由，可按光猫型号开启"前缀委派 / PD Server"。

### 9.2 第三方软件（参照 r8500.cooluc.com 的软件集）
- 官方源：`filemanager` `ddns` `upnp` `ttyd` `nlbwmon` `frpc` `commands`
  `package-manager` `ksmbd`（SMB 共享；samba4 在新版 glibc 主机上
  编译失败，用内核级 ksmbd 替代）等；排障/测试工具（都很小、不常驻）：`tcpdump`
  （抓包，打进镜像：换到没外网的上级时才需要它，而那时装不了包）、`ethtool`（网口诊断）、
  `drill`（dig 的轻量替代，busybox 的 nslookup 太弱）、`iperf3`（吞吐测试）；
  USB 存储：`block-mount`（「系统 → 挂载点」页面与开机自动挂载）、`kmod-fs-ext4` +
  `kmod-usb-storage` + `kmod-usb-storage-uas`（exfat / ntfs3 / btrfs / vfat 已由 diskman 带入）
- 第三方 feed（`build.sh` 按 `feeds.lock` 的 commit 以 tarball 拉取，锁定即 v10 构建状态）：
  `sbwml/luci-app-mosdns;v5`、`zhengmz/luci-app-zerotier;master`、`kenzok8/small-package`
  （passwall 全家桶、argon 主题（通用版保留、个人版剔除）、wolplus / ramfree / autoreboot /
  eqos / airconnect / socat / vlmcsd / usb-printer / diskman / oaf 应用过滤）
- 清单在 `r8500.packages`，构建时逐个检查，feed 缺的自动跳过
- 内核增强（cooluc 同款）：`DEBUG_INFO_BTF`（含模块 BTF）+ `ftrace`；需显式关
  `KERNEL_DEBUG_INFO_REDUCED` 否则 BTF 的 depends 被默认值卡死
- 主动剔除：`luci-app-airplay2`（无维护 feed）、`luci-app-netspeedtest`（仓库 HTTP 451）、
  passwall 的 `sing-box`（cooluc 同款不含，省 ~15 MB）、`luci-app-attendedsysupgrade`
  （在线升级会刷入官方 ASU 镜像，丢失板级 blob 与默认值；自构建固件的更新方式是重新构建）、
  `luci-app-watchcat` / `watchcat`（出厂配置是 ping 不通 `8.8.8.8` 满 6 小时重启整机，
  双 NAT 下 ICMP 无回应就会周期性重启路由器；`build.sh` 校验 manifest 里不得出现）、
  `luci-app-ota` 只在给了 `OTA_URL` 时才打包（见 9.10：绑定自己的升级清单，不再是别人的源）、
  `luci-app-mentohust`（锐捷认证，校园网专用）、`brcmfmac-firmware-usb`（USB 无线网卡固件：
  种子里关掉 `BRCMFMAC_USB`，R8500 用的是 PCIe 网卡）
- passwall 需要 `dnsmasq-full`，种子已用它顶替基础 `dnsmasq`（`PROVIDES:=dnsmasq`，依赖方无感知）
- `luci-app-oaf` + `appfilter` + `kmod-oaf`：上游源码已带 6.x 内核条件分支，
  24.10（6.6）/ 25.12（6.12）均已编译进镜像；small 里 luci-app-oaf 与 appfilter
  重复打包同一 ACL json，apk（25.12）视为致命冲突，构建时自动剔除重复副本

### 9.3 环境开关（`build.sh`）

```bash
MIRROR=cn|official    # 设备端软件源：清华 TUNA（默认）/ 上游 downloads.openwrt.org
THIRD_PARTY=0|1       # 是否编译第三方软件（默认 1；0 = 只要中文/无线/IP 守卫的基础版）
FEEDS=locked|latest   # 第三方 feed：按 feeds.lock 的 commit（默认，产物可复现）/ 分支最新并回写 lock
PERSONAL=0|1          # 是否叠加 private/ 私有覆盖层（默认 0）
GH_PROXY=<前缀>|none  # git clone 回退用的 GitHub 加速前缀（tarball 主路径用不到）
FRESH=1               # 先 make clean 再编：内核与全部包从源码重编（保留工具链），发布用
```

`feeds.lock` 记录三个第三方 feed 的精确 commit（即 2026-12-01 v10 四份镜像的构建状态，
已与 GitHub tree 逐文件比对）。升级第三方软件：`FEEDS=latest bash build.sh`，脚本经
GitHub API 解析分支最新 commit、下载并回写 lock——`git diff feeds.lock` 一眼看出升了什么，
不满意 `git checkout feeds.lock` 即可回滚。官方 OpenWrt feed（luci/packages）release 版本就按
commit 锁死，不需要这层。

两个源码树彼此独立，`feeds.local/`（tarball 解包处，缓存标记记录 commit，锁定模式下同 commit
永久复用）与 `feeds/` 都在树内、被 gitignore。

### 9.4 已在机器上（2026-11-30 之前的）老固件：软件源与改 IP

- 软件源报错（`unexpected end of file` / `Operation not permitted`）= 到官方源被掐。
  不重刷的临时修法：
  ```bash
  sed -i 's|downloads.openwrt.org|mirrors.tuna.tsinghua.edu.cn/openwrt|g' \
      /etc/apk/repositories.d/distfeeds.list   # 25.12（apk）
  sed -i 's|downloads.openwrt.org|mirrors.tuna.tsinghua.edu.cn/openwrt|g' \
      /etc/opkg/distfeeds.conf                 # 24.10（opkg）
  ```
- LuCI 里改 LAN IP "不生效"= 应用回滚机制在断线后自动撤销。用 SSH 改：
  ```bash
  uci set network.lan.ipaddr='192.168.2.1'; uci commit network; /etc/init.d/network restart
  ```
- 本节新固件出厂即 `192.168.2.1`，两处问题都从根上消失。

### 9.5 体积

功能扩展版（含第三方软件）实测约 47.6–48.1 MiB（24.10，个人/通用）/ 50.6–51.1 MiB
（25.12，个人/通用），远超 nmrpflash 的 32 MiB 上限：**nmrpflash 救不了这个镜像本身**，
救援必须用手里保留的原厂 `1.0.2.128`（31.15 MiB）或 cooluc minimal（19.38 MiB）。
R8500 固件分区是 100 MiB 级别，正常刷机（原厂 Web UI / sysupgrade）不受影响。

### 9.6 个人版镜像（`PERSONAL=1`，配置不公开）

`private/`（gitignored）作为 `files/` 覆盖层整体打进固件：LAN 网段、无线
SSID/密码、root 密码哈希、ZeroTier 节点身份（不含 Network ID）、frpc / DDNS 配置
全部来自自己的旧固件备份。
`r8500-defaults` 对个人版自动降级——LAN 只在仍为出厂值时才改、主机名只在
仍为 OpenWrt 时才改、无线逻辑跳过（认 `.r8500-wifi-on` 标记）。通用镜像
（默认 `PERSONAL=0`）不含任何私有信息。

### 9.7 路线定位：与其他发行版 / 在线构建的关系

| 路线 | R8500 现状 | 结论 |
|---|---|---|
| **ImmortalWrt**（25.12.2 活跃，bcm53xx 目标齐全） | 发布列表里有 R6250/R7000/R8000，**唯独没有 R8500**——上游 `DEFAULT := n` + 板级 blob 缺失被原样继承 | 通用发行版解决不了 blob 与 profile 问题 |
| **X-Wrt / 其他中文分支** | 同样跟随上游 bcm53xx，R8500 无官方产物 | 同上 |
| **openwrt.ai（Kwrt 在线定制）** | 设备矩阵是 x86/MediaTek/Qualcomm/Rockchip/MT7621，**无 bcm53xx**；缓存预编译因此"两分钟出固件" | 定制服务模式可参考，但对我们设备无效 |
| **cooluc 归档** | 已停更（2025-09-15），最终 24.10.2 | 本项目即其延续 |
| **本项目（自建 buildroot）** | 唯一注入板级 blob + 移除 `DEFAULT := n` 的活路线 | 保持 |

可借鉴的做法均已吸收：sbwml 的 `IGNORE_ERRORS="n m"` 容错、Go 工具链升级
思路（我们用 `GOTOOLCHAIN=auto` 达成同样效果）、`files/` 覆盖层（个人版）、
translation 改名（我们的 feed 本身就带 zh_Hans，无需转换）。

---

### 9.8 交付镜像（八个）与开箱默认值

一次发布 = 2 个版本（24.10.8 / 25.12.6）× 通用版 / 个人版 × `.chk` / `.trx`，共 8 个镜像，放在 `images/` 下按版本分目录，附带每个镜像的 manifest、总表 `SHA256SUMS` 和一页说明 `README.txt`。`.chk` 与 `.trx` 内容相同（后者去掉 58 字节 NETGEAR 头），任选其一。

发布用 `FRESH=1 bash build.sh`：每棵源码树先 `make clean`，内核和全部包从源码重编（工具链保留），避免 feed 副本、半截缓存之类的陈旧产物混进镜像——真机上踩过的坑：`src-cpy` feed 每次构建整体复制 `feeds.local/`，构建期对副本的改动只对下一次构建生效，所以 `build.sh` 的菜单补丁一律改源再同步副本，并对改动的包强制重编。

**刷上就能用的状态**（两个版本一致）：

| 组件 | 默认 | 说明 |
|---|---|---|
| 网络 / WiFi / DHCP / 防火墙 / LuCI | 运行 | 通用版 LAN 192.168.2.1、开放 WiFi、无 root 密码；个人版带你自己的配置 |
| MosDNS | 运行 | DNS 分流 + 去广告，上游见 9.1 |
| frpc | 个人版运行 / 通用版停用 | 通用版只有示例配置（指向 127.0.0.1）|
| IPv6 | 自动 | `wan6` 请求委派，内网按上游走服务器 / 中继 / 仅 ULA |
| PassWall | 已安装，不自启 | 不带节点；要用的节点自己加 |
| 家长控制（oaf） | 已安装，不自启 | 启动项里打开后用「服务 → 家长控制」配规则 |
| DDNS / UPnP / KMS / AirConnect / WoL / ZeroTier / EQoS 限速 / 带宽监视 / 定时重启 | 已安装，不自启 | 「系统 → 启动项」里打开即用；ZeroTier 不带 Network ID |
| 磁盘：磁盘管理 / 网络共享 / USB 打印机 / 挂载点 | 已安装（无守护进程，或不自启） | ext4 / exfat / ntfs3 / btrfs / vfat 内核模块齐全，U 盘即插即用；开机自动挂载在「系统 → 挂载点」 |
| 排障工具 | 命令行 | `tcpdump`、`ethtool`、`drill`、`iperf3`，终端在「系统 → 终端」 |
| 在线升级（OTA） | 有 `OTA_URL` 时内置 | 「系统 → 在线升级」，只在本分支内提示新版本；见 9.10 |
| 已移除 | — | watchcat、attendedsysupgrade、锐捷认证、USB 无线网卡固件、argon（个人版）|

WAN 连上 20 秒后 `/tmp/r8500-wandiag.log` 自动生成一份只读体检（含 WAN 口抓包），换了上级看它就知道问题在哪一层。

### 9.9 发布前核验（2026-12-02）

脚本层：

- `bash -n` / `sh -n` 覆盖 `build.sh`、全部 hotplug 与 uci-defaults、发布/校验/刷机脚本，全部通过。
- LuCI 菜单 JSON 合法、无重复键；Makefile 安装清单与实际文件一致。
- 两棵树 `CHECK_ONLY=1` 均 rc=0：R8500 profile、本地包、中文翻译仍在；r24 新增的
  `ethtool` / `drill` / `iperf3` / `block-mount` / ext4 / usb-storage / UAS 全部选中；
  `BRCMFMAC_USB` 已关；锐捷认证、USB 无线固件未被选中；`luci-app-ota` 按 `OTA_URL` 开关。
- `private/`、`images/` 未被跟踪；跟踪文件和文档中没有个人 LAN / SSID / MAC / ULA /
  密码 / FRP 令牌 / ZeroTier Network ID。

镜像层（`verify-v18.sh` 从 `.chk` 解出 rootfs，读镜像自己的 apk/opkg 数据库）：

| 变体 | 结果 |
|---|---|
| 25.12.6 个人版 | PASS，387 包，53,084,218 B |
| 25.12.6 通用版 | PASS，392 包，53,608,506 B |
| 24.10.8 个人版 | PASS，383 包，49,938,490 B |
| 24.10.8 通用版 | PASS，388 包，50,462,778 B |

（r25，含在线升级；r24 的数字见 `docs/项目纪要.md` 第 16 节。）8 个文件
`sha256sum -c images/SHA256SUMS` 全部 OK；每个目录只有一份 manifest；`.trx` 与
`.chk` 去掉 58 字节头后的内容一致；`fw-25.12.json` / `fw-24.10.json` 清单已生成。

本轮共修正 11 处：`build.sh` 补禁用包/必需包断言、`FRESH` 的 `make clean` 移到
`make defconfig` 之后、24.10 菜单 depends 按分支归一化；`verify-v18.sh` 统一 manifest
命名、隐私标记改为从 `private/` 读取；若干过时注释与 README 状态同步。
完整记录（检查项、根因、复跑命令、未完成事项）见 `docs/项目纪要.md` 第 16 节。

复跑命令：

```bash
bash -n build.sh
CHECK_ONLY=1 BRANCH=24.10 bash build.sh
CHECK_ONLY=1 BRANCH=25.12 bash build.sh
/tmp/opencode/verify-v18.sh 25.12.6-personal   # 其余变体同理
cd images && sha256sum */*.chk */*.trx > SHA256SUMS && sha256sum -c SHA256SUMS
```

### 9.10 在线升级（OTA）与公开发布

**固件侧**（`OTA_URL=<清单地址>` 时启用，两个变体共用一套代码）：

- 「系统 → 在线升级」页面来自 `luci-app-ota`（jjm2473，small feed），构建时打了五个补丁
  （`build.sh` 4c）：板名读 `/tmp/sysinfo/board_name`、构建时间读 `/etc/r8500-release`、
  清单请求跟随跳转、下载带 `Accept: application/octet-stream`（GitHub API 资产端点需要）、
  主地址失败依次试清单里的 `mirror` 数组。
- 清单格式：`{"netgear,r8500":[{"build_date","sha256sum","url","mirror":[...]}]}`；
  `build_date` 必须与镜像里 `/etc/r8500-release` 的 `BUILD_DATE` 同源（`build.sh` 每次构建
  重写该文件，并把同名 `.release` 戳放在 `.chk` 旁边；`tools/gen-ota-manifest.py` 据此生成清单）。
- 流程：检查 → 下载到 `/tmp/firmware.img` → 校验 sha256 → `sysupgrade -T` 预检 → 刷写。
  勾选“保留配置”时 `/etc/config/*`、`/etc/dropbear/`、`/etc/zerotier/`（keep.d 新增）会保留；
  **整个首启默认值脚本只在真正的首次启动执行**（`/etc/config/r8500` 的 `services_done` 标记）：
  保留配置升级后它只刷新 OTA 清单地址，语言、主题、NTP、MosDNS、启动项等保留的配置不会被冲掉。
- **个人版也带 OTA，但拉到的是公开版镜像**：刷完得到“公开版 + 保留的个人配置”；想要干净的
  个人版就手动备份（「系统 → 备份/升级 → 生成备份」或 `sysupgrade -b`）后刷个人版再还原。
- 没给 `OTA_URL` 的镜像不含 OTA 页面（`build.sh` 断言 `luci-app-ota` 不得出现）。

**发布侧**（公开发布仓与本仓库分离，见 `tools/sync-public.sh`）：

- 本仓库是唯一开发主仓（私有）；`bash tools/sync-public.sh` 把可公开文件单向同步到
  `/data/r8500-openwrt-public`（独立 git 仓库，历史从头开始），blob 只以 `blobs.tar.gz.gpg`
  出现（口令在 `private/blob-passphrase.txt`，同时是 GitHub Secret `BLOB_PASSPHRASE`）。
- 三个通道（`CHANNEL`，工作流 `channels` 输入控制）：
  | 通道 | 源码 | 内容 | OTA | 发布 |
  |---|---|---|---|---|
  | `releases` | OpenWrt 最新 Releases tag | 全部第三方包 | 有 | 默认发布，推荐 |
  | `minimal` | 同一 tag | `THIRD_PARTY=0`，无第三方插件（官方源的 ddns/frpc/upnp/ksmbd/ttyd 等仍在）；25.12.6 实测 239 包、19.25 MiB，**小于 32 MiB，nmrpflash 可直接刷** | **无**（OTA 客户端来自第三方 feed），升级手动刷机 | 默认发布 |
  | `snapshots` | openwrt-24.10 / 25.12 **分支尖端** | 同 releases | 有（`fw-snap-<branch>.json`） | **默认不发布**，`channels=releases+minimal+snapshots` 才包含；预发布、标注未真机回归 |
- 暂不发布 snapshots 的理由（2026-12-02 实测）：两个分支尖端都只比各自的 tag 多 1 个提交
  （25.12 是 mediatek revert、24.10 是构建系统修复，均与 bcm53xx 无关），发出去和 releases
  基本一样，却要多维护一个通道、多一批未真机验证的镜像、OTA 还会频繁打扰用户。等分支
  积累了一批 backports（下次点版本发布前几周）再开不迟。
- 公开发布仓的工作流在 `tools/public-workflows/`：`check.yml`（push 验配置）、
  `release.yml`（手动触发：按通道 × 分支并行编译通用版 → 各建 Release
  `v<版本>-r<号>[-minimal]` / `snap-<分支>-<日期>` → 取 `.chk` 资产 id 生成清单 →
  发布 GitHub Pages 下载站，主地址 `api.github.com` 资产端点、备用地址 Pages `dl/` 副本）。
- 下载站是 `tools/gen-pages.py` 生成的纯静态页（不依赖 GitHub API），按通道分节，
  含文件表、sha256、刷机警告与在线升级说明。

## 10. 参考与来源

- 归档站（含停更声明、完整版 75.9 MB 固件、`/recovery/` 原厂 chk 与 nmrpflash）：https://r8500.cooluc.com/
- NETGEAR 官方 R8500 固件 1.0.2.128（回退用，31.15 MiB）：https://kb.netgear.com/000060249/R8500-Firmware-Version-1-0-2-128
- NETGEAR 官方 R8500 固件 1.0.2.160（较新，32.52 MiB，超 nmrpflash 上限）：https://kb.netgear.com/000065097/R8500-Firmware-Version-1-0-2-160
- 本目录的 minimal 最终固件：https://r8500.cooluc.com/minimal/openwrt-24.10/v24.10.2
- 上游 USB 问题与作者结论：https://github.com/openwrt/openwrt/issues/15115
- 恩山原帖与更新日志：https://www.right.com.cn/forum/thread-8362777-1-1.html
- 历史脚本快照（2024-05-08，`9731b62`）：https://github.com/sbwml/r4s_build_script/tree/9731b620537682fa1032b1c53644b296c78167e3
- 25.12 分支 R8500 定义：https://github.com/openwrt/openwrt/blob/openwrt-25.12/target/linux/bcm53xx/image/Makefile#L527-L534
- sysupgrade 认 `.chk` 的规则（`platform.sh`，两分支一致）：https://github.com/openwrt/openwrt/blob/openwrt-24.10/target/linux/bcm53xx/base-files/lib/upgrade/platform.sh
- `.chk` 头格式（`mkchkimg.c`）：https://github.com/openwrt/firmware-utils/blob/master/src/mkchkimg.c
- nmrpflash（已测型号含 R8500、32 MiB TFTP 上限、`-T`/`-B` 用法）：https://github.com/jclehner/nmrpflash
- 归档站 `/recovery/` README（作者实测的 nmrpflash 步骤与时序）：https://r8500.cooluc.com/recovery
- R8000 用 nmrpflash 刷 OpenWrt `.chk` 的实例：https://forum.openwrt.org/t/fixed-23-05-0-netgear-r8000-build/175991/3
- OpenWrt 构建依赖：https://openwrt.org/docs/guide-developer/toolchain/install-buildsystem
- ramdisk/initramfs 不写 flash 测试法：https://openwrt.org/docs/guide-developer/adding_new_device
- OpenWrt 设备页：https://openwrt.org/toh/netgear/r8500

---

## 关于本仓库

这是 **R8500 自构建固件的公开发布仓**：内容由维护者的私有开发仓单向同步
（`tools/sync-public.sh`），GitHub Actions 在这里编译通用版镜像、发布 Release
与 GitHub Pages 下载站，并提供「系统 → 在线升级」。开发仓里的个人版配置、
`private/` 覆盖层、构建记录（`docs/项目纪要.md`）等不进入本仓库；
README 中提到的这些路径属于开发仓。板级无线 blob 以 `blobs.tar.gz.gpg`
加密存放，由 Actions 用 Secret 解开，不公开明文。
