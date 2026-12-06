# SaltFC Part 9 膜電位輸出

狀態：現行

## 範圍

- SaltFC 每寫回一列，就把這一列的 $\hat V_{new}$ 送出去。
    - 層外加一個存每顆最新值的暫存器模組 `fc/FCMembraneRegister`。
- 不做接 PS 的 AXI4-Stream 轉接(留給「串通 PS-PL」，設計在 [電路/FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 3 節)。
- 乘 $s_i$、argmax 不放在這一層，由層外另外寫的模組處理(還沒設計)。

## 決策與理由

- 兩個輸出各自一個開關：
    - spike 輸出 $(i,t)$ 用來串下一層、valid/ready、收不了就停住。
    - 膜電位輸出給外面看最新的 $\hat V$。層跟層一律用 spike 輸出串接，膜電位輸出不接下一層。
    - 輸出層用哪一個跟著解碼方式：
        - 膜電位回歸(最後的 $\hat V$ 取最大)用 spike 關、膜電位開。
        - 數 fire 次數用 spike 開、膜電位關。
        - 兩個都開是除錯、觀察用。
- 膜電位輸出只有 valid，沒有 ready。
    - SaltFC 不因膜電位輸出停住，`stall` 維持只看 spike 輸出(SaltFC Part 2 介面 原本有 `membrane_ready`，這裡拿掉)：
    - 收的一端只存最新值，一拍寫得完一列。
        - SaltFC 一拍最多送一列，ready 永遠是 1。
    - 訓練端讀 $\hat V$ 的解碼方式(膜電位回歸)只用最後的值，中間的值被蓋掉沒關係。
        - 要逐筆數的是 spike，走 spike 輸出。
    - 代價：後面的模組每一拍都要收得下，收不下由它自己丟。
    - 不是 AXI：這是 PL 內部模組之間的連線。
- 送出時機：
    - 剛到位置 $L$、寫回那一拍(`compute_cycle`)，存一級輸出暫存器，下一拍送。
    - spike 送不完停住的拍子不再寫回，也不再送。
    - 輸出暫存器：外面接什麼都不會拉長層內的路徑，代價是晚 1 拍。
    - valid 每拍更新(等於上一拍是不是寫回那一拍)。
        - $y\cdot n_{col}$、$\hat V_{new}$、$t$ 只在寫回那一拍更新，其他拍保持，少翻轉。
- 每顆最新值的暫存器放在 SaltFC 外面：
    - $\hat V$ 存在 BRAM，拉不成一直有值的接線，要另外存一份 FF。
    - 中間層通常只用 spike 輸出，放在層內每一層都要付(例：$n_{out}=256$ 是 3584 個 FF、3584 根輸出線)。要每一筆的(例如 testbench 逐列比對)直接接 SaltFC 的膜電位輸出。
- 「一筆更新完」：
    - 一筆輸入事件分 $n_{row}$ 拍寫完，中間的拍子新舊混在一起。
    - 收到最後一列寫完的下一拍送一拍脈衝，跟這筆事件的 $t$ 一起送。只有那一拍保證 $n_{out}$ 格是同一筆事件的值，要慢慢用的(argmax 逐顆比、送 PS)在那一拍複製一份。
- 暫存器模組用 FC 前綴：照列寫入是 FC 專用，跟 `FCSpikeSelect` 一樣。
- SaltFC Part 11 整條網路比對 跟訓練端比的時候，用這個脈衝那一拍的值。

## 實作規則

- `SaltFC`：第 5 段開頭加 `MEMBRANE_OUTPUT` 分支。
    - `membrane_valid` 每拍等於上一拍的 `compute_cycle`(要 reset)。
    - `membrane_row_base`、`membrane_values`、`membrane_time` 只在 `compute_cycle` 那拍存 `pipe_row_base[L]`、`new_membrane_word`、`pipe_time[L]`，其他拍保持。
    - 內容：
        - 列的起始編號 $y\cdot n_{col}$。
        - $n_{col}$ 顆的 $\hat V_{new}$(第 $x$ 行在第 $x\,w$ 到 $(x+1)\,w-1$ 位元，最後一列空的位置沒有意義)。
        - 觸發這次更新的輸入事件時間 $t$。一筆輸入事件送 $n_{row}$ 筆。
    - `MEMBRANE_OUTPUT = 0` 時四個輸出固定 0。
- `fc/FCMembraneRegister`：
    - parameter `OUT_NEURONS`、`NEURONS_PER_ROW`、`MEMBRANE_WIDTH`、`TIME_WIDTH`。
        - 輸入四個 port 跟 SaltFC 的 `membrane_*` 同名。
        - 輸出 `membranes`($n_{out}\cdot w$)、`update_done`、`update_time`。
    - 收到一筆就寫 $y\cdot n_{col}\sim y\cdot n_{col}+n_{col}-1$ 這幾格，最後一列空的位置不寫。
        - 每列一個比較器(`row_selected[y]`)，每顆一格。
        - reset 歸 0。
    - `update_done`：
        - 收到最後一列($y\cdot n_{col}=(n_{row}-1)\cdot n_{col}$)的下一拍拉一拍，`update_time` 是那筆事件的 $t$。
        - $n_{row}=1$ 時每次寫入的下一拍都有。

## 驗證

- 答案：`gen_salt_fc_ref.py` 每筆事件記下處理完之後全部 $n_{out}$ 顆的 $\hat V$，答案檔在 `out` 行之後加 `update <t> <V̂_0> … <V̂_{n_out-1}>`，每筆輸入事件一行。
    - 官方改成 `FCLayer.forward(..., trace=True)`：`trace.v_steps` 是每一步寫回之後的暫存器值(fire 的已經歸 0)，前 $n_{real}$ 欄要跟逐筆迴圈逐筆、逐顆相同才寫檔。
    - 訓練端在 `per-layer-quant` 的 `7a6a863`，只 import 不改。
        - 跑的時候加 `PYTHONDONTWRITEBYTECODE=1`，跑完訓練端 `git status` 不變。
- SaltFC 的膜電位輸出：
    - `tb_salt_fc_membrane_check.svh`(`tb_salt_fc_no_spike`、`tb_salt_fc_common.svh` 共用)照「事件、列」的順序逐筆比 `membrane_row_base`、這一列真的神經元的值、`membrane_time`。
    - 樣本結束時筆數要是 $\text{輸入事件數}\cdot n_{row}$，`MEMBRANE_OUTPUT = 0` 時是 0。
    - 停住的拍子多送、少送一列，整串會錯開。`update` 行由 `tb_salt_fc_update_lines.svh` 讀，三支共用。
    - 兩支整層 testbench 加參數 `MEMBRANE_OUTPUT`(預設 1)。
        - 樣本結束的條件多等 `membrane_valid` 變 0(輸出暫存器晚 1 拍)。
    - 參數組：
        - `tb_salt_fc_no_spike` 63 組開膜電位，加 $(2,2,1)$ 的 9 組關膜電位。
        - 四支 `tb_salt_fc_ready_*` 各 49 組開，`ready_random` 多 7 組 $(2,2,1)$ 關。
- `FCMembraneRegister` 單獨測：
    - `tb_fc_membrane_register_common.svh` + `_back_to_back.sv`(每拍一列，最快的情況)、`_gap.sv`(每列之前一半機率空 1~3 拍)。
    - 列的值取 `update` 行，空位置、valid=0 的拍子送亂數。
    - 每拍比每一格等於 testbench 記的值，`update_done` 只在最後一列的下一拍、`update_time` 是那筆事件的 $t$，次數等於事件數。腳本 `scripts/fc/run_tb_fc_membrane_register.tcl`，兩支各跑全部 SaltFC 答案檔。
- `sim_common.tcl` 的 `create_simset_if_missing`：模擬集已經存在時，把清單裡還沒加進去的檔(新加的 `.svh`)補進去。
- 反向測試要抓到：
    - SaltFC `membrane_valid` 改接 `pipe_valid[L]`(停住的拍子也送)。
    - SaltFC 的值不過輸出暫存器(valid 有過，差一拍)。
    - `update_done` 跟最後一列同一拍拉(暫存器還沒寫進去)。
    - 每次寫入都拉 `update_done`($n_{row}>1$ 的組 FAIL，$n_{row}=1$ 分不出來)。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 6 節「輸出層讀出」：為什麼要乘 $s_i$ 才能 argmax。
- [電路/FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 1~3 節：為什麼不握手、暫存器模組裡新舊值怎麼混、接 PS 時怎麼只送完整的一筆。
