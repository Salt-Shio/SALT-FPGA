# SaltFC Part 4 權重記憶體共用

狀態：現行

## 範圍

- FC 權重 BRAM 怎麼存、怎麼定址。
    - 順便把 conv、FC 相同的部分收成 lib 模組。
- 分兩步：
    - 4a 先讓 conv 權重改用 lib 的唯讀記憶體，證明行為跟時序沒變。
    - 4b 再把位址計算收成兩層共用，加 FC 的權重查表。
- 不含 FC 本體的接法(SaltFC Part 8 pipeline 整合)。

## 決策與理由

- 4a：唯讀記憶體收成 `lib/ReadOnlyMemory`(參數只有深度、寬度、$R$、檔名，位址從外面給)，conv 權重、FC 權重、FC 門檻共用。
    - 不選「lib 的 ROM 只給 FC，conv 不動」、「FC 自己一份」：同一段 ROM 會重複兩、三份。
    - `keep_hierarchy = "soft"` 只框陣列跟讀出暫存器(理由見 SaltConv Part 8.2 讀取延遲 R)，位址計算不框進去。
- 4b：權重位址兩層同一個算法「外層編號 × 內層數量 + 事件編號」(conv $o_c\cdot C+c$、FC $y\cdot n_{in}+\text{src}$)，每拍用組合邏輯算。
    - 比過的另一種：位址存在暫存器，新事件時放事件編號、之後每拍加內層數量，加法器不在輸入 FIFO → 讀位址的路徑上。
    - 單獨量 FC 讀取這一段(`EventFIFO` → 位址 → `ReadOnlyMemory`，實際參數，4.8 ns，$R=1$、2 結果相同，量測 RTL 沒進 repo，2026-10-27)：

| | 每拍算(選這個) | 位址暫存器 |
|---|---|---|
| 繞線後 WNS | +2.275 ns | +2.419 ns |
| 最長路徑 | FIFO 讀指標 → LUT 記憶體 → 2 段 CARRY8 → LUT → BRAM 位址，2.066 ns | FIFO 讀指標 → LUT 記憶體 → LUT → BRAM 位址，1.934 ns |
| LUT / FF / BRAM | 34 / 23 / 3.5 | 35 / 24 / 3.5 |

    - 差 0.13 ns，在單次 ±0.2 ns 的變動內。選每拍算：
        - 位址只看兩個輸入，不用處理新事件、停住。
        - conv 的 $C$(2、8)是 2 的次方，這個算法沒有邏輯，conv 不用改。
    - 當時留的條件：整個 FC 量下來這條路徑卡住，再把位址改成暫存器的算法、兩層一起換。SaltFC Part 12 合成量測 量到讀權重位址還有 +1.18 ns 以上，不用換。
    - FC 不用 $\text{src}\cdot n_{row}+y$：第一拍要先乘 $n_{row}$，接在輸入 FIFO 到讀位址的路徑上。
- 位址計算收成 `lib/WeightMemory`，conv、FC 共用：
    - 不拆成 `ConvWeightMemory`、`FCWeightMemory`：算法一樣，兩份內容相同。
    - 不在各層 top 各寫一次：算式單獨測不到，FC 要到 pipeline 整合才驗得到。
    - `IN_INDEX_WIDTH` 開成參數：conv 的 `IN_CHANNEL_WIDTH` 由上游決定，不一定等於 $\lceil\log_2 C\rceil$。
- 寬字切段放各層 top 的 generate 區塊，不包模組：
    - FC 在 SaltFC 每行的 generate 區塊切第 $x$ 段，$\hat V$、門檻的寬字也在同一個區塊切。
    - conv 的 tap 選擇後來也照這條改(SaltFC Part 5 神經元與門檻記憶體)。原本寫的 `fc/FCWeightMemory`(位址由上層算、模組裡切段)沒 commit，刪掉。

## 實作規則

- `lib/ReadOnlyMemory`：
    - parameter `DEPTH`、`WORD_WIDTH`、`READ_LATENCY`、`INIT_FILE`。
    - port `read_enable`、`shift_enable`、`read_addr`、`read_word`。
    - `rom_style = "block"`、`keep_hierarchy = "soft"`。
