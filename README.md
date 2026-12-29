# b13pro-ctl

面向 **Apple Silicon Mac (M1 / M2 / M3 / M4)** 外接 **Bigme B13 Pro（`ICND 8001D0`，13.3 英寸 3200×2400 墨水屏）** 的单文件原生 macOS 命令行调优工具。

无需第三方常驻应用，也无需附带额外配置文件——优化后的 256 字节 EDID 在编译期直接嵌入可执行文件，仅依赖 macOS 系统原生框架（`Foundation`、`CoreGraphics`、`IOKit`），一键实现 **3200×2400 物理点对点输出 + 原生 1600×1200 (2× HiDPI) + 8-bit RGB Full + 关闭 GPU 时间抖动**。

---

## 特性

- **单文件、零依赖**：编译产物为单个原生 arm64 可执行文件 `b13pro-ctl`（内嵌优化 EDID），拷贝到任意位置即可直接运行，不依赖 BetterDisplay 或 Stillcolor。
- **物理点对点 + 原生 2× HiDPI**：将 DisplayPort 物理信号锁定为 `3200×2400 @ 60Hz`，并修正面板物理尺寸以触发 macOS 原生 `1600×1200 (2× HiDPI)`（约 300 PPI）。
- **墨水屏画质纯化**：切换至 8-bit RGB Full、移除虚标 HDR10/PQ 与 BT.2020 元数据，并关闭 Apple Silicon GPU 时间抖动（Temporal Dithering）。
- **自动规避 HPD 热插拔陷阱**：采用两步法先完成 `3200×2400` 物理时序稳定，再注入优化 EDID，避免显示器主板 HPD 重启清空虚拟 EDID。
- **安全可回退 & 幂等并发安全**：仅通过 macOS 内存级虚拟 EDID 生效，**绝不刷写显示器固件**；随时可通过 `reset` 或重插线缆恢复出厂状态；内置内核级 `flock` 并发锁与幂等快速路径，重复执行零闪屏。
- **定向生效，不影响其他屏幕**：严格按目标显示器标识（`Vendor=0x0e0f`, `Product=0x1f41`, `ICND 8001D0`）匹配，未接入时静默退出，绝不触碰内置屏或其他外接显示器。

---

## 适用环境与构建依赖

| 项目 | 要求 |
| :--- | :--- |
| **主机** | Apple Silicon Mac（M1 / M2 / M3 / M4 系列，arm64） |
| **系统** | macOS 12 Monterey 及以上（需具备 Apple Silicon DCP `IOMobileFramebufferShim` / `DCPAVServiceProxy`） |
| **显示器** | Bigme B13 Pro（`ICND 8001D0`，Vendor `0x0e0f`，Product `0x1f41`，3200×2400 13.3" 4:3） |
| **构建工具** | Xcode Command Line Tools（`xcode-select --install`，提供 `clang`、`make`、`xxd`）；仅重新生成 EDID 时需要 `python3` |

---

## 安装与快速开始

### 1. 克隆并编译

```bash
git clone https://github.com/oyasmi/b13pro-ctl.git
cd b13pro-ctl
make
```

编译完成后会在 `build/b13pro-ctl` 生成独立单文件二进制，可直接运行：

```bash
./build/b13pro-ctl
```

### 2. 安装到系统 PATH（推荐）

默认安装到 `~/.local/bin/b13pro-ctl`（请确保 `~/.local/bin` 已加入 `$PATH`），也可通过 `PREFIX` 安装到 `/usr/local/bin`：

```bash
# 安装到 ~/.local/bin/b13pro-ctl
make install

# 或安装到 /usr/local/bin/b13pro-ctl
make install PREFIX=/usr/local

# 卸载
make uninstall
```

安装完成后，在任意终端直接输入 `b13pro-ctl` 即可使用。由于优化 EDID 已内嵌在二进制中，你也可以直接将 `build/b13pro-ctl` 复制到任意目录单独携带或分发。

---

## 使用说明

### 日常最常用

```bash
# 一键应用全部显示优化（默认执行 apply；未接墨水屏或已处于最优状态时零闪屏秒退）
b13pro-ctl

# 查看当前实时硬件信号、逻辑分辨率与抖动开关状态
b13pro-ctl status

# 随时还原出厂 EDID（内存态非破坏性回退）
b13pro-ctl reset
```

### 完整命令与选项

