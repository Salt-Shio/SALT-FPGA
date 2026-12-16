# SaltFC Part 2 介面

狀態：部分規則被後面的 Part 改過

## 範圍

- 定 `SaltFC` 頂層的 parameter、port。
    - 本體是空的，行為在後面的 Part。

## 決策與理由

- 跟 SaltConv 同義的 parameter 同名沿用(命名規則見 SaltConv Part 0 介面)。
    - FC 新增 `IN_NEURONS`($n_{in}$)、`OUT_NEURONS`($n_{out}$)、`NEURONS_PER_ROW`($n_{col}$)、`SPIKE_OUTPUT`、`MEMBRANE_OUTPUT`。
- FC 的輸入是攤平編號 $(\text{src},t)$，不是 conv 的分欄位座標：
    - 直接拿 $\text{src}$ 當權重矩陣的欄索引，層內不再換算。
    - conv 接 FC 的換算在層外(SaltFC Part 10 conv 轉 FC 轉接)。
- 輸入 port 叫 `in_neuron`(行尾註解標 $\text{src}$)，不叫 `in_src`：FC 接 FC 時上一層的 `out_neuron` 直接接同名的 `in_neuron`，跟 conv 接 conv 的同名規則一樣。
- $\text{src}$ 位寬是 `localparam`，由 $n_{in}$ 推出，不另開 parameter：
    - $\text{src}$ 一定落在 $0\sim n_{in}-1$。
    - conv 的 `X_WIDTH` 開成 parameter 是因為輸入座標位寬由上游決定，FC 沒有這個情況。
- 兩個輸出各自一個開關(spike 輸出、膜電位輸出)：開關關掉時 port 還在(SystemVerilog 不能照 parameter 拿掉 port)，`valid` 固定 0，合成時修剪。
- 膜電位輸出不握手，只有 valid(SaltFC Part 9 膜電位輸出 改，原本有 `membrane_ready`)。
    - 理由見那份 spec。

## 實作規則

- 檔案：
    - `SaltNET/SaltNET.srcs/sources_1/new/fc/SaltFC.sv`。
    - 完整宣告看這個檔。
- parameter：

| 組 | parameter |
|---|---|
| 維度 | `IN_NEURONS`($n_{in}$)、`OUT_NEURONS`($n_{out}$)、`NEURONS_PER_ROW`($n_{col}$) |
| 時間與資料 | `TIME_WIDTH`、`WEIGHT_WIDTH`、`MEMBRANE_INT_WIDTH`、`MEMBRANE_FRAC_WIDTH`、`DECAY_FRAC_WIDTH`、`DECAY_TABLE_DEPTH` |
| 量化行為 | `ROUND`、`SATURATE`、`SHARED_THRESHOLD`(SaltFC Part 8 pipeline 整合 加) |
| 兩個輸出的開關 | `SPIKE_OUTPUT`、`MEMBRANE_OUTPUT` |
| 資料檔 | `WEIGHT_FILE`、`THRESHOLD_FILE`、`DECAY_FILE` |
| 輸入 FIFO | `FIFO_DEPTH` |
| 管線 | `READ_LATENCY`、`COMPUTE_LATENCY`、`OVERLAP`(SaltFC Part 8 pipeline 整合 加) |
| 時間戳記繞回 | `STALE_CLEAR`(時間處理 T4 FC 過期標記 加) |

- localparam：`MEMBRANE_WIDTH`($w$)、`ROW_COUNT`($n_{row}=\lceil n_{out}/n_{col}\rceil$)、`IN_NEURON_WIDTH`、`OUT_NEURON_WIDTH`(數量大於 1 取 $\lceil\log_2\rceil$，否則 1)。
- port：

| 組 | port |
|---|---|
| 時脈、reset | `clk`、`rst_n` |
| 「現在」 | `current_time`(時間處理 T2 現在 加) |
| 輸入事件 $(\text{src},t)$ | `in_valid`、`in_ready`、`in_neuron`、`in_time` |
| spike 輸出 $(i,t)$ | `out_valid`、`out_ready`、`out_neuron`($i=y\cdot n_{col}+x$)、`out_time` |
| 膜電位輸出 | `membrane_valid`、`membrane_row_base`($y\cdot n_{col}$)、`membrane_values`($n_{col}\cdot w$)、`membrane_time` |
| 空了 | `idle`(串通 PS-PL Part 3 空了port 加) |

## 驗證

- 本體是空的，只確認能 elaborate、port 位寬對：non-project `synth_design -rtl`(不碰 `.xpr`)，逐 port 數位元數，預期：

| 參數 | `in_neuron` | `out_neuron`、`membrane_row_base` | `membrane_values` |
|---|---|---|---|
| 預設($n_{in}=1296$、$n_{out}=10$、$n_{col}=4$、$w=14$) | 11 | 4 | 56 |
| $n_{col}=1$ | 11 | 4 | 14 |
| $n_{in}=n_{out}=n_{col}=1$ | 1 | 1 | 14 |
| $w=11$、$n_{col}=10$、spike 關、膜電位開 | 11 | 4 | 110 |

- 時間 port 都是 `TIME_WIDTH`(16)位元，`valid`/`ready`、`clk`、`rst_n` 都是 1 位元。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 4 節「FC 層」、第 5 節「神經元編號」：FC 的輸入事件、來源編號。
