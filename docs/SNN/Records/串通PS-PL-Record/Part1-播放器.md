# 串通 PS-PL Part 1 播放器

## 單獨量 8 ns(2026-12-10)

### 條件

- 要回答什麼：`EventPlayer` 在上板時脈 125 MHz 的餘裕、資源。
- 電路：`board/EventPlayer`，`ADDR_WIDTH = 11`，`READ_LATENCY` 1、2。輸入 BRAM 在模組外面(block design 的 Block Memory Generator)，不算在內。
- 跑法：`scripts/board/synth_event_player.tcl <READ_LATENCY> 8`，流程同 `synth_common.tcl`(out-of-context、埠延遲 0、預設指令)，沒有乘法 DSP，不讀 DSP 約束。

### 結果

| `READ_LATENCY` | 8 ns 餘裕 | 最長路徑 | 邏輯級數 | LUT(合成後) | FF(合成後) | CARRY8 | BRAM | DSP |
|---|---|---|---|---|---|---|---|---|
| 1 | +4.744 | 輸出暫存器的 $t_i$ → `play_step` 的開關 | 9(CARRY8 5) | 134 | 156 | 13 | 0 | 0 |
| 2 | +4.525 | 同上 | 10(CARRY8 6) | 134 | 157 | 13 | 0 | 0 |

### 說明

- 最長路徑：$t_i - t_0$(34 位元減法)→ 跟 $u$ 比 → `out_valid` → 這拍收不收 → 換不換下一筆 → `play_step`。減法、比較各是一串 CARRY8。
- 8 ns 用不到一半(3.1~3.3 ns)，之後拉到 200 MHz(4.8 ns)時這條也還有餘裕。
- `READ_LATENCY = 2` 多 1 個 FF(多一級等讀出的旗標)。
- 單獨量、各跑一次。接進 block design 後周圍多了 GPIO、DMA，餘裕會變小。
