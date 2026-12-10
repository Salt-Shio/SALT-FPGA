# 串通 PS-PL Part 2 傳輸上板

## 上板 125 MHz 的時序、資源、實際時脈(2026-12-10)

### 條件

- 要回答什麼：`SaltBoard` 整個上板電路(block design 加播放器)在 125 MHz 的餘裕、資源，上板後 `pl_clk0` 實際是多少。
- 電路：頂層 `SaltBoardTop`，block design `salt_board`(PS、AXI GPIO、AXI BRAM Controller 加輸入 BRAM、AXI DMA，Vivado 自動接線放的 AXI Interconnect、SmartConnect、`proc_sys_reset`)，`EventPlayer` 的 `ADDR_WIDTH = 11`、`READ_LATENCY = 1`。
- 時脈：`pl_clk0` 要求 125 MHz，Vivado 算出 124.998749 MHz，時序約束由 PS 的 IP 產生。
- 版本：Vivado 2025.2，part `xck26-sfvc784-2LV-c`，board `kv260_som` 1.4。
- 跑法：`SaltBoard/scripts/create_project.tcl` 建專案，`build_bitstream.tcl` 合成、布局繞線(project mode，預設指令)。實際時脈是板子上 `load-salt-board.sh` 載入後讀 `/sys/devices/platform/axi/axi:clocking0/set_rate`。

### 結果

| 項目 | 值 |
|---|---|
| setup 餘裕 | +3.192 ns |
| hold 餘裕 | +0.011 ns |
| 最長路徑 | `ps_axi_periph` 裡 GPIO、DMA 那一路的寬度轉換 → PS 那一路的寬度轉換，11 級 LUT，4.386 ns |
| 上板讀回的 `pl_clk0` | 124,999,999 Hz |

| 模組 | LUT | FF | RAMB36 | RAMB18 | DSP |
|---|---|---|---|---|---|
| 全部 | 4,552 | 5,928 | 5 | 1 | 0 |
| `ps_axi_periph`(AXI Interconnect) | 2,534 | 2,952 | 0 | 0 | 0 |
| `dma` | 1,107 | 1,675 | 1 | 1 | 0 |
| `axi_smc`(SmartConnect) | 402 | 633 | 0 | 0 | 0 |
| `bram_ctrl` | 286 | 314 | 0 | 0 | 0 |
| `gpio` | 78 | 165 | 0 | 0 | 0 |
| `player`(`EventPlayer`) | 119 | 156 | 0 | 0 | 0 |

- 輸入 BRAM(64 位元 × 2048)是剩下的 4 顆 RAMB36，表上沒有另外列一行。

### 說明

- 最長路徑、hold 最緊的路徑都在 Vivado 自動接線放的 AXI Interconnect 裡，不在播放器。播放器單獨量的 8 ns 餘裕是 +4.744(串通 PS-PL Part 1 播放器 的 Record)。
- 資源大半是 AXI 的接線：AXI Interconnect 加 SmartConnect 佔 LUT 的 64%。播放器 119 LUT、156 FF，跟單獨合成時差不多。
- 實際時脈比 `.dtbo` 要求的 124,998,749 Hz 多 1,250 Hz(百萬分之 10)，原因沒查。比 125 MHz 慢一點點，每拍比 8 ns 長，時序只會更寬裕。$k = 125$ 只讓送出的時間跟真實時間差一點，不影響結果。
- 載入這個電路後風扇全速轉：風扇的 PWM 要經 PL 接到腳 `A12`，這個電路沒接。溫度不是原因，這一版不處理。
