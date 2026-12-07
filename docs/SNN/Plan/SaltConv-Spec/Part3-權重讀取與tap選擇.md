# SaltConv Part 3 權重讀取與 tap 選擇

狀態：部分規則被後面的 Part 改過

## 範圍

- 權重 BRAM 怎麼存、怎麼定址，讀出後每個候選怎麼選出自己的權重碼 $q[o_c,c,k_y,k_x]$。
- 權重檔格式、訓練端匯出的分工。
- 不含哪一拍讀(SaltConv Part 7 pipeline 無腦版、Part 8.2 讀取延遲 R)。

## 決策與理由

- 權重是唯讀 BRAM，內容合成時用 `$readmemh` 載入：訓練完就固定，不需要寫入埠。
- 一個位址存一整個 kernel($K\times K$ 個權重碼打包成一個寬字)，位址是 $(o_c,c)$ 攤平：同一拍的 $M\times M$ 個候選 $o_c$、$c$ 相同，共用同一個寬字，讀一次就夠。
- 選 tap 是讀出後的 $K\times K$ 選 1 多工，不是另一次定址。
- 位址用乘常數算，$C$ 不必是 2 的次方，不把 $c$ 那一維補到 2 的次方。
- 指定 `rom_style = "block"`，不交給 Vivado 依大小判斷：
    - 各層同一種資源，功耗、用量才好比較。不指定時 conv1(深度 16)做成 32 LUT + 63 FF，conv2(深度 128)是 1 個 RAMB36。
    - 指定後兩層都是 1 個 RAMB36、0 LUT。
- 唯讀記憶體收成兩層共用的 `lib/ReadOnlyMemory`，位址計算收成 `lib/WeightMemory`(SaltFC Part 4 權重記憶體共用 改)：
    - conv、FC 權重的算法一樣($o_c\cdot C+c$、$y\cdot n_{in}+\text{src}$)，分兩份內容會重複。
    - 理由見那份 spec。
- 選 tap 不包模組，寫在 SaltConv 每個 bank 的 generate 區塊(SaltFC Part 5 神經元與門檻記憶體 改，拿掉原本的 `WeightTapSelect`)：
    - 規則是有邏輯才包模組，打包、切段寫在各層 top。
    - 理由見那份 spec。
- tap 超出 $K-1$ 時給 0，這個檢查保留：
    - $K$ 不是 2 的次方時 tap 可能大於 $K-1$(這種候選的 valid 一定是 0)。
    - 拿掉檢查，超出範圍的組合從常數 0 變成選到別的 tap 或寬字外(Vivado 當 X)，選擇邏輯反而變大，$K=3$、$M=2$ 單獨合成 84 → 98 LUT(SaltConv Part 8.x oc 重疊與時序改善 量)。
- 匯出：
    - 打包函式寫在這個 repo，放 `scripts/fpga_export.py`(輸入陣列、輸出 `.mem`)，`scripts/export_mem.py` 只負責讀訓練端的量化模型檔(遷移到新訓練端 改)。
    - 這邊的答案腳本測非 2 的次方參數時，import 同一個打包函式產生隨機權重的 `.mem`，不自己重寫一份。
    - Vivado 合成只收 `$readmemh`、`$readmemb`(UG901)，選 hex。
    - `.mem` commit 進這個 repo，繞回版、飽和版各一份。

## 實作規則

- 檔案：
    - `lib/ReadOnlyMemory.sv`、`lib/WeightMemory.sv`(在 `SaltNET/SaltNET.srcs/sources_1/new/`)。
    - tap 選擇在 `conv/SaltConv.sv` 每個 bank 的 generate 區塊。
- 位址與寬字：
    $$
    \text{addr}(o_c,c)=o_c\cdot C+c
    \qquad
    \text{深度}=OC\cdot C
    \qquad
    \text{寬}=K\cdot K\cdot b
    $$
    - tap 位置 $k_y\cdot K+k_x$ 的權重碼放在寬字第 $(k_y K+k_x)\,b$ 到 $(k_y K+k_x+1)\,b-1$ 位元，tap 0 在最低位。
