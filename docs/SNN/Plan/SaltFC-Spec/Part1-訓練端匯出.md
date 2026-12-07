# SaltFC Part 1 訓練端匯出

狀態：部分規則被後面的 Part 改過

## 範圍

- 把訓練端量化模型檔裡 FC 層的權重、門檻、衰減表匯出成 `$readmemh` 用的 `.mem`，格式照這裡。
- 程式在這個 repo：`scripts/fpga_export.py`(打包函式)、`scripts/export_mem.py`(讀量化模型檔、給 $n_{col}$)(遷移到新訓練端 改)。原本在訓練端。

## 決策與理由

- 跟 conv 同一套分工(SaltConv Part 3 權重讀取與 tap 選擇)：
    - 打包函式放 `scripts/fpga_export.py`，`scripts/export_mem.py` 只負責讀量化模型檔。
    - 格式規格寫在這邊，`scripts/fpga_export.py` 檔頭指過來。
- FC 權重寬字的內容跟硬體參數 $n_{col}$(每列幾顆神經元)有關：匯出時傳入 $n_{col}$ 打包，換 $n_{col}$ 要重新匯出。
- `scripts/export_mem.py` 用 `--fc-cols N` 給 $n_{col}$，所有 FC 層共用。
    - 網路有 FC 層卻沒給就報錯。之後有多層 FC 要各自設定，再改成逐層寫法。
- 不 fire 的 FC 層(`v_th_int=None`)不寫門檻檔：實際的輸出層就是這樣，只有 `out_weight.mem`、`out_decay.mem`。
- 「好幾個欄位接成一個寬字、第 0 個在最低位」收成一個函式，conv 權重、FC 權重、FC 門檻共用。
    - conv 現有函式的名字、參數不變(這個 repo 的答案腳本有 import)。
- 整層寫檔改成內容全部算完、檢查過才建目錄寫檔(conv 也跟著改)：出錯時不留任何檔。
- FC 的 `.mem` 當時先不 commit：$n_{col}$ 要等量出各種做法的速度跟成本才確定，在那之前答案腳本用打包函式自己產生要測的版本。之後 $n_{col}=4$ 的兩版都匯出、commit 了(SaltFC Part 8 pipeline 整合 的繞回 per-tensor 版、SaltFC Part 12 合成量測 的飽和版)。

## 實作規則

- 函式(`scripts/fpga_export.py`)：`fc_weight_lines(weight_codes, weight_width, n_col)`、`fc_threshold_lines(v_th, membrane_width, n_col)`，整層的三種檔在 `scripts/export_mem.py` 的 `fc_layer_lines`。
- 權重檔：
    - 位址 $y\cdot n_{in}+\text{src}$，一行一個位址照位址排，不寫 `@位址`。
    - 一行是第 $y$ 列 $n_{col}$ 顆神經元連到 $\text{src}$ 的權重碼：
        - 第 $x$ 行的 $q[y\cdot n_{col}+x,\ \text{src}]$ 放在第 $x\,b$ 到 $(x+1)\,b-1$ 位元，第 0 行在最低位。
        - 最後一列空的位置補 0。
    - 權重碼是 $b$ 位元二補數，每行固定 $\lceil n_{col}b/4\rceil$ 個 hex 字元，最左邊補 0。
- 門檻檔(每顆一個門檻)：
    - 位址 $y$，第 $x$ 行的 $\hat v_{th}[y\cdot n_{col}+x]$ 放在第 $x\,w$ 到 $(x+1)\,w-1$ 位元，最後一列空的位置補 0。
    - $w$ 位元二補數，每行 $\lceil n_{col}w/4\rceil$ 個 hex 字元。整層一個門檻的格式見 SaltFC Part 8 pipeline 整合。
- 衰減表檔：格式同 conv(SaltConv Part 5 膜電位更新)。
- 檔名 `<層>_weight.mem`、`<層>_threshold.mem`、`<層>_decay.mem`。
    - $n_{col}=4$ 的放 `SaltNET.srcs/sources_1/mem/<量化資料夾>/`。

## 驗證

- `scripts/tests/test_fpga_export.py`、`scripts/tests/test_export_mem.py` 的手算例子：行的順序、位址 $y\cdot n_{in}+\text{src}$、最後一列補 0、寬字位元數不是 4 的倍數、$n_{col}=1$、$n_{col}>n_{out}$、門檻打包、拆回來等於 $q$、各種該 raise 的情況不寫檔。
- 這邊用到匯出檔的 testbench 會比對：答案腳本用 `fc_weight_lines` 寫的權重檔，跟 `scripts/export_mem.py --fc-cols 4` 匯出的 `out_weight.mem` 逐 byte 相同(SaltFC Part 4 權重記憶體共用)。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 1 節「參數一覽」：每個參數的意義、粒度、格式。
- [電路/FC神經元排列.md](../../Concept/電路/FC神經元排列.md) 第 2 節：一列的權重、門檻放在寬字的哪一段，最後一列為什麼補 0。
