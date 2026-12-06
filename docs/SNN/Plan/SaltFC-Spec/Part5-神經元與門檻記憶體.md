# SaltFC Part 5 神經元與門檻記憶體

狀態：部分規則被後面的 Part 改過

## 範圍

- FC 的神經元 BRAM、門檻 BRAM、清除。
    - 順便把 conv 的神經元記憶體、tap 選擇照同一條分法整理。
- 四步：
    - 1 conv 拿掉 `WeightTapSelect`、tap 選擇寫進 SaltConv。
    - 2 `NeuronMemory` 搬到 lib、寬字進出。
    - 3 FC 的 $\hat V$。
    - 4 FC 的門檻。
- 不含 $t_{last}$ 的暫存器、哪一拍讀(SaltFC Part 8 pipeline 整合)。

## 決策與理由

- 模組怎麼分，兩層用同一條規則：
    - 有邏輯要做(算位址、清除選擇)才包模組。
        - 兩層相同的邏輯放 lib，共用一份。
    - 寬字的打包、切段(conv 選 tap、打包 $\{t_{last},\hat V\}$，FC 切 $n_{col}$ 段)一律寫在各層 top 每份電路的 generate 區塊裡，不包模組。
    - 結果 conv、fc 資料夾沒有記憶體的包裝模組，兩層 top 都直接用 lib。
- 選 tap 不包模組：
    - 兩邊都包(conv `WeightTapSelect`、FC 另包一個只有接線的模組)的話，$\hat V$、門檻的切段也得各包一個，模組越包越多。
    - 兩邊都不包：SaltConv 每個 bank 多一行 `assign`，拿掉例化的 10 行，總行數幾乎不變。
    - 代價：
        - tap 選擇沒有單獨的 testbench，`tb_weight_lookup` 裡照 SaltConv 的寫法選。
        - RTL 那份由 `tb_salt_conv` 驗($K=1、3、4、5$，$S=1、2$，沒有 $K=7$、$S=3$)。
- lib 模組沿用名字 `NeuronMemory`(從 `conv/` 搬到 `lib/`)，只留清除選擇 + `NeuronMemoryArray`，寬字進出。
- FC 的 $\hat V$：
    - 一列 $n_{col}$ 顆存在同一格，位址就是列號 $y$。
    - $t_{last}$ 整層一份，用暫存器，不存 BRAM(每筆事件都更新全部神經元，$t_{last}$ 就是上一筆事件的 $t$，怎麼存見 SaltFC Part 8 pipeline 整合)。
- FC 每顆神經元一個門檻，用 BRAM：FC 的 channel 就是輸出神經元，per-channel 量化下每顆的步長 $s_i$ 不同，整數門檻每顆不同。門檻 BRAM 沒有位址計算，SaltFC 直接例化 `lib/ReadOnlyMemory`。
    - 另一種「整層一個門檻」(編譯期常數，不用 BRAM)跟門檻 BRAM 的讀取時間，在 SaltFC Part 8 pipeline 整合 加、定。
- spike 關掉時不判斷 fire，沒有門檻 BRAM。

## 實作規則

- FC $\hat V$：
    - `lib/NeuronMemory`，深 $n_{row}$、寬 $n_{col}\cdot w$。
    - 第 $x$ 行的 $\hat V[y\cdot n_{col}+x]$ 在第 $x\,w$ 到 $(x+1)\,w-1$ 位元，第 0 行在最低位。
    - 第 $x$ 段在 SaltFC 第 $x$ 行的 generate 區塊裡切。
- FC 門檻：
    - `lib/ReadOnlyMemory`，深 $n_{row}$、寬 $n_{col}\cdot w$，同樣的排法，最後一列空的位置補 0。
    - 檔案格式見 SaltFC Part 1 訓練端匯出。
- 初始值 $\hat V=0$、$t_{last}=0$($t_{last}$ 的基準是樣本開始)。
- 清除：
    - `NeuronMemoryClear` 一份，`rst_n` 釋放後逐位址寫 0，花 $n_{row}$ 拍，清除期間 `in_ready=0`。
    - 剛開機時 BRAM 由 bitstream 初始化成 0。
- conv 這邊：
    - tap 選擇、$\{t_{last},\hat V\}$ 打包寫在 SaltConv 每個 bank 的 generate 區塊(規則寫進 SaltConv Part 3 權重讀取與 tap 選擇、Part 4 神經元記憶體與清除)。
    - 實例名 `neuron_memory`、`memory_array` 不變，testbench 的階層路徑不用改。

## 驗證

- 第 1、2 步(行為不變的整理)：
    - `tb_weight_lookup`(testbench 改成照 SaltConv 的寫法選 tap)、`tb_neuron_memory`(打包、拆開改寫在 testbench 的 generate)全部、`tb_salt_conv_ready_high` R2C2 重疊、`tb_salt_conv_net_ready_high`。
    - 合成後(布局前)跟 HEAD 比 FF、BRAM、DSP、每顆 BRAM 的 `DOA_REG`/`DOB_REG`。
- 第 3 步 `sim_1/new/fc/tb_fc_neuron_memory.sv`(腳本 `scripts/fc/run_tb_fc_neuron_memory.tcl`)：
    - `NeuronMemoryClear` + `lib/NeuronMemory`(FC 參數)，切段照 SaltFC 每行的寫法寫在 testbench 裡。
        - 寫入值由 testbench 的函式產生(第一格下界、最後一格上界)，不用答案檔。
    - 流程：reset(期間送全 1 的外部寫入，檢查 `clearing` 剛好 $n_{row}$ 拍)→ 讀全部要是 0 → 寫全部 → 讀回比對 → 再 reset → 讀全部要回到 0。
    - 參數組 $(n_{out},n_{col},w,R)$：
        - 訓練端輸出層繞回、飽和 (10,4,14,1)、(10,4,11,2)。
        - (10,3,9,2)。
        - (5,1,7,1)。
        - 只有一列 (3,4,6,1)。
        - (1,1,4,2)。
- 第 4 步 `sim_1/new/fc/tb_fc_threshold_lookup.sv`(答案 `scripts/fc/gen_fc_threshold_lookup_ref.py`，腳本 `scripts/fc/run_tb_fc_threshold_lookup.tcl`)：
    - `lib/ReadOnlyMemory` 讀每一列，切段寫在 testbench 裡，比 $n_{col}$ 個門檻(含最後一列補 0)。
    - 隨機門檻(前兩個是 $w$ 位元上下界，共用 conv 的 `synthetic_q`)，答案直接從門檻算，門檻檔用訓練端 `fc_threshold_lines` 寫。
        - 實際輸出層不 fire、沒有門檻檔，只用隨機參數組，$(n_{out},n_{col},w,R)$ 同第 3 步。
- 反向測試要抓到：
    - `lib/NeuronMemory` 清除時照寫外部資料(不寫 0)。
    - 門檻答案檔改壞一格(只有那組 FAIL)。

## 概念

- [電路/FC神經元排列.md](../../Concept/電路/FC神經元排列.md) 第 1、2、4 節：逐列排、寬字分段、$t_{last}$ 為什麼只要兩個暫存器。