```bash
# 1. 应用优化（默认使用内嵌优化 EDID）
b13pro-ctl                                 # 等价于 b13pro-ctl apply
b13pro-ctl apply --force                   # 强制重新注入 EDID（跳过幂等快速路径）
b13pro-ctl apply --edid /path/to/edid.bin  # 使用外部自定义 128/256 字节 EDID（会自动做 VESA 校验）

# 2. 状态查询与设备探测
b13pro-ctl status                          # 键值文本输出
b13pro-ctl status --json                   # 标准 JSON 输出（适合 SwiftBar / Raycast / 脚本集成）
b13pro-ctl detect                          # 仅检测屏幕是否连接（已连接返回退出码 0，未连接返回 1）

# 3. 还原与抖动单独控制
b13pro-ctl reset                           # 仅还原出厂 EDID（保持当前 GPU 抖动状态不变）
b13pro-ctl reset --restore-dither          # 还原出厂 EDID 并重新开启 GPU 时间抖动
b13pro-ctl dither off                      # 单独关闭目标墨水屏 GPU 时间抖动
b13pro-ctl dither on                       # 单独开启目标墨水屏 GPU 时间抖动

# 4. 通用选项
b13pro-ctl --wait 3 apply                  # 延迟 3 秒后再执行命令（便于自动化脚本调用）
b13pro-ctl --version                       # 查看版本与架构信息
b13pro-ctl --help                          # 查看完整帮助
```

### 正常生效后的输出示例

执行 `b13pro-ctl status`，核心指标应满足：

```text
status=online
display=ICND 8001D0 (DisplayID=2, ModeID=12)
native_timing=3200x2400
active_signal=3200x2400 (DPTimingModeId=41)
logical_mode=1600x1200 (pixel=3200x2400, scale=2.0x, 60.00Hz)
physical_size=27x20cm
hdr_pq=false
gpu_dither=false
optimal=yes
```

使用 `b13pro-ctl status --json` 可获得便于程序解析的结构化 JSON：

```json
{
  "active_signal": {
    "dp_timing_mode_id": 41,
    "height": 2400,
    "width": 3200
  },
  "connected": true,
  "display": "ICND 8001D0",
  "display_id": 2,
  "gpu_dither": false,
  "hdr_pq": false,
  "logical_mode": {
    "height": 1200,
    "pixel_height": 2400,
    "pixel_width": 3200,
    "refresh_hz": 60,
    "scale": 2,
    "width": 1600
  },
  "mode_id": 12,
  "native_timing": {
    "height": 2400,
    "width": 3200
  },
  "optimal": true,
  "physical_size_cm": {
    "height": 20,
    "width": 27
  },
  "status": "online"
}
```

---

## 技术原理：问题根因与优化方案

### 为什么这块墨水屏在 macOS 上默认发虚、毛糙？

通过对出厂 256 字节 EDID 与 Apple Silicon `IOMobileFramebufferShim` 硬件状态分析，发现存在以下三处核心问题：

1. **EDID 首选原生时序写错且参数虚标**
   - 出厂 EDID 将 `1920×1440 @ 60Hz` 放在 `DTD[0]`（Preferred / Native Timing），而将面板真实物理分辨率 `3200×2400 @ 60Hz` 排在了 `DTD[2]`。
   - 物理尺寸误报为 `60 cm × 45 cm`（约 29.5 英寸，实际仅 13.3 英寸），同时附带了虚标的 `415 nits HDR10/PQ`、`BT.2020`、`10-bit` 与 `YCbCr` 能力声明。
2. **Apple Silicon DCP 锁死线缆信号导致的二次非整数缩放**
   - Apple Silicon 显示协处理器（DCP）严格以 `DTD[0]` 作为面板 `NativeFormat`。即使在系统设置中选择 `1600×1200`，DisplayPort 线缆实际输出的物理信号依然被锁死在 `1920×1440 @ 60Hz`：
     ```text
     macOS 渲染 3200×2400 (或 1600×1200) 帧缓冲
       ──▶ Apple DCP 5:3 非整数下采样为 1920×1440 经 DP 线发送
       ──▶ 墨水屏主板 3:5 非整数上采样回 3200×2400 物理面板
     ```
   - 两次非整数插值在低灰阶、依赖抖动算法渲染文字的墨水屏上会产生明显灰边与杂点。
3. **显示器自身的硬件 HPD 热插拔陷阱**
   - 当 `ICND 8001D0` 的物理输入时序从 `1920×1440` 切换为 `3200×2400` 时，显示器主板会在约 2~2.5 秒后主动拉低 HPD 引脚重启链路约 5 秒。
   - 如果直接注入虚拟 EDID，随后的 HPD 掉线会让 Apple DCP 立刻清空刚注入的虚拟 EDID 并弹回 `1920×1440`。

### 本工具执行的 6 项优化

