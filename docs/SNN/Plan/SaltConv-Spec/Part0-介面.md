# SaltConv Part 0 介面

狀態：部分規則被後面的 Part 改過

## 範圍

- 照訓練端量化後的整數規格，定 `SaltConv` 頂層的 parameter、port。
- 不做內部邏輯。
    - 每個 port 的行為在後面的 Part。

## 決策與理由

- 事件介面用分欄位 port(`in_x`、`in_y`、`in_channel`、`in_time`)，不打包成 `TDATA`：`EvtDecoder` 打包是被 PS 端 AXI DMA 規格限制，層模組沒有這個限制。
- 輸入、輸出都是 valid/ready 握手，一拍一筆事件，規則同 AXI4-Stream。
- parameter 預設值只是佔位：每個 layer 例化時傳入完整參數，預設值不跟著訓練端目前的設定走。
- 捨入、溢位行為做成 `ROUND`、`SATURATE` 兩個 `bit` 參數，兩種都要能合成：模組是通用的，由例化端選，不選定一版。
- $\tau$ 不進硬體，只透過衰減表 $A[\Delta t]$ 出現。
- 訓練出來的三份資料(權重寬字、門檻、衰減表)不佔 port，用 `$readmemh` 從檔案載入。
    - 檔名參數不寫型別：UG901 不支援 `string` 型別參數，也不支援空字串參數。
- 神經元記憶體的清除不另開 port，由 `rst_n` 兼用(見 SaltConv Part 4 神經元記憶體與清除)。
- 命名：
    - parameter、port 用描述性完整名稱，不用 `K`、`S`、`OC` 這類單字母，行尾註解標數學符號。
    - `_WIDTH` 專指位元寬，影像尺寸用 `OUT_ROWS`、`OUT_COLS`。
    - 事件介面前綴用 `in_`、`out_`。
        - conv 接 conv 時，上一層的 `out_*` 直接接下一層同名的 `in_*`。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/conv/SaltConv.sv`(SaltFC Part 0 專案結構 改路徑)。完整宣告看這個檔，這裡不重複預設值。
- parameter：

| 組 | parameter |
|---|---|
| 輸入位寬(由上游決定) | `X_WIDTH`、`Y_WIDTH`、`IN_CHANNEL_WIDTH` |
| 維度與幾何 | `IN_CHANNELS`($C$)、`OUT_CHANNELS`($OC$)、`OUT_ROWS`($H_{out}$)、`OUT_COLS`($W_{out}$)、`KERNEL_SIZE`($K$)、`STRIDE`($S$)、`PADDING`($P$) |
| 時間與資料 | `TIME_WIDTH`(整數 ms)、`WEIGHT_WIDTH`($b$)、`MEMBRANE_INT_WIDTH`($i_V$)、`MEMBRANE_FRAC_WIDTH`($f_V$)、`DECAY_FRAC_WIDTH`($f_a$)、`DECAY_TABLE_DEPTH`($\Delta t_{\max}$) |
| 量化行為 | `ROUND`(1 round、0 truncate)、`SATURATE`(1 飽和、0 繞回) |
| 資料檔 | `WEIGHT_FILE`、`THRESHOLD_FILE`、`DECAY_FILE` |
| 輸入 FIFO | `FIFO_DEPTH` |
| 管線 | `READ_LATENCY`($R$，SaltConv Part 8.2 讀取延遲 R 加)、`COMPUTE_LATENCY`($C$)、`OVERLAP`(SaltConv Part 8.x oc 重疊與時序改善 加) |
| 時間戳記繞回 | `STALE_CLEAR`、`SCAN_CELLS_PER_TICK`(時間處理 T3 conv 掃描 加) |

- localparam：
    - `MEMBRANE_WIDTH`($w$)$=i_V+f_V$。
    - 輸出位寬 `OUT_CHANNEL_WIDTH`、`OUT_Y_WIDTH`、`OUT_X_WIDTH`：數量大於 1 取 $\lceil\log_2(\text{數量})\rceil$，否則 1。
- port：

| 組 | port |
|---|---|
| 時脈、reset | `clk`。`rst_n`(低態有效，釋放後先清神經元記憶體，清完才拉高 `in_ready`) |
| 「現在」 | `current_time`(時間處理 T2 現在 加，`STALE_CLEAR = 0` 時沒用到) |
| 輸入事件 | `in_valid`、`in_ready`、`in_x`、`in_y`、`in_channel`、`in_time` |
| 輸出事件 | `out_valid`、`out_ready`、`out_x`($o_x$)、`out_y`($o_y$)、`out_channel`($o_c$)、`out_time` |
| 空了 | `idle`(串通 PS-PL Part 3 空了port 加) |

- 輸入順序：
    - 上游保證事件照時間非遞減送達。
    - 同一個時間戳記內的先後照收，不重排。

## 驗證

- 只有 parameter、port，沒有內部邏輯：`xvlog` 語法檢查。
- 每個 port 的行為由後面各 Part 的 testbench 驗。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 1 節「參數一覽」：每個參數的意義、粒度、格式。