- `lib/WeightMemory`：
    - parameter `IN_INDEX_WIDTH`、`IN_COUNT`(conv $C$、FC $n_{in}$)、`OUT_COUNT`(conv $OC$、FC $n_{row}$)、`WORD_WIDTH`(conv $K\cdot K\cdot b$、FC $n_{col}\cdot b$)、`READ_LATENCY`、`WEIGHT_FILE`。
    - port `read_enable`、`shift_enable`、`out_index`(conv $o_c$、FC $y$)、`in_index`(conv $c$、FC $\text{src}$)、`read_word`。
    - 位址 $=$ `out_index` $\times$ `IN_COUNT` $+$ `in_index`，例化 `ReadOnlyMemory`(實例名 `memory_array`)。
- FC 權重：
    - 深度 $n_{in}\cdot n_{row}$，寬 $n_{col}\cdot b$，第 $x$ 行在第 $x\,b$ 到 $(x+1)\,b-1$ 位元。
    - 檔案格式見 SaltFC Part 1 訓練端匯出。
- 實例名 `weight_memory`、`memory_array` 不變：testbench 讀權重真值的階層路徑(`dut.weight_memory.memory_array.rom`)不用改。

## 驗證

- 4a(行為不變的整理)：
    - 模擬：`tb_weight_lookup` 全部、`tb_salt_conv_ready_*` 四支全部、`tb_salt_conv_net_ready_*` 三支全部 ALL PASS。
    - 合成後(布局前)兩版的 LUT、FF、BRAM、DSP 跟每顆 BRAM 的 `DOA_REG`/`DOB_REG`，跟改動前(git HEAD 的 RTL，同一支檢查腳本)完全相同。
- 4b：
    - testbench `sim_1/new/fc/tb_fc_weight_lookup.sv`：例化 `lib/WeightMemory`(FC 參數)，送 $(y,\text{src})$，照 SaltFC 的切法在 testbench 裡切段，窮舉比 $n_{col}$ 個權重碼(含最後一列補 0 的位置)。腳本 `scripts/fc/run_tb_fc_weight_lookup.tcl`。
    - 答案 `scripts/fc/gen_fc_weight_lookup_ref.py`：
        - 直接從 $q$ 算，不經過權重檔的打包。
        - 權重檔用訓練端 `fc_weight_lines` 寫，跟答案放 `sim_1/new/fc/ref/`(實際參數的也放這裡)。
        - 讀量化資料夾、隨機 $q$ import `scripts/conv/gen_weight_lookup_ref.py` 的 `trained_q`、`synthetic_q`。
    - 參數組 $(n_{in},n_{out},n_{col},b,R)$：
        - 實際參數 (1296,10,4,7) 配 $R=1$、2。
        - 一個位址一個碼 (7,5,1,7,1)。
        - 最後一列補 2 格 0、寬字 27 位元 (7,10,3,9,2)。
        - $n_{col}>n_{out}$ 只有一列 (5,3,4,4,1)。
        - 深度 1、位寬下限 (1,1,1,4,2)。
    - 實際參數的權重檔要跟訓練端 `tools/export_fpga.py --fc-cols 4` 匯出的 `out_weight.mem`(兩版)逐 byte 相同。
    - conv 那邊：
        - `tb_weight_lookup`、`tb_salt_conv_ready_*`、`tb_salt_conv_net_ready_*` 全部重跑。
        - 合成後兩版跟 HEAD 比 `report_utilization`(除了日期、指令兩行)逐行相同，每顆 BRAM 的 `DOA_REG`/`DOB_REG` 相同。
    - 反向測試要抓到：
        - 位址改成 `in_index * OUT_COUNT + out_index`，外層、內層數量都大於 1 的組全部 FAIL。
        - 外層數量是 1 的組(FC $n_{row}=1$、conv $OC=1$)兩種算式相同，分不出來。

## 概念

- [電路/FC神經元排列.md](../../Concept/電路/FC神經元排列.md) 第 1、3 節：神經元逐列排的例子，權重位址 $y\cdot n_{in}+\text{src}$ 的例子。
