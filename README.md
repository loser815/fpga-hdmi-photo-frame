# 基于安路 FPGA 的自适应 HDMI 数码相框

> 一颗 EG4S20、一张 SD 卡、三个按键，插电即播 —— 任意分辨率 BMP 自动缩放上屏，并实时合成环境音。

本项目在安路科技 **EG4S20BG256**（HX4S20C 开发板）上实现了完整的 HDMI 多媒体播放终端：从 SD 卡读取 BMP 图像，
在 FPGA 内部完成扇区扫描与文件头解析、任意分辨率到 640×480 的定点双线性缩放、SDRAM 双缓冲、HDMI 1.3 时序与
TMDS 编码，同时实时合成 48 kHz 环境音并嵌入 HDMI 数据岛输出。全程无操作系统、无上位机，程序固化于片上 SPI Flash，
上电 3 秒内自动开始播放。

![Tool](https://img.shields.io/badge/Tool-Tang%20Dynasty%206.2-blue)
![Language](https://img.shields.io/badge/Language-Verilog%20HDL-orange)
![Device](https://img.shields.io/badge/Device-EG4S20BG256-green)
![License](https://img.shields.io/badge/License-MIT-lightgrey)

---

## 功能特性

- **任意分辨率自适应**：支持 16×16 ~ 2048×1024 的 24 位非压缩 BMP，按 `min(640/W, 480/H)` 等比缩放并居中留边，画面不变形；
- **定点双线性插值**：水平、垂直两级行缓存，16.16 增量权重，单像素 4 次乘加，无除法器、无浮点；
- **SDRAM 双缓冲**：BUF0/BUF1 乒乓写入，帧边界整体切换，按键切图不撕裂、不闪烁；
- **HDMI 1.3 输出**：640×480@60 Hz、24 bit RGB，TMDS 8b/10b 四通道差分；
- **OSD 信息叠加**：画面左上角显示「序号/总张数」与源图分辨率；
- **实时环境音**：相位累加器 + 正弦查找表 + 一阶滤波合成风铃、水滴等 5 段音色，按图片索引切换，经 ACR 计算后嵌入 HDMI 输出；
- **按键交互**：三路按键消抖（20 ms），上一张 / 下一张 / 自动轮播（3 s）；
- **超时容错**：加载 4 s 未完成只放弃当前帧并保留画面，随后重新初始化 SD 卡，不黑屏、不跳回第一张；
- **掉电固化**：配置写入 4 MB SPI Flash，脱机自启动。

## 性能指标（实测）

| 项目 | 指标 | 实测结果 |
|---|---|---|
| 目标器件 | 安路 EG4S20BG256 | 19600 LUT / 64×9 Kb BRAM / 29 DSP |
| 资源占用 | LUT ≤ 60% | LUT **7601（38.78%）**，BRAM **32（50%）**，DSP **21（72.41%）** |
| 输出分辨率 | 640×480@60 Hz | 640×480@60 Hz |
| 输入分辨率 | 16×16 ~ 2048×1024 | 5 种尺寸样图全部正常 |
| 加载时间 | ≤ 3 s | 640×480 约 0.6 s；1280×960 约 2.4 s |
| 上电启动 | ≤ 5 s | 约 3.0 s |
| 系统时钟 | 100 MHz | 主时钟域满足时序 |
| 配置文件 | — | 629 624 字节（615 KB） |

> 时序补充：SD 卡时钟域（`sd_card_clk`）仍有约 −0.77 ns 的建立时间负裕量（65 个端点），板级实测功能稳定。

---

## 效果展示

![整机实物](docs/images/board.jpg)

*开发板 + HDMI 显示器，上电自动播放；屏幕左上角为 OSD 信息条*

---

## 系统架构

![系统整体框图](docs/images/system_block.png)

```
                      ┌──────────────────────── FPGA (EG4S20BG256) ─────────────────────────┐
  SD 卡 ──SPI──► SPI 主控 ──► BMP 头解析 ──► 双线性缩放 ──► 帧写 FIFO ──► SDRAM 控制器 ──┐
    │              12.5MHz        宽高/位深    两行缓存 16.16                         │  │
    │                                                                               ▼  │
    │                                                          帧读 FIFO ◄── SDRAM(BUF0/BUF1)
    │                                                               │              │
    │                                            HDMI 时序产生 ◄─────┘              │
    │                                                  │                           │
    │                                                  ▼                           │
    │                                    OSD 叠加 ◄── 序号/分辨率                  │
    │                                                  │                           │
    │                                                  ▼                           ▼
    └───────────────────────────────────────────►  TMDS 编码 ──► HDMI 显示器      音频输出
                                                       ▲
   按键 KEY1~3 ──► 按键消抖 ──► 上一张/下一张/自动轮播      │
   音频合成（48kHz，按图片索引）──► I2S ──► ACR ────────────┘

   SPI Flash 4MB ──配置──► FPGA（上电加载）
```

### 数据流

1. **扫描**：上电后 `sd_card_top` 初始化 SD 卡，配置逻辑扫描扇区 0~131071，识别 BMP 文件头，最多记录 7 张图片的起始扇区；
2. **加载**：按图片序号读取扇区 → `bmp_read` 解析文件头并计算源行地址 → `scaler_2line_v2` 水平/垂直两级双线性缩放 → 写 SDRAM 帧缓冲；
3. **显示**：写满一帧后提交序号、宽高与缓冲索引，`video_timing_data` 生成 640×480 时序，经 OSD 叠加与 TMDS 编码输出；
4. **交互**：按键消抖产生单周期事件，切换当前缓冲；自动轮播每 3 s 触发一次；
5. **音频**：`hdmi_audio_ambient_i2s_64fs` 按图片索引选择音色，I2S 输出后由 `I2S_receiver` 还原，`audio_arc_calculate` 计算 ACR（N/CTS）并嵌入 HDMI 数据岛。

## 模块说明

| 文件 | 作用 | 关键输入 | 关键输出 |
|---|---|---|---|
| `top_tf_hdmi_audio.v` | 顶层：时钟、复位、互连与状态控制 | 引脚信号 | 各模块端口 |
| `SD/sd_card_bmp.v` | 扇区扫描 + BMP 解析 + 按行抽取 + 状态机 | 按键命令、行请求 | 像素数据、行有效、序号、宽高 |
| `SD/sd_card_top.v` | SD 命令层 + 扇区读写 + SPI 物理层 | 启动/扇区地址 | 扇区数据、有效标志 |
| `bmp_read.v` | BMP 文件头解析、源行反算、像素抽取 | 扇区字节流 | 源像素、位深、偏移 |
| `scaler_2line_v2.v` | 两级行缓存双线性缩放 | 源像素、源宽高 | 640×480 RGB |
| `bilinear_core.v` | 单级双线性插值单元 | 两行两列像素、权重 | 插值像素 |
| `frame_read_write.v` | 双缓冲读写调度 | 写/读请求 | 帧完成、缓冲索引 |
| `sdram.v` | SDRAM 控制器（含 `sdr_as_ram` / `sdr_init_ref`） | 写/读命令 | 数据、初始化完成 |
| `video_timing_data.v` | 640×480@60 Hz 时序产生 | 时钟 | DE/HS/VS、坐标 |
| `osd_overlay.v` | 左上角黑底白字信息条（8×8 字模 2 倍放大） | 序号、宽高、DE | OSD RGB |
| `hdmi1.4b_transmitter_core/` | TMDS 8b/10b 编码与差分发送（厂商加密 IP） | 像素、同步 | 四对 TMDS |
| `hdmi_audio_ambient_i2s_64fs.v` | 5 段环境音合成 | 图片索引、时钟 | I2S |
| `I2S_receiver.v` / `audio_arc_calculate.v` | I2S 还原 / ACR 计算 | I2S、音频有效 | 音频数据、ACR N/CTS |
| `key_remove_shakes.v` | 三路按键 20 ms 消抖 | 按键 | 单周期事件 |

![RTL 层次](docs/images/rtl_hierarchy.png)

顶层控制状态机（由标志位实现）：

![控制状态机](docs/images/control_fsm.png)

```
上电复位 → SD 初始化 → 扫描扇区识别 BMP（最多 7 张）
        → 加载第 N 张（读扇区 → 解析 → 缩放 → 写 SDRAM）
        → 等待帧写完成 → 切换缓冲 → 提交序号/宽高 → 显示（绿幕 0.9 s）
        → 等待按键 / 3 s 轮播 → 加载下一张（N±1）
异常分支：加载 4 s 超时 / 帧写未回报 → 放弃当前帧、保留画面 → 重新初始化 SD → 重新扫描
```

## 目录结构

```
FPGA数码相框_作品代码/
├── 01_RTL源码/                    所有 Verilog 源码（含子目录）
│   ├── top_tf_hdmi_audio.v            顶层
│   ├── SD/                            SD 卡读取、BMP 解析、按键、视频时序
│   ├── scaler_2line_v2.v              双线性缩放
│   ├── hdmi_audio_ambient_i2s_64fs.v  环境音合成
│   ├── osd_overlay.v                  OSD 叠加
│   ├── hdmi1.4b_transmitter_core/     HDMI 发送核（厂商加密 IP）
│   └── include/ IP/ rom/ test/        其他 IP 与测试激励
├── 02_约束与引脚/                 pin.adc、timing.sdc、edid_debug.cwc
├── 03_IP核/                       PLL 等 IP 描述文件
├── 04_TD工程文件/                 Tang Dynasty 工程与编译选项
├── 05_定点模型/                   Python 位精确定点模型（验证缩放权重与音频电平）
└── 06_码流/
    ├── final_av25_norevert.bit        ASCII 码流（JTAG 下载 SRAM 调试）
    └── final_av25_norevert.bin        二进制 Flash 镜像（固化用）
```

> 已剔除编译中间文件（`*.db`、`phy_run/`、`*.log`）、历史备份（`*.bak*`）与未使用的音频素材，保证工程干净可复现。

## 编译方法（Tang Dynasty 6.2）

1. 新建工程，器件选择 **EG4S20BG256**；
2. 添加 `01_RTL源码/` 下所有 `.v` 文件（含子目录，`hdmi1.4b_transmitter_core/*.enc.v` 为厂商加密 IP，直接加入）；
3. 指定顶层模块 `top_tf_hdmi_audio`；
4. 添加 `03_IP核/pll.ipc`（若提示重新生成，按默认参数，输入 50 MHz）；
5. 添加约束 `02_约束与引脚/pin.adc`、`timing.sdc`；
6. 综合 → 布局布线 → 生成码流。

正常编译后资源占用约为 LUT 7.5 k（38.78%）、BRAM 32/64（50%）、DSP 21/29（72.41%），主时钟 100 MHz 满足时序。

## 固化与运行

| 文件 | 用途 | 烧写方式 |
|---|---|---|
| `final_av25_norevert.bit` | SRAM 在线调试（掉电丢失） | BitWriter → `download -bit <file>` |
| `final_av25_norevert.bin` | SPI Flash 固化（上电自启动） | BitWriter → `PROGRAM_SPIBIN` / `PROGRAM_FLASH` |

> ⚠️ Flash 启动只识别二进制 `.bin` 镜像。直接烧 ASCII 的 `.bit` 会出现「烧写成功但上电黑屏」。可用 `bw_commands_prompt.exe bit_to_bin -bit <file.bit>` 转换。

**运行现象**：插入含 BMP 的 SD 卡 → 上电 → 约 3 s 后出现第一张图片并输出环境音 → KEY1 下一张 / KEY2 上一张 / KEY3 自动轮播。

## 引脚分配（摘要）

| 功能 | 引脚 |
|---|---|
| KEY1 / KEY2 / KEY3 | B2 / B1 / C1（低有效，板上 10 kΩ 上拉） |
| SD CS / MOSI / MISO / SCK | A12 / A13 / A14 / B14（SPI 模式 12.5 MHz） |
| HDMI TMDS P | C3 / G5 / F1 / E1 |
| HDMI TMDS N | K1 / F5 / E3 / B3（板上环回，LVDS33） |
| 系统时钟 | 50 MHz 有源晶振 → 片内 PLL（100 / 25.175 / 12.288 MHz） |

完整约束见 `02_约束与引脚/pin.adc`。

## 设计要点与创新

1. **两行缓存按需取行**：只缓存当前显示行所需的两行源像素（约 12 个 BRAM），无需整帧缓存，帧缓存交给板上 SDRAM，使 2048×1024 输入在 64 块 BRAM 的器件上可行；
2. **增量式定点权重**：16.16 累加器进位直接产生整数与小数权重，省去除法器与浮点单元，DSP 21/29；
3. **等比缩放 + 居中留边**：`min(640/W, 480/H)` 统一因子，16×16 ~ 2048×1024 共用同一通路，长宽比不一致时只留边不拉伸；
4. **SDRAM 双缓冲 + 帧边界切换**：写入与显示指向不同缓冲，按键切图不撕裂；
5. **4 s 超时容错**：加载失败只放弃当前帧并保留画面，随后重新初始化 SD 卡继续工作；
6. **内部实时音频合成**：不播放音频文件，纯整数运算合成环境音并嵌入 HDMI，不占 SD 卡带宽。

## 已知限制

- 输出分辨率固定 640×480@60 Hz，未支持 720p/1080p；
- 图像源为 BMP 24 位非压缩格式，未实现 JPEG/PNG 解码；
- 不依赖 FAT 文件系统，图片需放在 SD 卡起始扇区区段（扫描 0~131071 扇区识别 BMP 头）；
- OSD 当前只有数字与符号字模，尚未叠加图形 Logo 图层；
- 时序报告中 SD 卡时钟域存在约 −0.77 ns 的负裕量，实测功能稳定，尚未优化。

## 许可

代码用于学习与竞赛展示。其中 `hdmi1.4b_transmitter_core`、`include/sdr_*.enc.v` 等为安路科技随开发板提供的**加密 IP**，
版权归原厂所有，请勿单独再分发或用于商业产品；其余自研 Verilog 代码采用 MIT License。

## 致谢

感谢安路科技提供的 Tang Dynasty 工具链与 HX4S20C 开发板，以及课程指导教师的支持。
