# Arch Linux 笔记本免重启热切换显卡直通实战指南（RTX 5070 Ti 140W 满血 + KDE Wayland + Looking Glass B7）

> 本指南记录在 **ASUS ROG Strix G16（Core Ultra 9 275HX + RTX 5070 Ti Mobile 140W）+ Arch Linux KDE Wayland** 上，从零搭建**免重启一键热切显卡直通（VFIO）Windows 11 游戏虚拟机**的全过程、完整踩坑排错实录与性能压榨经验。
>
> **致谢与参考**：本方案的核心架构与热切思路参考自 [SHORiN-KiWATA/Shorin-ArchLinux-Guide](https://github.com/SHORiN-KiWATA/Shorin-ArchLinux-Guide)（尤其是《热切换显卡直通》与《KVM 虚拟机》章节），并针对**现代游戏本双显卡（Hybrid MUX）、KDE Wayland 1.8× 缩放、Intel Arrow Lake IOMMU 限制、NVIDIA 笔记本 Code 43 与 65W→140W 功耗墙解锁**做了大量深度改造与实战补充。

---

## 最终达成效果

- **真正免重启热切独显**：宿主 Linux 保持在 Intel 核显运行 KDE Wayland，通过 **eBPF dGPU 屏蔽**实现 0 进程占卡；`nvidia ↔ vfio-pci` 来回热切仅需 **3~8 秒**，桌面零黑屏、零注销。
- **RTX 5070 Ti Mobile 140W 满血直通**：从主板真实固件 `SSDT29` 提取 `NVDA0820 (NVPCF)` 功耗表注入虚拟机，**彻底消除 Code 43 并将功耗从 VBIOS 保底 `65W (P4)` 解锁至完整 `140W (115W Base + 25W Dynamic Boost)`**，PCIe 满速跑在 **Gen 5.0 x8 (`32 GT/s`)**。
- **2560×1600 @ 240Hz 原生点对点画质**：Looking Glass B7（Direct3D 12 + KVMFR 128MB DMA-BUF 零拷贝）+ Virtual Display Driver + PipeWire 音频，彻底解决 KDE Wayland `1.8×` 缩放发糊问题。
- **极限低延迟与稳帧**：动态分配 **16 GiB 2MB 大页内存** + 宿主机进程动态隔离至 16 个能效核（`8-23`）+ **8 个纯性能核（`0-7`）100% 独占** + `4.6 GHz` 稳频防 96°C 过热降频 + `invtsc` 硬件时钟 + USB 3.0 HID 键盘。
- **1TB 游戏盘安全共享**：开启虚拟机自动安全卸载 `/mnt/data` 并以 `virtio-blk + io_uring` 直通给 Windows；关闭虚拟机自动归还显卡、释放大页、恢复 24 核并重新挂载 `/mnt/data` 回 Linux。
- **一键启停与重启持久化**：免密 `vfio-vm start / stop / lg / status` 命令 + KDE 开始菜单一键快捷方式，宿主机重启后照常生效。

---

## 目录

1. [硬件与软件环境](#1-硬件与软件环境)
2. [与原帖（Shorin-ArchLinux-Guide）的核心差异对比](#2-与原帖shorin-archlinux-guide的核心差异对比)
3. [完整搭建全流程](#3-完整搭建全流程)
4. [全程踩坑与排错实录（12 个真实案例）](#4-全程踩坑与排错实录12-个真实案例)
5. [仓库文件说明](#5-仓库文件说明)
6. [日常使用与快捷键速查](#6-日常使用与快捷键速查)
7. [核心经验总结](#7-核心经验总结)

---

## 1. 硬件与软件环境

| 项目 | 配置 |
| --- | --- |
| 机型 | ASUS ROG Strix G16 (`G615LR`) |
| CPU | Intel Core Ultra 9 275HX（Arrow Lake，24 核无超线程：8 P-Core `0-7` + 16 E-Core `8-23`） |
| 核显 / 独显 | Intel 核显 (`0000:00:02.0`) + NVIDIA RTX 5070 Ti Mobile (`0000:02:00.0` + 音频 `0000:02:00.1`，独占 IOMMU Group 14) |
| 内存 | 30 GiB（分配 16 GiB 动态 2MB 大页给虚拟机） |
| 存储 | 系统盘 NVMe（新增 64G ext4 分区挂载 `/var/lib/libvirt/images` 存 55G 系统镜像）+ 1TB WD Blue SN5000 游戏盘（NTFS，日常挂 `/mnt/data`，进 VM 独占直通） |
| 宿主系统 | Arch Linux + KDE Plasma Wayland（2560×1600 @ 240Hz，缩放 `1.8×`） |
| 虚拟化栈 | QEMU + Libvirt + OVMF + SWTPM 2.0 + KVMFR (`128 MB`) + Looking Glass B7 |
| 客户机系统 | Windows 11 X-Lite (`Optimum 11 26H1 Pro v2`) |

---

## 2. 与原帖（Shorin-ArchLinux-Guide）的核心差异对比

原作者 [Shorin-ArchLinux-Guide](https://github.com/SHORiN-KiWATA/Shorin-ArchLinux-Guide) 给出了非常清晰的热切框架（动态大页、KVMFR 共享内存、热解绑 `nvidia` 绑定 `vfio-pci`、Looking Glass 渲染）。但在**现代游戏本 + KDE Wayland + RTX 50 系移动端**环境下，直接套用台式机思路会撞上多堵硬墙，以下是关键升级点：

| 维度 | 原帖 / 传统桌面端方案 | 本次笔记本实战改造方案 |
| --- | --- | --- |
| **防桌面进程占卡** | 常用 `KWIN_DRM_DEVICES` 环境变量或注销重启桌面 | `KWIN_DRM_DEVICES` 在 KDE Wayland 上因 PCI 路径含冒号 `:` 极易导致**重登死黑屏**！改用 **G-Helper 的 eBPF 屏蔽（`gpu-helper bpf-block`）+ `nvidia-modprobe -c=0 -u`**，在内核层精准拦截 19 个独显节点，彻底 0 占卡且零黑屏风险 |
| **Intel 新平台 IOMMU** | 默认 `<cpu mode='host-passthrough'/>` | Arrow Lake DMAR 地址宽度为 42-bit，16G BAR1 + 128MB `kvmfr0` 会触发 `vfio_container_dma_map = -22 (EINVAL)` 直接崩溃，必须加 `<maxphysaddr mode='passthrough' limit='39'/>` |
| **笔记本 Code 43** | 桌面卡通常只需隐藏 KVM / Hyper-V | 笔记本 NVIDIA 驱动强制检查 ACPI 电池 `PNP0C0A` + PCIe 多功能拓扑，必须注入虚拟电池 SSDT 并将 GPU/Audio 合并到同一 Root Port（`multifunction='on'`） |
| **笔记本 65W 功耗锁死** | 桌面卡插电即满血 | 笔记本直通后缺少 `ACPI\NVDA0820 (NVPCF)`，RTX 5070 Ti 被锁死在 **65W + P4**！需反编译本机 `SSDT29` 提取 `NVDA0820` 静态功耗表注入虚拟机，**解锁完整 140W** |
| **KDE Wayland 小数缩放** | 默认 `fractionScale=no` | KDE 缩放 `1.8×` 下 `fractionScale=no` 会被压成 `1423×889` 再拉伸发糊；改为 **`fractionScale=yes` + 双缓冲** 才实现真 `2560×1600` 点对点清晰 |
| **笔记本共用热管过热掉帧** | 只需绑定核心 | 140W 独显满载时 CPU 冲 5.2GHz 会撞 96°C 掉频到 1.66GHz；通过 **宿主动态隔离到 E-Core `8-23` + P-Core `0-7` 独占稳频 `4.6 GHz`** 彻底稳住 1% Low 帧 |

---

## 3. 完整搭建全流程

### 阶段一：硬件 MUX、存储与虚拟化环境准备
1. **硬件 MUX 切回 Hybrid 模式**：确保内屏由 Intel 核显驱动（`gpu_mux_mode=1`），独显处于空闲可随时热切状态。
2. **独立存放虚拟机镜像**：在主盘划出 64G ext4 分区挂载到 `/var/lib/libvirt/images`，创建 55G `qcow2` 系统盘（`preallocation=metadata`），避免占满根目录；保留 1TB WD Blue SN5000 存放游戏，绝对不直通 `/boot` ESP 分区。
3. **安装组件与权限配置**：
   - 安装 `qemu-desktop libvirt edk2-ovmf swtpm virt-manager dnsmasq dmidecode psmisc openbsd-netcat acpica`
   - 启用 `libvirtd.service` 与 `default` NAT 网络
   - 配置 `/etc/libvirt/qemu.conf`：`user = "<你的用户名>"`、`group = "kvm"`、`remember_owner = 0`，在 `cgroup_device_acl` 中加入 `/dev/kvmfr0` 和 `/dev/vfio/vfio`。
   - 加载 `kvmfr` 模块（`static_size_mb=128`，2560×1600 HDR 240Hz 的理论上限即 128MB，更大无性能增益）。

### 阶段二：Windows 11 安装与基础驱动
1. 使用 QXL + SPICE 临时图形界面安装 Windows 11 X-Lite，加载 `virtio-win.iso` 中的 `viostor` 磁盘驱动。
2. 进系统后通过设备管理器安装 `NetKVM`（网卡）、`vioserial`（串口）、`ivshmem`（共享内存，对应 `PCI RAM Controller`）以及 `guest-agent\qemu-ga-x86_64.msi`（实现 3~5 秒快速优雅关机）。

### 阶段三：部署开机 eBPF dGPU 屏蔽（免重启热切核心）
部署 [`scripts/vfio-ebpf-shield.sh`](scripts/vfio-ebpf-shield.sh) 与 [`scripts/vfio-ebpf-shield.service`](scripts/vfio-ebpf-shield.service)：
- **关键细节**：必须在执行 `gpu-helper bpf-block on 0000:02:00.0` 之前先运行 **`nvidia-modprobe -c=0 -u`**，提前创建 `/dev/nvidia0` 和 `/dev/nvidiactl`，确保 eBPF 一次性拦截全部 **19 个**设备节点（而不是 17 个），这样 SDDM/KWin/Plasma 启动时完全摸不到独显。
- 脚本自身热切驱动时，先执行 `gpu-helper bpf-block allow-pid $$` 给当前 Shell 及子进程放行，再以单条原子命令 `modprobe -r nvidia_drm nvidia_modeset nvidia_uvm nvidia` 卸载驱动并绑定 `vfio-pci`。

### 阶段四：直通 RTX 5070 Ti + 解决 Code 43 + 解锁 140W 满血功耗
1. **修复 Intel 平台 DMA 映射崩溃**：在 `<cpu>` 中加入 `<maxphysaddr mode='passthrough' limit='39'/>`。
2. **修复 PCIe 多功能拓扑**：将 `02:00.0`（显卡）与 `02:00.1`（音频）放到同一个 PCIe Root Port（`bus='0x06' slot='0x00' function='0x0' multifunction='on'` 与 `function='0x1'`）。
3. **提取并编译本机 `NVDA0820` (`NVPCF`) + `ACPI0003` + `PNP0C0A` SSDT**：
   ```bash
   # 1. 在自己本机查找包含 NVDA0820 的 ACPI 表并反编译
   sudo grep -l "NVDA0820" /sys/firmware/acpi/tables/SSDT*
   sudo cp /sys/firmware/acpi/tables/SSDT29 /tmp/SSDT29.aml
   iasl -d /tmp/SSDT29.aml

   # 2. 核对 ACBT / AMAT / Case 1/3/4 参数后编译（仓库已提供 ROG Strix G16 成品）
   iasl -p SSDT1 configs/SSDT1_nvpcf.asl
   sudo cp SSDT1.aml /var/lib/libvirt/images/SSDT1.dat
   ```
   在 Libvirt XML 末尾通过 `-acpitable file=/var/lib/libvirt/images/SSDT1.dat` 注入。
   重启虚拟机后，Windows 自动识别 `NVIDIA Platform Controllers and Framework`，`nvidia-smi` 功耗上限立刻从 `65W (P4)` 解锁为 **`140W` + PCIe Gen 5.0 x8 (`32 GT/s`)**。

### 阶段五：Looking Glass B7 + Virtual Display Driver（2560×1600 @ 240Hz）
1. Windows 内安装官方 **Looking Glass Host B7**（从官网下载 zip 解压运行）和 **Virtual Display Driver**（在设备管理器确认出现虚拟显示器，分辨率设为 `2560×1600 @ 240Hz`）。
2. 确认 Looking Glass 画面成功出图后，**从 Libvirt XML 中永久删除临时 QXL 显卡**（改为 `<video><model type='none'/></video>`），避免双屏导致 SPICE 鼠标坐标错位。
3. 使用 [`configs/looking-glass-client.ini`](configs/looking-glass-client.ini)：
   - `fractionScale=yes`（适配 KDE Wayland `1.8×` 缩放，1:1 物理像素清晰渲染）
   - `jitRender=no` + `[egl] doubleBuffer=yes`（Wayland 240Hz 平顺同步）
   - `captureOnFocus=no` + `rawMouse=no` + `grabKeyboardOnFocus=yes` + `escapeKey=KEY_F12`（桌面不乱跳，游戏按 `F12` 锁鼠标与 `Win` 键）

### 阶段六：极限性能调优与一键启停
1. **2MB 大页 + 高精度时钟**：XML 开启 `<memoryBacking><hugepages/></memoryBacking>` 与 `<feature policy='require' name='invtsc'/>`。
2. **宿主隔离 + P-Core 4.6 GHz 稳频**：[`scripts/vfio-vm`](scripts/vfio-vm) 启动虚拟机时自动：
   - `systemctl set-property --runtime system.slice user.slice init.scope AllowedCPUs=8-23`（宿主全退回 16 个 E-Core）
   - P-Core `0-7` 切 `performance` 并稳频 `4.6 GHz`（避免 140W 满载时 5.2GHz 冲 96°C 过热掉频）
   - 关机时自动恢复全部 24 核、满血最高睿频、释放大页、归还独显给 Linux、重开 eBPF 屏蔽并重新挂载 `/mnt/data`。
3. **USB 3.0 HID 键盘**：加入 `<input type='keyboard' bus='usb'/>`，淘汰高延迟 PS/2 模拟键盘。
4. **免密与一键快捷方式**：
   - `/etc/sudoers.d/vfio-vm`：`你的用户名 ALL=(root) NOPASSWD: /usr/local/bin/vfio-vm`
   - 复制 [`configs/desktop-shortcuts/`](configs/desktop-shortcuts/) 到 `~/.local/share/applications/`。

---

## 4. 全程踩坑与排错实录（13 个真实案例）

| # | 现象 / 报错 | 真正根因 | 最终解决方案 |
| --- | --- | --- | --- |
| 1 | 设置 `KWIN_DRM_DEVICES=/dev/dri/by-path/pci-0000:00:02.0-card` 后 KDE 重登**直接死黑屏** | KWin 用冒号 `:` 分割多设备路径，PCI 路径本身含多个 `:` 导致解析彻底崩溃 | 立刻删除 KDE env 脚本，改用 **G-Helper eBPF 屏蔽**，零黑屏风险 |
| 2 | 开机启用了 eBPF 屏蔽，但 `kwin_wayland` 和 `plasmashell` 仍占着 `/dev/nvidia0` 和 `/dev/nvidiactl` | 开机早期这两个设备节点尚未创建，eBPF 只拦到了 17 个文件（少 2 个） | 在 `vfio-ebpf-shield.sh` 和 `vfio-vm` 开启屏蔽前先跑 `nvidia-modprobe -c=0 -u`，拦满 **19 个节点** |
| 3 | `vfio-vm bind-vfio` 报 `卸载模块 nvidia_modeset 失败`，但 `fuser` 显示 0 进程占用 | `for` 循环逐个 `modprobe -r` 触发模块依赖/重载竞态 | 改为单次原子命令 `modprobe -r nvidia_drm nvidia_modeset nvidia_uvm nvidia` |
| 4 | 启动虚拟机时无法安全卸载 `/mnt/data`（目标忙） | KDE 动态壁纸插件播放游戏盘里的 `.mp4`，且 Flatpak Firefox 预览图片后残留了工作目录在 `/mnt/data` 的 `bwrap` 进程 | 将壁纸切换/移回主盘；严禁 `umount -l` 强行直通（会损坏 NTFS），先安全释放占用再卸载 |
| 5 | 虚拟机开机 1 秒直接崩溃，日志报 `vfio_container_dma_map(..., 0x38800000000, ...) = -22 (Invalid argument)` | Intel Arrow Lake DMAR 地址宽度受限，16G GPU BAR1 + 128MB `kvmfr0` 被 OVMF 映射到超界高地址 | `<cpu>` 中增加 `<maxphysaddr mode='passthrough' limit='39'/>`，日志立刻 0 警告 |
| 6 | Windows 装完 RTX 5070 Ti 驱动后设备管理器报黄色感叹号（**Code 43**） | 笔记本 NVIDIA 驱动检查 ACPI 电池 `PNP0C0A` 且对 PCIe 多功能拓扑敏感 | 注入 `SSDT1.dat`（含 `BAT0`）+ 将 `02:00.0` 和 `02:00.1` 合并到同 Root Port 并设 `multifunction='on'`，一发消除 |
| 7 | Looking Glass Host 报 `This app can't run on your PC`；客户端一直等不到画面，Host 日志报 `Failed to locate a valid output device` | 命令行直下下成了官网跳转页；且虚拟显示器 zip 只解压未在设备管理器「添加过时硬件」安装，RTX 5070 Ti 上无可用输出 | 在 Windows 内从官网下载 B7 zip 安装；装好虚拟显示器后 `/dev/kvmfr0` 立刻出现 `LGMP` 帧头 |
| 8 | Looking Glass 画面出来了，但鼠标每点一下就瞬移/重置到固定位置，完全无法操作 | 临时 QXL（1 号屏）未删导致 Windows 仍为双屏扩展（切 Only 2 时黑屏 15 秒自动还原），同时 `captureOnFocus=yes` + `rawMouse=yes` 与 USB 平板绝对坐标冲突 | 永久删除 QXL（`<model type='none'/>`）+ `client.ini` 改 `captureOnFocus=no` / `rawMouse=no` + 关闭 `virt-manager` 避免抢 SPICE 通道 |
| 9 | Looking Glass 画面比原生 Windows 发糊 | KDE 屏幕缩放为 `1.8×`，`fractionScale=no` 导致 Wayland 只分配 `1423×889` 画布再拉伸到 `2560×1600` | `client.ini` 改为 `fractionScale=yes`，立刻恢复真 `2560×1600` 点对点锐利画质 |
| 10 | 进《幻兽帕鲁》最高/中画质帧数不变（60~100 帧），`nvidia-smi` 显示 **`64W / 65W` + `P4`** | 虚拟机缺主板 `ACPI\NVDA0820 (NVPCF)` 功耗框架，显卡被锁在 VBIOS 保底 `65W`（即使已加 `ACPI0003` 交流电源也解不开） | 反编译本机 `SSDT29` 提取真实 `NVDA0820`（`ACBT=0x0190 +50W`，`AMAT=0xC8 +25W`）编译进 `SSDT1.dat`，**直冲 140W 满血** |
| 11 | 140W 满血后，游戏每隔固定几秒突然掉到极低帧再恢复 | 宿主机实测：140W 共用热管把 CPU 压到 `46W`，P-Core 冲 `5.2 GHz` 瞬间撞 **`96°C`** 触发过热降频到 **`1.66 GHz`**，1 秒后回弹 | `vfio-vm start` 自动把 P-Core `0-7` 稳频在 **`4.6 GHz`**（温度降至 82~90°C）+ Looking Glass 改双缓冲同步（`jitRender=no` + `doubleBuffer=yes`），彻底稳帧 |
| 12 | 键盘打字卡顿、`Win` 键无效、`vfio-vm stop` 45 秒超时、`vfio-vm lg` 普通用户无效 | 键盘走旧 PS/2；KDE 拦截 `Win` 键；Win X-Lite 忽略 ACPI 关机；脚本 `set -e` 下 `[[ -z ... ]]` 退出且漏判中文 `运行` 状态 | 增加 USB 3.0 HID 键盘；进画面按 `F12` 捕获 `Win` 键；加 `qemu-guest-agent` 通道 + `--mode agent,acpi`；改用 `systemd-run --user` 启动 Looking Glass 并修复脚本边界判断 |
| 13 | `vfio-vm` 报 `/sys/bus/pci/devices/0000:02:00.0/driver_override: 没有那个文件或目录`，`lspci` 里独显整个消失 | G-Helper 开着**持久 Eco 模式**（`/etc/ghelper/persistent-gpu-mode` = `eco`），`ghelper-gpu-boot.service` 每次开机写 `dgpu_disable=1`，固件直接把独显从 PCI 总线断电移除 | G-Helper 切回 **Standard（混合）** 并关闭持久 Eco 后重启；临时恢复：`echo 0 > /sys/devices/platform/asus-nb-wmi/dgpu_disable && echo 1 \| sudo tee /sys/bus/pci/rescan`。直通方案依赖 eBPF 屏蔽而非 Eco 断电，**两者不能同时用** |

---

## 5. 仓库文件说明

```text
.
├── README.md                              # 本指南（完整流程 + 13 个排错实录 + 软件下载链接 + 经验总结）
├── vfio-deck/                             # Phase 1：VFIO Deck 桌面控制中心源码（Tauri v2 + Rust + React）
├── docs/
│   └── PHASE2_ARCHITECTURE.md             # Phase 2：通用一键傻瓜式 VFIO 配置向导总架构蓝图（规划中）
├── scripts/
│   ├── vfio-vm                            # 一键启停/热切/占卡进程检测/eBPF/大页/libvirtd/virbr0/dae/游戏盘挂载/CPU隔离/4.6GHz稳频主控脚本
│   ├── vfio-ebpf-shield.sh                # 开机 eBPF dGPU 屏蔽脚本（含 nvidia-modprobe 预建节点）
│   └── vfio-ebpf-shield.service           # systemd 开机自启服务
└── configs/
    ├── looking-glass-client.ini           # Looking Glass B7（KDE Wayland 1.8x 缩放 + 双缓冲最优配置）
    ├── SSDT1_nvpcf.asl                    # ASUS ROG Strix G16 140W 解锁 ACPI 源码（ACPI0003+PNP0C0A+NVDA0820）
    ├── win11-xlite.sanitized.xml          # 脱敏后的 Libvirt 完整 XML（需替换序列号与游戏盘 by-id）
    └── desktop-shortcuts/                 # 传统 KDE 快捷方式（已被 vfio-deck 桌面软件替代，仅留作参考）
```

---

## 6. VFIO Deck 桌面控制中心（Phase 1）与日常使用

为了替代零散的终端命令和 3 个桌面快捷方式，本仓库内置了基于 **Tauri v2 + Rust + React** 开发的桌面控制中心 **`vfio-deck/`**：

- **一键控制**：启动 Windows VM、唤起 Looking Glass、优雅停止 VM、二次确认强制断电、静默启动 VM。
- **全自动独显与 eBPF 生命周期**：
  - 启动 Windows VM 时，自动开启 eBPF 屏蔽 → 校验无占卡进程 → 卸载 `nvidia` 绑定 `vfio-pci` → 拉起 VM；
  - 停止 Windows VM 后，归还 `nvidia` 驱动并自动解除 eBPF 屏蔽，**Linux 宿主机立即可直接使用独显**，无需手动切换。
- **零开机常驻虚拟机后台**：
  - `libvirtd`、`virbr0`（`dnsmasq`）和 `dae` 的 `lan_interface: virbr0` 均随 `vfio-vm start/stop` 按需启停，平时开机零虚拟机后台进程。
- **文件共享与工具热插**：一键打开 `~/VMShare`（Virtio-FS 共享盘）、一键打包并热插 Windows 工具光盘（`virtio-win-guest-tools.exe` + `WinFsp`）。
- **系统托盘常驻**：关闭窗口自动最小化到托盘，托盘菜单可直接启停 VM 与唤起 Looking Glass。
- **占卡进程检测与安全清理（新）**：
  - 切 VFIO 前自动扫描占用独显的进程，区分「关键进程」（`kwin_wayland`、`plasmashell` 等桌面合成器/系统进程）与「可强杀」进程；
  - 只有非关键进程占卡时，弹窗确认后开启 eBPF 屏蔽并强制结束它们（如 Firefox `rdd` 子进程会自动切回核显重建，网页不丢失）；取消则本次启动直接中止；
  - 关键进程占卡时直接拒绝强杀，提示注销/重启桌面会话后再试，杜绝桌面崩溃。
- **高级手动控制面板（新）**，每一项都带二次确认与「VM 运行中禁止」保护：
  - 独显：手动切至 VFIO 直通态 / 归还宿主机 NVIDIA；
  - eBPF 屏蔽：手动开启 / 关闭；
  - 2MB 大页：手动分配 16 GiB（8192 页）/ 释放残留大页；
  - `libvirtd`：手动启动 / 停止残留服务；
  - 游戏盘 `/mnt/data`：安全卸载给 VM 独占 / VM 关闭后挂回 Linux（被占用时自动中止并列出 `fuser` 占用进程，VM 运行中严禁挂载）；
  - 虚拟网络 `virbr0` 与 `dae` 分流：可独立开关，关闭 `dae` 分流不影响 NAT 上网。

`vfio-deck` 通过 `sudo -n /usr/local/bin/vfio-vm <子命令>` 调用后端，对应新增子命令：

```text
vfio-vm bind-vfio [--kill-holders]   # 切 VFIO，可选自动清理非关键占卡进程
vfio-vm gpu-holders [--prepare]      # 列出占用独显的进程（关键/可强杀）；--prepare 先做常规释放再扫描
vfio-vm kill-gpu-holders             # 开启 eBPF 屏蔽并结束非关键占卡进程
vfio-vm lg-stop                      # 关闭 Looking Glass 客户端
vfio-vm net <on|off>                 # 开关 libvirt default 网络（virbr0 / dnsmasq）
vfio-vm dae <on|off> | dae-status    # 开关 / 查询 dae 对 virbr0 的分流
vfio-vm ebpf <on|off>                # 手动开关 eBPF 独显屏蔽
vfio-vm hugepages <on|off>           # 手动分配 / 释放 2MB 大页
vfio-vm libvirtd <on|off>            # 手动启停 libvirtd
vfio-vm data <mount|umount>          # 游戏盘挂回 Linux / 安全卸载给 VM
```

> [!WARNING]
> 如果你同时装了 G-Helper，**不要**开启它的「Eco / 持久 Eco」GPU 模式：它会在开机时写 `dgpu_disable=1` 把独显从 PCI 总线上断电移除，`vfio-vm` 将找不到 `0000:02:00.0`（见排错实录 #13）。本方案只需要 G-Helper 的 eBPF 屏蔽功能。

### 编译安装 VFIO Deck（Arch Linux）

```bash
sudo pacman -S --needed webkit2gtk-4.1 libayatana-appindicator librsvg base-devel
cd vfio-deck
npm install
npm run tauri build
sudo install -m 755 src-tauri/target/release/vfio-deck /usr/local/bin/vfio-deck
```

### Looking Glass 常用快捷键

- `F12`：锁定 / 释放键鼠（锁定后 `Win` 键与 `Alt+Tab` 均传给 Windows）
- `F12 + F`：全屏 / 窗口切换
- `F12 + Q`：退出画面窗口（虚拟机后台继续运行）

---

## 7. 必备软件与 Windows EXE 下载链接汇总

### Linux 宿主机侧软件

| 软件 / 组件 | 用途 | 获取方式 / 官方链接 |
| :--- | :--- | :--- |
| **QEMU / Libvirt / OVMF / SWTPM** | KVM 虚拟化核心、UEFI 与 TPM 2.0 | `sudo pacman -S qemu-full libvirt edk2-ovmf swtpm dnsmasq` |
| **virtiofsd** | Virtio-FS 宿主机与虚拟机原生高速共享目录后端 | `sudo pacman -S virtiofsd` |
| **acpica (`iasl`)** | 反编译宿主机 `SSDT` 并编译满血功耗 `SSDT1.dat` | `sudo pacman -S acpica` |
| **xorriso** | 打包 Windows 工具光盘 ISO 热插给虚拟机 | `sudo pacman -S xorriso` |
| **Looking Glass B7（客户端 + `kvmfr`）** | 零拷贝低延迟 240Hz 共享内存画面输出 | [Looking Glass 官网下载](https://looking-glass.io/downloads) / [GitHub Releases](https://github.com/gnif/LookingGlass/releases) |
| **G-Helper Linux（含 `gpu-helper` eBPF）** | 华硕本风扇/功耗控制及内核层 eBPF 独显屏蔽 | [ghelper-linux GitHub](https://github.com/seerge/g-helper) / 本机 eBPF helper |
| **dae**（可选） | eBPF 透明代理，动态绑定 `virbr0` 实现 VM 智能分流 | [dae GitHub](https://github.com/daeuniverse/dae) / AUR `dae` |
| **VFIO Deck** | 本仓库自带 Tauri v2 桌面控制中心 | 见本仓库 [`vfio-deck/`](./vfio-deck) |

### Windows 虚拟机侧软件与 EXE 安装包（推荐按顺序安装）

| 顺序 | 软件 / 安装包 | 用途 | 官方下载链接 |
| :---: | :--- | :--- | :--- |
| 1 | **`virtio-win-guest-tools.exe`** | 一键安装 VirtIO 驱动 + **SPICE 共享剪贴板 (`vdagent`)** + **QEMU Guest Agent（优雅关机）** + **VirtIO-FS 服务** | [直链下载最新版 EXE](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/latest-virtio/virtio-win-guest-tools.exe) / [完整 virtio-win.iso](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso) |
| 2 | **`winfsp-*.msi`** | Windows 文件系统代理，配合 VirtIO-FS 将宿主机 `~/VMShare` 映射为 `Z:` 盘 | [WinFsp GitHub Releases](https://github.com/winfsp/winfsp/releases/latest) / [官网](https://winfsp.dev/rel/) |
| 3 | **NVIDIA GeForce Game Ready Driver (`.exe`)** | 笔记本 RTX 独显官方驱动（装完需确保已挂载 `SSDT1.dat` 避免 Code 43 与锁 65W） | [NVIDIA 官方驱动下载](https://www.nvidia.cn/drivers/lookup/) |
| 4 | **`looking-glass-host-setup.exe`** | Looking Glass B7 Windows 采集端（**版本号须与宿主机客户端一致**） | [Looking Glass 官方下载页（选 Windows Host）](https://looking-glass.io/downloads) |
| 5 | **Virtual Display Driver (IDD)**（可选） | 当物理显卡无外接 HDMI/DP 欺骗器时，提供 `2560×1600 @ 240Hz` 虚拟显示器给 Looking Glass 采集 | [Virtual-Display-Driver GitHub Releases](https://github.com/VirtualDrivers/Virtual-Display-Driver/releases/latest) |

> **提示**：在 **VFIO Deck** 界面中点击 **「热插 Windows 工具光盘」**，可直接把 `virtio-win-guest-tools.exe` 和最新版 `winfsp-*.msi` 打包成虚拟光驱热插到正在运行的 Windows 虚拟机中。

---

## 8. 第二期规划：通用一键傻瓜式配置向导

为了将这套方案推广到更多新装 Linux 的机器上，第二期（**暂未开发，架构设计已就绪**）计划将 **VFIO Deck** 扩展为全自动配置向导，完整设计蓝图见：

- 📄 **[docs/PHASE2_ARCHITECTURE.md](./docs/PHASE2_ARCHITECTURE.md)**

核心规划包含六大模块：
1. **硬件体检与拓扑探测**：自动识别 IOMMU 分组、双显卡/MUX、CPU 大小核拓扑、物理地址位宽。
2. **宿主机环境部署器**：一键安装依赖、配置 `kvmfr`、eBPF 屏蔽、Looking Glass、Virtio-FS 与 `dae` 按需分流。
3. **ACPI 虚拟电池与满血功耗生成器**：自动提取本机 `NVDA0820` 并编译 `SSDT1.dat`。
4. **Libvirt XML 智能生成器**：按本机硬件自动生成脱敏的 Q35 + OVMF + TPM 2.0 配置。
5. **Windows 工具与驱动光盘打包器**：一键拉取/导入显卡驱动、Looking Glass Host、VirtIO Guest Tools、WinFsp 并打包热插进 VM 供用户手动安装。
6. **事务快照与一键回滚**：所有系统文件修改前自动备份，失败可安全回滚。

---

## 9. 核心经验总结

1. **排错永远先拿数据，不靠猜**：`nvidia-smi` 一眼锁定 `65W + P4`，6 秒 `intel-rapl` + 频率/温度采样一眼抓出 `96°C → 1.66 GHz` 周期降频，`kscreen-doctor -o` 一眼看出 `1.8×` 缩放导致的 `1423×889` 发糊。
2. **笔记本 VFIO 与台式机最大的区别在 ACPI**：想要笔记本独显既不报 Code 43 又能跑出标称满血 TGP，`PNP0C0A`（电池）+ `ACPI0003`（插电）+ 本机提取的 `NVDA0820`（NVPCF 功耗表）缺一不可。
3. **热切稳定性压倒一切**：切勿用 `KWIN_DRM_DEVICES` 冒号路径赌命，也切勿用 `umount -l` 强行直通 NTFS 盘；用内核层 eBPF 屏蔽 + 卸载前强校验才是长期日常可放心使用的方案。
4. **笔记本散热是 CPU 与 GPU 的零和博弈**：独显 140W 满载时给独占的 P-Core 做一个轻微的稳频封顶（如 `4.6 GHz`），牺牲极小峰值频率就能换来 10°C 温降和彻底消除 1% Low 帧掉帧，体验提升远大于硬冲 5.2 GHz。
