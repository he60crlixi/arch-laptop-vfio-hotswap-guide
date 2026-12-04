# VFIO Deck Phase 2：通用一键傻瓜式 VFIO 配置向导 — 总架构蓝图

> **状态**：架构设计文档（**暂未实现**，待 Phase 1 稳定后由仓库维护者拍板启动开发）

## 1. 设计目标

将本指南中手动完成的 **Arch Linux 无重启笔记本独显热切 + Looking Glass + 满血功耗解锁 + 共享剪贴板/文件 + 透明分流** 全流程，沉淀为 **VFIO Deck** 的第二期模块，面向新装 Linux 的用户实现：

1. **零命令行门槛**：图形化体检 + 分步确认 + 一键部署，每步可预览变更、支持失败回滚。
2. **跨机型自适应**：自动识别不同笔记本/台式机的 CPU 拓扑、IOMMU 分组、双显卡 PCI ID、MUX 模式与 ACPI 功耗表。
3. **Windows 侧半自动闭环**：在宿主机侧一键拉取并打包所有 Windows 端所需 `.exe` / `.msi` 安装包为虚拟光盘，自动热插进虚拟机，用户只需在 Windows 光驱中按顺序点击安装。

---

## 2. 总体分层架构

```mermaid
flowchart TD
    UI["VFIO Deck 前端 (React + TypeScript)<br/>Phase 1 控制面板 | Phase 2 向导模式"]
    IPC["Tauri v2 IPC / 事件流 (实时日志 + 进度条 + 回滚确认)"]
    CORE["Rust 核心编排引擎 (vfio-core)"]

    M1["1. 硬件体检与拓扑探测<br/>(Hardware Probe)"]
    M2["2. 宿主机环境部署器<br/>(Host Provisioner)"]
    M3["3. ACPI / 满血功耗生成器<br/>(ACPI SSDT Builder)"]
    M4["4. Libvirt XML 智能生成器<br/>(VM Profile Builder)"]
    M5["5. Windows 工具光盘打包器<br/>(Guest ISO Packager)"]
    M6["6. 事务日志与回滚管理器<br/>(Transaction & Rollback)"]

    SYS["Linux 系统层<br/>pacman / mkinitcpio / systemd / libvirt / eBPF / kvmfr / dae"]

    UI <--> IPC <--> CORE
    CORE --> M1
    CORE --> M2
    CORE --> M3
    CORE --> M4
    CORE --> M5
    CORE --> M6
    M1 & M2 & M3 & M4 & M5 & M6 --> SYS
```

---

## 3. 六大核心模块职责规划

### 模块 1：硬件体检与拓扑探测 (`probe/`)
自动扫描宿主机，生成结构化 `HardwareProfile`（JSON），无需用户手查 PCI ID 或核心编号：
- **虚拟化与 IOMMU**：检测 BIOS VT-x/AMD-V、VT-d/AMD-Vi、内核参数（`intel_iommu=on` / `amd_iommu=on`、`iommu=pt`）、`/sys/kernel/iommu_groups` 隔离完整性。
- **双显卡与 MUX 状态**：扫描 `0300`/`0302` PCI 类设备，自动区分核显（iGPU）与独显（dGPU + 伴生音频 `0403`），检查 iGPU 连接状态以判断 `Hybrid` vs `Ultimate` 模式。
- **CPU 大小核拓扑**：解析 `/sys/devices/system/cpu/cpu*/topology` 与 `cpu_capacity` / `cpuinfo_max_freq`，自动区分 P-Core（分配给 VM + 稳频封顶建议）和 E-Core（宿主机隔离保留）。
- **物理地址位宽**：读取 `/proc/cpuinfo` 的 `address sizes`，自动决定 `<maxphysaddr limit='39'/>` 等参数，避免 `vfio_container_dma_map = -22`。
- **磁盘与分区检测**：列出可用 NVMe/SATA 盘及挂载点，**强制禁止选择 `/boot` ESP 分区或根分区**，防止数据损坏。

### 模块 2：宿主机环境部署器 (`provisioner/`)
基于检测结果，按步骤自动配置宿主机（所有高危操作通过 `pkexec` 或受限特权 helper 执行，并先备份原文件）：
- **依赖安装**：自动调用发行版包管理器（优先支持 Arch `pacman`，后续可扩展 Fedora `dnf` / Debian `apt`）安装 `qemu-full`、`libvirt`、`edk2-ovmf`、`swtpm`、`virtiofsd`、`acpica`、`xorriso` 等。
- **内核模块与 KVMFR**：自动配置 `kvmfr`（DKMS）与 `/etc/modprobe.d/kvmfr.conf`（按显示器分辨率自动计算 `static_size_mb`，如 2K/2.5K 128MB、4K 256MB）、`/etc/udev/rules.d/99-kvmfr.rules`。
- **无重启热切保护**：部署开机 eBPF 独显屏蔽服务（`vfio-ebpf-shield.service`，预建 `/dev/nvidiactl` 与 `/dev/nvidia0` 节点）以及按需启停策略（`libvirtd` / `virbr0` 平时不自启）。
- **Looking Glass 客户端**：根据桌面环境缩放比例（如 KDE Wayland `1.5x` / `1.8x`）自动生成最优 `~/.config/looking-glass/client.ini`（开启 `fractionScale=yes`、`doubleBuffer=yes` 等）。
- **可选网络分流**：检测到宿主机运行 `dae` 时，自动配置 libvirt `default` 网络 DHCP 公共 DNS（`dhcp-option=6`）及启停时动态热重载 `lan_interface: virbr0`。

