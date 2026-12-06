# SaltFC Part 9 膜電位輸出

## SaltFC 開膜電位輸出 4.8 ns(2026-11-07)

### 條件

- 要回答什麼：加了膜電位輸出跟輸出暫存器之後，SaltFC 單層 4.8 ns 還過不過、輸出暫存器多少。
- 電路：訓練端輸出層形狀(1296 → 10、$n_{col}=4$)，`SPIKE_OUTPUT = 0`、`MEMBRANE_OUTPUT = 1`，$R=2,C=2$ 重疊，繞回、飽和兩版。
- 跑法：out-of-context，4.8 ns 布局繞線，乘法 DSP 套 `DONT_TOUCH`。腳本在 session 暫存目錄，沒進 repo。

### 結果

| 版本 | WNS | 最長路徑 | 進輸出暫存器最緊 | LUT(合成後) | FF(合成後) | BRAM | DSP |
|---|---|---|---|---|---|---|---|
| 繞回 | +0.760 | `pipe_time` → 衰減乘法 DSP | +3.463(DSP → `membrane_values`) | 256 | 252 | 4.5 | 4 |
| 飽和 | +0.622 | `pipe_time` → 衰減乘法 DSP | +2.580 | 276 | 240 | 4.5 | 4 |

### 說明

- LUT 是合成後 LUT 單元的個數。
    - `report_utilization` 的 CLB LUTs(兩個 LUT 可以共用一個實體 LUT)是 223、227。
- 輸出暫存器繞回 75 個 FF、飽和 63 個：$n_{col}\cdot w+\lceil\log_2 n_{out}\rceil+16+1$ 是 77、65，$n_{col}=4$ 時 $y\cdot n_{col}$ 低 2 位一定是 0，修剪掉 2 個。
- 輸出暫存器不在最長路徑上，最長路徑跟 SaltFC Part 8 pipeline 整合 繞回版同一類($t$、$t_{last}$ → 衰減乘法)。
- `MEMBRANE_OUTPUT = 0` 那兩次沒有比較價值：
    - spike 也關，整層沒有輸出，合成把電路修剪到剩 31 個 LUT、0 BRAM。
    - 所以加膜電位輸出之前這一層的 FF(約 177 = 252 − 75)是推算的。

## `FCMembraneRegister` 單獨合成(2026-11-07)

### 條件

- 電路：`FCMembraneRegister`，$n_{out}=10$、$n_{col}=4$，$w=14$、11。
- 跑法：out-of-context 合成。

### 結果

| $w$ | FF | LUT |
|---|---|---|
| 14 | 157 | 4 |
| 11 | 127 | — |

### 說明

- FF 就是 $n_{out}\cdot w+16+1$(每顆一格、`update_time`、`update_done`)。