- `WeightMemory`(SaltFC Part 4 權重記憶體共用 改)：
    - parameter `IN_INDEX_WIDTH`、`IN_COUNT`($C$)、`OUT_COUNT`($OC$)、`WORD_WIDTH`、`READ_LATENCY`、`WEIGHT_FILE`。
    - port `read_enable`、`shift_enable`、`out_index`($o_c$)、`in_index`($c$)、`read_word`。內部算位址、例化 `ReadOnlyMemory`(實例名 `memory_array`)。
    - `IN_INDEX_WIDTH` 開成參數：conv 的 `IN_CHANNEL_WIDTH` 由上游決定，不一定等於 $\lceil\log_2 C\rceil$。
- tap 選擇：
    - 每個 bank 用讀出那一級(管線位置 $R$)帶的 $(k_y,k_x)$，第 `row_bank` 列的 $k_y$、第 `col_bank` 行的 $k_x$。
    - $k_y<K$ 而且 $k_x<K$ 才選，否則 0。
- 權重檔格式(給 `$readmemh`)：
    - 一行一個位址，依位址 $0,1,\dots,OC\cdot C-1$ 排，不寫 `@位址`。
    - 每個權重碼是 $b$ 位元二補數，照上面的排列接成寬字，整個寬字寫成一個 hex 數。
    - 每行固定 $\lceil K^2b/4\rceil$ 個 hex 字元，最左邊補 0。
- 匯出：
    - 訓練端輸入一個量化資料夾，`--out-dir` 指定輸出，每層 `<層>_weight.mem`、`<層>_threshold.mem`、`<層>_decay.mem`。
    - $q$ 超出 $b$ 位元時 raise。
    - 放在 `SaltNET.srcs/sources_1/mem/<量化資料夾>/`(SaltFC Part 0 專案結構 改路徑)。
    - 訓練端量化模型檔存的權重碼形狀 `(OC, C*K*K)`，第 $c K^2 + k_y K + k_x$ 格是 $q[o_c,c,k_y,k_x]$(遷移到新訓練端 改)。

## 驗證

- testbench `sim_1/new/conv/tb_weight_lookup.sv`，答案 `scripts/conv/gen_weight_lookup_ref.py`，腳本 `scripts/conv/run_tb_weight_lookup.tcl`。
- 只驗一件事：RTL 讀出、選出的權重，等於用訓練端候選規則算出的 $q[o_c,c,k_y,k_x]$。
    - Python 對每組 $(o_c,c)$、每個事件座標算出每個 bank 的 valid、$(k_y,k_x)$ 跟 $q$。
        - testbench 送 $(o_c,c)$，資料出來那一拍照 SaltConv 的寫法選 tap(SaltFC Part 5 神經元與門檻記憶體 改)，比 valid 的 bank。
    - 答案不經過打包：
        - 訓練端參數直接取量化模型檔的權重碼。
        - 人工參數由腳本產生隨機 $q$，同一份 $q$ 匯出 `.mem` 跟寫答案。
- 參數組 $(K,S,P,H_{out},W_{out},C,OC,b)$：
    - 訓練端 conv1 (3,2,1,17,17,2,8,7)、conv2 (3,2,1,9,9,8,16,7)，各用繞回、飽和兩版的權重檔。
    - 人工：
        - $M=3$、$C$ 跟 $OC$ 都不是 2 的次方 (3,1,1,7,5,3,5,7)。
        - $K=5$、寬字 150 位元不是 4 的倍數 (5,2,2,5,4,5,3,6)。
        - $K=4$、寬字 80 位元 (4,3,0,3,3,3,2,5)。
        - $K=7$、寬字 441 位元 (7,3,3,4,3,2,3,9)。
        - $K=1$、$C=OC=1$ 位寬下限 (1,2,0,2,2,1,1,4)。
        - `IN_CHANNEL_WIDTH` 比需要的寬。
- 反向測試：權重檔改掉一個 hex 字元，那一組要 FAIL。
- 打包函式本身由 `scripts/tests/test_fpga_export.py` 的手算小例子驗(遷移到新訓練端 改)。
- 不在這支測的：`read_enable=0` 保持、tap 超出範圍給 0、bank 之間 tap 接錯，沒有模型答案可以對照，由整層 testbench(SaltConv Part 7 起的 `tb_salt_conv`)用真實事件測。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 4 節「conv 層」：每個候選的 kernel tap $k_y$、$k_x$ 怎麼來。
- [電路/conv候選與bank位址.md](../../Concept/電路/conv候選與bank位址.md) 第 4 節：權重寬字的排列、用 tap 選出權重碼的例子。
