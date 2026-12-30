# b13pro-ctl

![macOS Apple Silicon](https://img.shields.io/badge/macOS-Apple%20Silicon-000000?logo=apple&logoColor=white)
![Dependencies](https://img.shields.io/badge/dependencies-zero-2ea44f)
![License](https://img.shields.io/badge/license-MIT-blue)

**让 Bigme B13 Pro 墨水屏在 Apple Silicon Mac 上，真正呈现出 300 PPI 该有的锐利与静谧。**

Bigme B13 Pro 拥有一块素质相当不错的 13.3 英寸 `3200×2400` 墨水屏，但当你满怀期待地把它插上 M 系列 Mac 时，往往会发现字发虚、边缘带灰点、白底发灰，甚至能感到隐隐的微闪——哪怕在系统设置或第三方软件里选了 `1600×1200`，观感依然隔着一层纱。

`b13pro-ctl` 就是为了彻底解决这些糟心体验而写的**单文件原生命令行工具**。不用装常驻后台软件，也不用买付费授权，敲一行命令就能把屏幕拉回 1:1 点对点 2× HiDPI 的最佳状态。

---

## ✨ 效果一目了然

| 体验维度 | 直接插上 Mac（默认） | 运行 `b13pro-ctl` 之后 |
| :--- | :--- | :--- |
| **线缆物理信号** | 被锁在 `1920×1440 @ 60Hz`（经历二次 5:3 非整数缩放） | **`3200×2400 @ 60Hz`（1:1 物理像素点对点）** |
| **文字清晰度** | 边缘发虚、灰阶杂点明显 | **原生 `1600×1200 (2× HiDPI)`，约 300 PPI 矢量锐利** |
| **色彩与底色** | 虚标 `10-bit / YCbCr / HDR10`，白底发灰 | **纯净 `8-bit RGB Full`，去除伪 HDR，对比度更干脆** |
| **画面稳定性** | Apple GPU 默认开启时间抖动，墨水屏持续微闪 | **定向关闭 GPU 时间抖动，画面静谧、残影更轻** |
| **其他显示器** | — | **零干扰**（仅识别 `ICND 8001D0`，未接屏时静默退出） |

> [!TIP]
> **完全安全可逆，放心折腾**：所有 EDID 覆盖仅在 macOS 运行时内存中生效，**绝不刷写显示器固件**。任何时候运行 `b13pro-ctl reset` 或拔插一下线缆，屏幕都会立刻回到出厂状态。

---

## ⚡️ 30 秒上手

**环境准备**：Apple Silicon Mac（M1 / M2 / M3 / M4，macOS 12+）、Bigme B13 Pro（`ICND 8001D0`），以及 Xcode Command Line Tools（如未安装可运行 `xcode-select --install`）。

### 克隆、编译并安装

```bash
git clone https://github.com/oyasmi/b13pro-ctl.git
cd b13pro-ctl
make install
```

默认会编译出单个 arm64 二进制并安装到 `~/.local/bin/b13pro-ctl`（请确保 `~/.local/bin` 在你的 `$PATH` 中；如果想装到 `/usr/local/bin`，执行 `make install PREFIX=/usr/local` 即可）。

如果只是想先试一下效果、不想安装：

```bash
make && ./build/b13pro-ctl
```

> 优化后的 256 字节 EDID 在编译阶段已经直接嵌入二进制内部，没有任何外部配置文件依赖——哪怕把 `b13pro-ctl` 单独拷到别的目录也能照常运行。

---

## 📖 日常怎么用？

平时用得最多的就这三条命令：

```bash
# 1. 一键应用全部优化（重复执行安全幂等，已是最佳状态时零闪屏秒退）
b13pro-ctl

# 2. 看看当前屏幕是不是已经跑在最佳状态
b13pro-ctl status

# 3. 想随时恢复出厂状态
b13pro-ctl reset
```

### 更多实用命令

```bash
# 切换不同的显示模式（物理输出始终保持 3200x2400 @ 60Hz，默认 1600x1200@2x）
b13pro-ctl --mode 3200x2400@1x    # 或 --mode native
b13pro-ctl --mode 800x600@2x      # 或 --mode large
b13pro-ctl --mode 1280x960@2x     # 或 --mode macbook
b13pro-ctl --mode 1440x1080@2x    # 或 --mode medium
b13pro-ctl --mode 1920x1440@2x    # 或 --mode wide

# 列出全部 6 种内置模式及当前 macOS 实机暴露的可用模式（支持 --json）
b13pro-ctl modes
b13pro-ctl modes --json

# 强制重新注入优化 EDID（跳过幂等快速路径）
b13pro-ctl apply --force

# 使用你自己的 128/256 字节 EDID 文件（注入前会自动做 VESA 校验）
b13pro-ctl apply --edid /path/to/custom.edid.bin

# 仅探测屏幕是否已连接（已连接返回 0，未连接返回 1，方便写脚本）
b13pro-ctl detect

# 以 JSON 格式输出状态（方便接入 SwiftBar / Raycast / Shortcuts）
b13pro-ctl status --json

# 还原出厂 EDID 的同时，顺便把 GPU 时间抖动重新打开
b13pro-ctl reset --restore-dither

# 单独开关目标墨水屏的 GPU 时间抖动
b13pro-ctl dither off
b13pro-ctl dither on

# 延迟几秒再执行（如需要配合唤醒脚本）
b13pro-ctl --wait 3 apply

# 查看版本与完整帮助
b13pro-ctl --version
b13pro-ctl --help
```

### 支持的 6 种显示模式（`--mode`）

所有模式均将 DisplayPort 物理信号锁定在 **`3200×2400 @ 60Hz`**（杜绝显示器主板二次非整数插值），支持用分辨率或别名指定；不传 `--mode` 时默认使用已验证最佳的 `1600x1200@2x`：

| 模式 (`--mode`) | 别名 | 帧缓冲像素 | 像素映射类型 | 特点与适用场景 |
| :--- | :--- | :--- | :--- | :--- |
| **`1600x1200@2x`** | `default` | `3200×2400` | **点对点 1:1** | **默认推荐**：约 300 PPI 2× HiDPI，锐利度与字号最均衡 |
| **`3200x2400@1x`** | `native` | `3200×2400` | **点对点 1:1** | 原生 1:1 无缩放，适合看大图纸、全页 PDF 或超高信息密度 |
| **`800x600@2x`** | `large` | `1600×1200` | **整数倍 2:1** | 超大字 HiDPI，1 逻辑点对应 `4×4` 物理像素，适合大字阅读 |
| **`1280x960@2x`** | `macbook` | `2560×1920` | 单次 DCP 缩放 | 字号最接近 13 寸 MacBook 默认舒适度 |
| **`1440x1080@2x`** | `medium` | `2880×2160` | 单次 DCP 缩放 | 字号介于 `1280×960` 与 `1600×1200` 之间 |
| **`1920x1440@2x`** | `wide` | `3840×2880` | 单次 DCP 缩放 | 超采样下采样至 `3200×2400`，提供更大工作空间 |

> 提示：已处于优化 EDID 状态时，在不同 `--mode` 之间切换会自动走快速路径，无需重新注入 EDID，不到 1 秒即可平滑切换。具体可用档位取决于当前 macOS 暴露的模式列表，可先运行 `b13pro-ctl modes` 查看实机支持情况。

### 正常生效后的状态长什么样？

运行 `b13pro-ctl status`，看到最后一行 `optimal=yes` 就说明全部生效了：

```text
status=online
display=ICND 8001D0 (DisplayID=2, ModeID=12)
native_timing=3200x2400
active_signal=3200x2400 (DPTimingModeId=41)
logical_mode=1600x1200 (pixel=3200x2400, scale=2.0x, 60.00Hz)
pixel_mapping=pixel-perfect 1:1
pixel_perfect=yes
physical_size=27x20cm
hdr_pq=false
gpu_dither=false
optimal=yes
```

<details>
<summary>查看 <code>b13pro-ctl status --json</code> 输出示例</summary>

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
  "pixel_mapping": "pixel-perfect 1:1",
  "pixel_perfect": true,
  "status": "online"
}
```

</details>

---

## 🔍 幕后原理：这块屏原本为什么会糊？

如果你好奇它背后的来龙去脉，我们在分析出厂 256 字节 EDID 和 Apple Silicon `IOMobileFramebufferShim` 状态后，揪出了三个藏得很深的“元凶”：

1. **出厂 EDID 把首选分辨率写错了**：面板真实物理分辨率是 `3200×2400 @ 60Hz`，但出厂 EDID 却把 `1920×1440 @ 60Hz` 放在了 `DTD[0]`（Preferred Timing），把 `3200×2400` 排到了第 3 位；同时把 13.3 英寸屏幕误报成了 29.5 英寸（`60×45 cm`），还顺带虚标了 `415 nits HDR10/PQ`、`BT.2020`、`10-bit` 和 `YCbCr`。
2. **Apple Silicon DCP 导致的“二次非整数缩放”**：M 系列芯片的显示协处理器（DCP）认准 `DTD[0]` 作为原生线缆信号。结果就算系统里选了 `1600×1200`，画面实际经历了两次折腾：
   ```text
   macOS 渲染 3200×2400 帧缓冲
     ──▶ Apple DCP 按 5:3 非整数下采样成 1920×1440 走线缆发送
     ──▶ 墨水屏主板再按 3:5 非整数放大回 3200×2400 面板
   ```
   两次非整数插值叠加在 16 级灰阶的墨水屏上，文字边缘自然就发虚、起灰边了。
3. **藏在切换里的硬件 HPD 重连陷阱**：一旦 `ICND 8001D0` 的输入信号从 `1920×1440` 切到 `3200×2400`，显示器主板会在约 2~2.5 秒后主动拉低 HPD 脚重启链路约 5 秒。如果直接注入虚拟 EDID，随后的掉线会让 Apple DCP 立刻把刚注入的 EDID 清空，画面弹回 `1920×1440`。

<details>
<summary>展开查看 6 项底层优化的完整技术细节</summary>

| 优化项 | 具体做法 | 带来的改善 |
| :--- | :--- | :--- |
| **1. 原生时序重排（`DTD[0] ↔ DTD[2]`）** | 完整保留原厂 `3200×2400 @ 60Hz` 精确时序（Pixel Clock `497.75 MHz`，Total `3360×2469`），将其移至 `DTD[0]`。 | 线缆物理信号稳定锁死在 `3200×2400 @ 60Hz`，实现 1:1 像素对齐。 |
| **2. 修正物理尺寸（13.3" 4:3）** | 将 EDID 物理尺寸从 `60×45 cm` 改为 `27×20 cm`（DTD 内为 `270×203 mm`）。 | macOS 正确识别约 **300 PPI** Retina 密度，原生开启 `1600×1200 (2× HiDPI)`。 |
| **3. 8-bit RGB Full 信号** | Block 0 Byte 20 从 `10-bit (0xb5)` 改为 `8-bit (0xa5)`，并在 CTA-861 Block 1 清除 `YCbCr 4:4:4 / 4:2:2` 位（`0xf1 → 0xc1`）。 | 降低 25% 链路带宽（`14.93 → 11.95 Gbps`），杜绝色度抽样导致的文字彩边与发糊。 |
| **4. 剥离伪 HDR10/PQ 与 BT.2020** | 移除 CTA-861 中虚标的 `HDR Static Metadata (ext=6)` 与 `BT.2020 Colorimetry (ext=5)`。 | 防止 macOS 误开 HDR/EDR 色调映射导致白底发灰、对比度下降。 |
| **5. 关闭 GPU 时间抖动** | 通过 IOKit 向目标 `IOMobileFramebufferShim` 写入 `enableDither = false`。 | 消除 Apple Silicon 默认时间抖动在墨水屏上引发的持续微闪与残影加重。 |
| **6. 两步法绕过 HPD 掉线** | 先用公开 CoreGraphics API 切到 `3200×2400 (1×)` 等显示器完成 HPD 重连稳定，再调用 `IOAVServiceSetVirtualEDIDMode` 注入优化 EDID 并切到 `1600×1200 (2× HiDPI)`。 | 注入瞬间物理时序保持不变，不再触发 HPD 掉线，虚拟 EDID 一次稳稳生效。 |

</details>

---

## 🧩 和其他工具的关系

- **BetterDisplay / Stillcolor**：HiDPI 点对点、8-bit RGB、禁 HDR 和关闭 GPU 抖动这些事 `b13pro-ctl` 已经全部包圆，不用再单独开常驻工具。
- **调节前光亮度**：本工具没有内置 DDC/CI 亮度调节。平时直接按显示器机身上的物理按键最省心；如果你习惯用 Mac 键盘快捷键调外接屏亮度，搭配轻量的开源工具 [MonitorControl](https://github.com/MonitorControl/MonitorControl) 即可。

---

## 🛠️ 项目结构与二次开发

```text
b13pro-ctl/
├── Makefile                                  # 编译（自动嵌入 EDID）、重新生成 EDID、安装/卸载
├── src/main.m                                # 单文件核心源码（CLI + flock 并发锁 + CoreGraphics + IOKit）
├── edid/
│   ├── generate_edid.py                      # 从出厂 EDID 确定性生成并校验优化 EDID
│   ├── ICND_8001D0_factory.edid.bin          # 出厂原始 256 字节 EDID
│   └── ICND_8001D0_b13pro_optimized.edid.bin # 优化版 256 字节 EDID（编译期自动嵌入二进制）
└── build/                                    # 本地编译输出（git 忽略）
```

常用构建命令：

```bash
make edid       # 从出厂 EDID 重新生成并校验优化 EDID（需要 python3）
make build      # 重新嵌入 EDID 并编译 build/b13pro-ctl
make clean      # 清理本地编译产物
make uninstall  # 卸载已安装的 b13pro-ctl
```

---

## 💬 常见问题

- **重新拔插线缆、重启电脑或深度休眠唤醒后，画面又变糊了？**
  因为虚拟 EDID 只存在内存里，断开连接或重启后会被系统重置回出厂 EDID。再敲一次 `b13pro-ctl` 几秒钟就能满血复活。
- **升级 macOS 大版本后跑不起来了？**
  回到源码目录重新编译安装一次：`make clean && make install`。
- **想立刻恢复原样，连抖动设置一起还原？**
  运行 `b13pro-ctl reset --restore-dither`，或者直接拔插一下数据线。

---

## 🙏 写在最后

关于底层接口也坦诚说明一下：分辨率枚举和切换完全使用 macOS 公开的 `CoreGraphics` API；只有内存级虚拟 EDID 注入这一步，通过 `dlopen`/`dlsym` 运行时调用了 Apple Silicon IOKit 的私有符号 `IOAVService*`。目前在 Apple Silicon macOS 上实测非常稳定，如果未来系统大版本更新改变了接口，也欢迎第一时间反馈，我们一起跟进适配。

如果你也在用 Bigme B13 Pro 搭配 Mac，希望这个小工具能让你的眼睛舒服一点。用得顺手的话欢迎点个 Star，也随时欢迎在 [Issues](https://github.com/oyasmi/b13pro-ctl/issues) 里分享你的 macOS 版本、观感体验或改进建议！

---

基于 [MIT License](LICENSE) 开源。
