# SaltFC Part 7 spike 挑選

狀態：現行

## 範圍

- 一列同一拍有 0 到 $n_{col}$ 顆 fire，每拍在還沒送的裡面挑行號最小的那顆，輸出它的編號 $i$。只有 `SPIKE_OUTPUT = 1` 時用到。
- 純組合邏輯的選擇器。
    - bitmask、送出交握、停住放 SaltFC 本體(SaltFC Part 8 pipeline 整合)。

## 決策與理由

- 送出順序：先送小的列、同一列先送小的行，就是編號 $i=y\cdot n_{col}+x$ 由小到大，跟訓練端一致。
- FC 的挑選自己一個模組 `fc/FCSpikeSelect`，不收進 lib：
    - conv 的順序由窗左上角的 bank 決定(每筆事件不同)、在 $M\times M$ 裡挑座標。
    - FC 順序固定、在一列 $n_{col}$ 位元裡給行號，算法不一樣(算法一樣才收成一份，同 SaltFC Part 4 權重記憶體共用)。兩層共用的只有「找第一個 1」，為了它改 conv 要重跑整層回歸跟時序。
    - 不選「lib 放通用優先權編碼器，conv 也改用」：conv 挑 fire 那段在管線停不停的路徑上，改了要重量。
    - 不選「寫在 SaltFC top」：違反「有邏輯才包模組」，單獨測不到。
- conv 的 `SpikeSelect` 改名 `ConvSpikeSelect`，跟 `FCSpikeSelect` 配對。
    - 例化名 `spike_select`、testbench 那一串(`tb_spike_select`、`sim_spike_select`、`spike_select_*.txt`)不改：testbench 本來就靠有沒有 `fc_` 分層。
- bitmask、送出交握、停住寫在 SaltFC top，跟 conv 的第 6 段一樣：
    - 這一拍要挑哪些(算的那一拍是 $s$ 加最後一列空位置的遮罩，停住的拍子是 bitmask)要分得出「是不是算的那一拍」，靠管線。
    - 「還有沒有剩」決定整條管線停不停、讀不讀下一列，是管線的推進規則。
    - 不選「收成 lib 模組兩層共用」：挑選模組夾在中間，port 要繞一圈(吐出要挑的 → 各層挑選模組 → 收回挑到哪顆)，而且 conv 這段在停住的路徑上，改了要重量。
- `FCSpikeSelect` 直接輸出 $i=y\cdot n_{col}+x$(輸入這一列帶的 $y\cdot n_{col}$)，跟 `ConvSpikeSelect` 直接輸出 $o_y$、$o_x$ 對稱，兩層 top 都只接線。
- $n_{col}$ 是 2 的次方時把 $x$ 接進低位，其他用加法。
    - 兩條分支都要測到。
- 這段期間的零星工作：
    - 答案一律用訓練端 salt_core 的函式產生，訓練端有對應函式卻沒用的只有 conv `tb_spike_select` 的送出順序，改成叫訓練端(寫進 SaltConv Part 6 fire 挑選與送出)。
    - bank 排列、記憶體讀寫清除、FIFO、拍數、寬字切段這些訓練端沒有對應函式，不處理。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/fc/FCSpikeSelect.sv`。
- parameter `OUT_NEURONS`、`NEURONS_PER_ROW`。
    - 輸入 `pending`($n_{col}$ 位元)、`row_base`($y\cdot n_{col}$)。
    - 輸出 `found`、`selected`(one-hot)、`selected_neuron`($i$)。
- generate 三支：
    - 2 的次方而且 $i$ 位寬比 $x$ 寬(接位元)。
    - 2 的次方而且只有一列($i$ 就是 $x$)。
    - 其他(加法，含 $n_{col}=1$)。

## 驗證

- testbench `sim_1/new/fc/tb_fc_spike_select.sv`，答案 `scripts/fc/gen_fc_spike_select_ref.py`，腳本 `scripts/fc/run_tb_fc_spike_select.tcl`。
- 答案：
    - 送出順序用訓練端 `salt_core.stream.extract_output_events_fc`(FC 層 forward 把 spike 排成下一層事件流的函式)。
    - 每列窮舉合法行的子集合，做只有一筆輸入事件的 `spike_mask` 丟進去，前 `n_real_events` 筆的 `event_source_idx` 就是預期的 $i$。
- testbench 照預期順序一步一步比 `found`、`selected`、`selected_neuron`，每步用答案(不用 DUT 的 `selected`)清掉那一行。
- 參數組 $(n_{out},n_{col})$：(10,4)、(10,3)、(13,5)、(20,8)、(5,1)、(3,4)、(2,8)、(1,1)。
- 反向測試要抓到：
    - 改成挑最大的那一行($n_{col}>1$ 的組 FAIL，$n_{col}=1$ 一列只有一行，分不出來)。
    - 「直接接位元」那支不接 $x$(只有走這支的 (10,4)、(20,8) FAIL，(3,4)、(2,8) 走「只有一列」那支)。
- conv 改名(行為不變)：
    - 合成後(布局前，兩層串接)兩版跟 HEAD 比 `report_utilization` 逐行相同、每顆 BRAM 的 `DOA_REG`/`DOB_REG` 相同。
    - `tb_spike_select` 全部、`tb_salt_conv_ready_high` R2C2 重疊重跑。
- 合成量測不在這裡做：`FCSpikeSelect` 要接進 SaltFC 才有實際電路，在 SaltFC Part 12 合成量測 的極限測試量到(FC1、FC2 會 fire)。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 5 節「spike 輸出與多層串接」：神經元編號、送出順序。
- [電路/SaltFC管線.md](../../Concept/電路/SaltFC管線.md) 第 2 節：bitmask、固定順序的優先權編碼器、編號 $i=y\cdot n_{col}+x$ 的例子。
- [電路/FC神經元排列.md](../../Concept/電路/FC神經元排列.md) 第 1 節「為什麼逐列排」：逐列排就是編號由小到大。
