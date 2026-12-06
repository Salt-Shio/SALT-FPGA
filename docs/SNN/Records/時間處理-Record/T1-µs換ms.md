# 時間處理 T1 µs 換 ms

## 單獨量 4.8 ns(2026-11-16)

### 條件

- 要回答什麼：正式的 `MicrosecondToMillisecond`(加 payload)4.8 ns 的餘裕、資源。
- 電路：`MicrosecondToMillisecond`，`TIME_WIDTH = 16`、`PRODUCT_STAGES = 3`，`PAYLOAD_WIDTH` 1、23。
- 跑法：
    - 流程同 `synth_common.tcl`(out-of-context、埠延遲 0、DSP 設 `DONT_TOUCH`、預設指令)，布局後。
    - scratchpad 量完已刪。

### 結果

| `PAYLOAD_WIDTH` | 4.8 ns 餘裕 | LUT | 其中 SRL | FF | DSP |
|---|---|---|---|---|---|
| 1 | +2.847 | 2 | 1 | 6 | 4 |
| 23 | +2.847 | 16 | 15 | 50 | 4 |

### 說明

- 乘法、時序跟 11-15 沒有 payload 的量測相同(DSP 4 顆、+2.847，最長路徑在 DSP 內)。
- payload 每個位元 4 級：中間兩級 Vivado 做成 SRL16E(LUT 當移位暫存器)，頭尾兩級是 FF，所以 23 位元是 23 個 SRL(放在 15 個 LUT)加 46 個 FF，不是 4 × 23 個 FF。
- 單獨量、各跑一次。
    - 接進轉接模組、整條網路後餘裕會變小。