| 优化项 | 具体做法 | 技术收益 |
| :--- | :--- | :--- |
| **1. 原生时序重排（`DTD[0] ↔ DTD[2]`）** | 保留原厂 `3200×2400 @ 60Hz` 精确时序（Pixel Clock `497.75 MHz`，Total `3360×2469`），移至 `DTD[0]` 作为首选时序。 | 让 Apple DCP 将线缆信号稳定锁在 `3200×2400 @ 60Hz`，实现 1:1 物理像素对齐。 |
| **2. 物理尺寸修正（13.3" 4:3）** | 将 EDID 物理尺寸从 `60×45 cm` 修正为 `27×20 cm`（DTD 内为 `270×203 mm`）。 | macOS 正确识别约 **300 PPI** Retina 密度，原生开启 `1600×1200 (2× HiDPI)`。 |
| **3. 色深与色彩空间纯化（8-bit RGB Full）** | 将 Block 0 Byte 20 从 `10-bit (0xb5)` 改为 `8-bit (0xa5)`，并在 CTA-861 Block 1 清除 `YCbCr 4:4:4 / 4:2:2` 标记位（`0xf1 → 0xc1`）。 | 降低 25% 链路带宽（`14.93 → 11.95 Gbps`），避免色度抽样带来的文字彩边与发糊。 |
| **4. 剥离伪 HDR10/PQ 与 BT.2020** | 移除 CTA-861 中虚标的 `HDR Static Metadata (ext=6)` 与 `BT.2020 Colorimetry (ext=5)`。 | 避免 macOS 误触发 HDR/EDR 色调映射导致白底发灰、对比度下降。 |
| **5. 关闭 GPU 时间抖动** | 通过 IOKit 对目标 `IOMobileFramebufferShim` 写入 `enableDither = false`。 | 消除 Apple Silicon 默认时间抖动在墨水屏上造成的持续微闪与残影加重。 |
| **6. 两步法安全规避 HPD 掉线** | 先用公开 CoreGraphics API 切到 `3200×2400 (1×)` 并等待硬件 HPD 稳定，再通过 `IOAVServiceSetVirtualEDIDMode` 注入优化 EDID 并锁定 `1600×1200 (2× HiDPI)`。 | 注入时物理时序保持 `3200×2400` 不变，不再触发 HPD 掉线，虚拟 EDID 一次生效。 |

---

## 项目结构

```text
b13pro-ctl/
├── Makefile                                 # 标准构建（自动嵌入 EDID）、EDID 生成、单文件安装卸载
├── README.md                                # 项目文档
├── LICENSE                                  # MIT 开源协议
├── .gitignore                               # Git 忽略规则
├── src/
│   └── main.m                               # 核心原生程序源码（CLI + flock + 公开 CoreGraphics + IOKit）
├── edid/
│   ├── generate_edid.py                     # 可复现的 EDID 转换与校验脚本
│   ├── ICND_8001D0_factory.edid.bin         # 出厂原始 256 字节 EDID
│   └── ICND_8001D0_b13pro_optimized.edid.bin# 预生成的优化版 256 字节 EDID（编译期自动嵌入）
└── build/                                   # 编译输出目录（git 忽略）
    ├── embedded_edid.h                      # 编译期由 xxd 自动生成的内嵌 EDID 头文件
    └── b13pro-ctl                           # 独立单文件 arm64 可执行程序
```

---

## EDID 复现与二次开发

- **从出厂 EDID 重新生成优化 EDID 并重新嵌入编译**：
  ```bash
  make edid
  make build
  ```
  [edid/generate_edid.py](edid/generate_edid.py) 会基于 `ICND_8001D0_factory.edid.bin` 确定性地生成并校验 256 字节的 `ICND_8001D0_b13pro_optimized.edid.bin`，随后 `make build` 会自动更新 `build/embedded_edid.h` 并编译进 `build/b13pro-ctl`。
- **清理编译产物**：
  ```bash
  make clean
  ```

---

## 与其他显示工具的关系

- **HiDPI / 像素点对点 / 8-bit RGB / 禁 HDR / 关 GPU 抖动**：本工具已完整涵盖，无需 BetterDisplay 或 Stillcolor。
- **前光亮度调节**：本工具不内置 DDC/CI 亮度控制。可直接使用墨水屏机身物理按键 / OSD 调光；如需通过 macOS 快捷键控制亮度，可搭配轻量开源工具（如 [MonitorControl](https://github.com/MonitorControl/MonitorControl)）。

---

## 常见问题

- **重新拔插线缆、重启或深度休眠唤醒后画面变糊？**
  虚拟 EDID 仅驻留在 macOS 运行时内存中，链路断开或系统重启后会被 DCP 重置为出厂 EDID。重新执行一次 `b13pro-ctl` 即可在数秒内恢复。
- **macOS 大版本升级后运行异常？**
  进入源码目录执行 `make clean && make install` 重新链接系统框架。
- **出现异常想立即恢复原状？**
  执行 `b13pro-ctl reset --restore-dither`，或直接拔插显示器线缆。

---

## 安全说明与免责声明

- 本工具所有 EDID 覆盖均为 **macOS 运行时内存级虚拟注入**，不会向显示器 EEPROM 写入任何数据。
- 分辨率枚举与切换完全基于公开 CoreGraphics API；虚拟 EDID 注入通过 `dlopen`/`dlsym` 运行时调用 Apple Silicon IOKit 私有符号（`IOAVService*`）。虽然在当前 Apple Silicon macOS 上实测稳定，但未来系统更新若变更私有接口可能需要相应适配。使用风险请自行评估。

---

## License

本项目基于 [MIT License](LICENSE) 开源。