### 模块 3：ACPI 虚拟电池与满血功耗生成器 (`acpi/`)
专门解决笔记本独显直通的 **Code 43** 与 **功耗锁死（如 65W）** 痛点：
- 自动反编译宿主机 `/sys/firmware/acpi/tables/SSDT*`，搜索包含 `NVDA0820`（NVIDIA NVPCF）或厂商功耗控制方法的表。
- 自动组合生成标准 ASL 源码：
  - `ADP1`（`ACPI0003` 交流电源在线）
  - `BAT0`（`PNP0C0A` 虚拟电池，消除笔记本驱动 Code 43）
  - `NPCF`（`NVDA0820`，从本机真实 ACPI 表提取，避免跨机型硬编码风险）
- 调用 `iasl` 编译生成 `/var/lib/libvirt/images/SSDT1.dat` 并自动挂载到 QEMU `-acpitable`。
- 若宿主机非 NVIDIA 笔记本或未找到 `NVDA0820`，自动回退为仅生成 `ADP1 + BAT0` 安全模板。

### 模块 4：Libvirt XML 智能生成器 (`vm_builder/`)
根据 `HardwareProfile` 与用户选择（内存大小、是否启用大页、是否直通游戏盘、共享目录路径）生成开箱即用的 Q35 + OVMF + TPM 2.0 XML：
- 自动配置 `multifunction='on'` 同总线映射独显 + 音频、`vendor_id` 伪装、`invtsc`、`<video><model type='none'/></video>`。
- 自动配置 SPICE（仅本地 `127.0.0.1` 用于剪贴板与音频）、`org.qemu.guest_agent.0`、USB HID 键盘、`ivshmem-plain`（KVMFR）、`virtiofs`（共享文件夹）。
- 自动复制本机 SMBIOS（或允许用户自定义），不硬编码任何个人硬件序列号。

### 模块 5：Windows 工具与驱动光盘打包器 (`guest_iso/`)
在宿主机侧一键下载、缓存、校验 SHA256，并打包成一个带引导说明的虚拟光盘 `VFIO_DECK_SETUP.iso`，通过 `virsh change-media` 热插到虚拟机光驱：
- **`virtio-win-guest-tools.exe`**（VirtIO 全套驱动 + SPICE 剪贴板 `vdagent` + QEMU Guest Agent + VirtIO-FS 服务）
- **`winfsp-*.msi`**（VirtIO-FS 映射成 Windows 磁盘必备）
- **`looking-glass-host-setup.exe`**（自动匹配宿主机安装的 Looking Glass B7 版本号，防止协议不匹配）
- **显卡驱动下载引导 / 离线包导入**：支持用户直接拖入已下载的 NVIDIA/AMD 官方 `.exe` 驱动，或调用官方下载页自动拉取并打入同一张 ISO
- **`00-一键安装清单.txt` / 可选 PowerShell 辅助脚本**：在光盘根目录生成清晰的手动安装顺序指引（1. VirtIO Guest Tools → 2. WinFsp → 3. 显卡驱动 → 4. Looking Glass Host），用户双击即可按序完成。

### 模块 6：事务日志与安全回滚 (`rollback/`)
- 每次修改系统文件（`/etc/default/grub`、`/etc/mkinitcpio.conf`、`/etc/modprobe.d/*`、`/etc/dae/config.dae`、libvirt XML）前，自动在 `~/.local/share/vfio-deck/backups/<timestamp>/` 创建快照与回滚清单。
- 任一步骤失败时，界面展示明确报错原因，并支持一键恢复到修改前的系统状态。

---

## 4. 目录演进规划（Phase 1 → Phase 2）

```text
vfio-deck/
├── src/
│   ├── pages/
│   │   ├── Dashboard.tsx        # Phase 1：日常控制面板（已实现）
│   │   ├── SetupWizard.tsx      # Phase 2：新机一键配置向导（规划中）
│   │   ├── GuestPackager.tsx    # Phase 2：Windows 驱动/EXE 打包中心（规划中）
│   │   └── Settings.tsx         # Phase 2：多 VM / 自定义参数管理（规划中）
└── src-tauri/src/
    ├── lib.rs                   # Tauri 入口与托盘（已实现）
    ├── status.rs                # 硬件状态遥测（Phase 1 已内嵌，Phase 2 拆分）
    ├── probe/                   # Phase 2：硬件与 IOMMU/ACPI 探测
    ├── provisioner/             # Phase 2：宿主机配置与回滚
    ├── acpi/                    # Phase 2：SSDT 提取与编译
    ├── vm_builder/              # Phase 2：Libvirt XML 生成器
    └── guest_iso/               # Phase 2：Windows EXE 下载校验与 ISO 打包
```

---

## 5. 推进原则

1. **安全第一**：绝不自动修改引导分区或强制卸载被占用的磁盘；所有涉及内核参数、fstab、sudoers 的变更必须先给用户展示 diff 再执行。
2. **渐进交付**：Phase 2 拆分为独立里程碑（M1 硬件体检 → M2 Windows 工具光盘打包器 → M3 ACPI 生成器 → M4 全自动部署向导），每完成一个里程碑即可独立使用。
