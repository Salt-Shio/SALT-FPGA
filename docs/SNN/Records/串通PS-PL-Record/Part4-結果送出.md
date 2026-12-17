# 串通 PS-PL Part 4 結果送出

## ResultSender 單獨合成、整條網路改前改後(2026-12-17)

### 條件

- 要回答什麼：
    - `ResultSender` 上板的時脈 8 ns 過不過，網路的目標 4.8 ns 還剩多少。
    - `EventFIFO` 加 `USE_BRAM`、`empty` port，`SaltConv`、`SaltFC` 的 `idle` 改看 `empty` 之後，整條網路合成後的 LUT、FF、BRAM 是不是不變。
- 電路：
    - `ResultSender`：`OUT_NEURONS = 10`、`MEMBRANE_WIDTH = 14`、`TIME_WIDTH = 16`、`FIFO_DEPTH = 512`、`FIFO_USE_BRAM = 1`。輸入輸出延遲設 0，`out_data` 從 FIFO 的 BRAM 讀出經選字直接到 port，照樣計時。
    - 整條網路：`SaltConvFCNet`，參數同串通 PS-PL Part 3 空了port 的量測(`TIME_WIDTH = 16`、`STALE_CLEAR = 1`、`SCAN_CELLS_PER_TICK = 1`)，繞回、飽和兩版。
    - 改前：串通 PS-PL Part 3 空了port Record 的「改後」(`40dcfcf` 的 RTL)，沒有重跑。改後：這個 Part 的 RTL。
- 跑法：
    - `scripts/board/synth_result_sender.tcl 8`、`4.8`。
    - `scripts/net/synth_salt_conv_fc_net.tcl <版本> 4.8 stale_clear synth_only`(只比合成後資源，沒布局繞線)。

### 結果

`ResultSender`：

| 時脈 | WNS | 最長路徑 | LUT | FF | BRAM36 | DSP |
|---|---|---|---|---|---|---|
| 8 ns | +5.598 | FIFO BRAM 讀出 → 選字 → `out_data` port，1 級 LUT | 149 | 87 | 3 | 0 |
| 4.8 ns | +2.244 | 同上 | 149 | 87 | 3 | 0 |

- 資源是合成後的數字。布局繞線後(`util.rpt`)LUT 148，FF、BRAM 相同。
- 模組內暫存器之間最差的一條：8 ns 是 `full` → FIFO BRAM 寫入開關腳，+5.701，1 級 LUT。4.8 ns 是 `empty` → FIFO BRAM 位址腳，+2.440，2 級 LUT。
- 3 顆 BRAM36 的 `DOA_REG`、`DOB_REG` 都是 0(讀出 1 拍，沒用輸出暫存器)。
- 陣列借用 `lib/NeuronMemoryArray` 的版本(改成 `EventFIFO` 自己寫之前)量過一次：LUT 144，布局繞線後 142，FF、BRAM 相同，8 ns +5.680、4.8 ns +2.302。自己寫的多 5 顆 LUT，原因沒查。

整條網路，合成後：

| 版本 | | LUT | FF | BRAM | DSP |
|---|---|---|---|---|---|
| 繞回 | 改前 | 2017 | 949 | 12.5 | 12 |
| 繞回 | 改後 | 2017 | 949 | 12.5 | 12 |
| 飽和 | 改前 | 1951 | 907 | 12.5 | 12 |
| 飽和 | 改後 | 1951 | 907 | 12.5 | 12 |

### 說明

- `ResultSender` 8 ns 通過，4.8 ns 也還有 2.3 ns，之後板子拉到 200 MHz 不會卡在它。
- FF 87 個：更新次數、丟筆數各 32，FIFO 讀寫指標各 9，`full`、`empty`、`head_read`、`word_index`、`trailer_sent` 各 1。
- 整條網路四個數字都沒變：conv、FC 用的是 LUT 版 `EventFIFO`，`empty` 就是原本的 `!rd_valid`，`idle` 改看它電路不變。

## FIFO 一筆改成進 FIFO 前排好格子(2026-12-17)

### 條件

- 要回答什麼：FIFO 一筆從緊排的 188 位元改成排好格子的 208 位元，BRAM 數、時序、LUT 有沒有變。
- 電路：`ResultSender`，參數同上一節。改前是上一節的數字(`caf3f3b` 的 RTL)，沒有重跑。改後：FIFO 一筆 $(3 + n_{out}) \times 16 = 208$ 位元，出口補 0 到 256 位元。
- 跑法：`scripts/board/synth_result_sender.tcl 8`、`4.8`。

### 結果

| 時脈 | | WNS | 最差的一條 | LUT(合成後) | LUT(布局繞線後) | FF | BRAM36 |
|---|---|---|---|---|---|---|---|
| 8 ns | 改前 | +5.598 | FIFO BRAM 讀出 → `out_data` port，1 級 LUT | 149 | 148 | 87 | 3 |
| 8 ns | 改後 | +5.609 | `head_read` → FIFO BRAM 位址腳，2 級 LUT | 150 | 148 | 87 | 3 |
| 4.8 ns | 改前 | +2.244 | FIFO BRAM 讀出 → `out_data` port，1 級 LUT | 149 | 148 | 87 | 3 |
| 4.8 ns | 改後 | +2.487 | `head_read` → FIFO BRAM 位址腳，2 級 LUT | 150 | 148 | 87 | 3 |

- 改後 FIFO BRAM 讀出 → `out_data` port 那條：8 ns +5.750，4.8 ns +2.596，都是 1 級 LUT。
- 3 顆 BRAM36 的 `DOA_REG`、`DOB_REG` 一樣是 0。

### 說明

- BRAM 一樣 3 顆：一顆 512 × 72，208 位元一樣是 3 顆。
- 布局繞線後 LUT、FF 相同，合成後 LUT 多 1 顆，原因沒查。
- WNS 改後兩個時脈都比較大，最差的一條換成模組內 `head_read` → BRAM 位址。每個時脈只跑一次，不當成改了變快，只看出沒有變慢。
