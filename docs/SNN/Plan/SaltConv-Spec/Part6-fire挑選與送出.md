# SaltConv Part 6 fire 挑選與送出

狀態：部分規則被後面的 Part 改過

## 範圍

- 同一拍同一個 $o_c$ 有 0 到 $M\times M$ 顆 fire，每拍在還沒送的裡面挑 $(o_y,o_x)$ 最小的那顆。
- 只做純組合邏輯的選擇器。
    - bitmask 暫存器、`out_valid`/`out_ready` 交握、$o_c$、$t$ 在 SaltConv Part 7 pipeline 無腦版 起的 SaltConv 本體。

## 決策與理由

- 送出順序跟訓練端一致：
    - 同一筆事件的多個 fire 照神經元編號 $o_c\cdot H_{out}W_{out}+o_y\cdot W_{out}+o_x$ 由小到大。硬體外層依序跑 $o_c$，每個 $o_c$ 內比 $(o_y,o_x)$，順序相同。
    - 同一拍不同 bank 的座標 mod $M$ 不同，不會平手。
- 選擇器只收一條待送 mask `pending`，$s\land\text{valid}$ 由上層做：
    - 不合法的候選照算(SaltConv Part 5 膜電位更新)，這個 AND 一定要有。
    - 暫存器存的已經是濾過的值，選擇器再收 valid 是重複的。
- bitmask、交握放 SaltConv 本體：暫存器什麼時候存、存什麼，無腦版跟管線化不同，放在控制那邊，改管線時不用改選擇器介面。
- 找最小用旋轉法，不用比較鍵法(兩種都做了再比)：
    - 窗：
        - 一筆事件在一個 $o_c$ 的候選，在輸出面上框住 $M\times M$ 格，每格在不同 bank。
        - $(o_y,o_x)$ 由小到大就是把窗由左上往右下讀。
    - 窗裡第 $k$ 列(最上面是第 0 列)的 bank 列編號是 $(\texttt{top\_row\_bank}+k)\bmod M$，行同理。
        - 照這個順序做優先權編碼器，第一個 `pending=1` 的就是答案，不比座標。
    - 比較鍵法：$key_j=\{\overline{pending_j},o_y,o_x\}$ 兩兩比較取最小，每層比較器都是 $1+$`OUT_Y_WIDTH`$+$`OUT_X_WIDTH` 位元(走 CARRY8)，成本隨座標位寬、bank 數一起長。
    - 單獨合成(輸入輸出各包一層暫存器、布局繞線後，2026-10-11)：

| 設定 | 比較鍵法 LUT | 旋轉法 LUT | 比較鍵法延遲 | 旋轉法延遲 |
|---|---|---|---|---|
| conv1($M=2$，17×17) | 55 | 17 | 1.98 ns | 1.05 ns |
| conv2($M=2$，9×9) | 46 | 15 | 2.02 ns | 0.99 ns |
| $M=3$，64×64 | 183 | 84 | 4.46 ns | 1.66 ns |
| $M=4$，64×64 | 386 | 147 | 4.84 ns | 3.09 ns |

    - 旋轉法每組都比較少、比較快(LUT 約 1/3~1/2，延遲約一半，不用 CARRY8)。
        - 代價在別的地方：窗左上角的 bank 要從 `CandidateAxis` 接出來(SaltConv Part 6.5 補窗左上角 bank)，管線暫存器每軸多存 $\lceil\log_2 M\rceil$ 位元。
    - 旋轉法 $M=4$ 的最長路徑是 16 個 bank 逐一判斷的優先權鏈(9 層)。
        - 訓練端 conv1、conv2 是 $M=2$。
- 改名 `ConvSpikeSelect`(SaltFC Part 7 spike 挑選 改，原名 `SpikeSelect`)：
    - 跟 `FCSpikeSelect` 配對。
    - 例化名 `spike_select`、testbench `tb_spike_select` 不改。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/conv/ConvSpikeSelect.sv`。
- parameter `OUT_ROWS`、`OUT_COLS`、`KERNEL_SIZE`、`STRIDE`。
- 輸入：`pending[r_y][r_x]`、`out_y`、`out_x`(沿用 `CandidateGrid` 的 unpacked array)、`top_row_bank`、`left_col_bank`。
- 輸出：`found`(有沒有東西可送)、`selected[r_y][r_x]`(one-hot，上層用它清 bit，`found=0` 時全 0)、`selected_y`、`selected_x`。

## 驗證

- testbench `sim_1/new/conv/tb_spike_select.sv`，答案 `scripts/conv/gen_spike_select_ref.py`，腳本 `scripts/conv/run_tb_spike_select.tcl`。
- testbench 例化 RTL 的 `CandidateGrid`(SaltConv Part 6.5 補窗左上角 bank 改)：
    - 窗左上角、`out_y`、`out_x` 由 `CandidateGrid` 依事件座標算出來接進選擇器，一起測到兩個模組的編號規則接得起來。
    - 先比 `CandidateGrid` 的輸出，再比選擇器。
- 答案：
    - 真實的 $(o_y,o_x)$ 用訓練端的候選規則算。
        - 送出順序用訓練端 `salt_core.stream.extract_output_events_conv`(只開 1 個 $o_c$，每批 256 個 case 當不同輸入事件一次算)，編號用 `salt_core.connectivity.conv.unravel_conv_source` 換回座標(SaltFC Part 7 spike 挑選 改，原本腳本自己照 $o_y\cdot W+o_x$ 排)。
    - 每個有候選的 $(y,x)$，合法 bank 的子集合當 `pending`：
        - $2^n\le512$ 時窮舉，否則抽樣。
        - 不合法 bank 的座標填亂數，不能被選到。
    - 腳本對每個座標確認「照窗由上往下、由左往右的順序」跟「依座標排」相同(旋轉法的前提)。
- testbench 每拍比 `found`、`selected`、座標，清掉答案那個 bit 再比下一個，直到全 0。
- 參數組 $(K,S,P,H_{out},W_{out})$：
    - 訓練端 conv1 (3,2,1,17,17)、conv2 (3,2,1,9,9)。
    - $M=3$ (3,1,1,13,11)、$M=3$ 座標 7 位元 (3,1,1,64,64)。
    - $M=4$ (4,1,0,7,5)。
    - $M=3$ 且 $S>1$ (5,2,2,10,7)。
    - $M=1$($S>K$)(1,2,0,4,3)。
    - 1×1 輸出 (3,1,1,1,1)。
- 反向測試要抓到：
    - y 軸不看窗左上角的列編號(一律從 bank 0 開始)。
    - 改成 column-major 掃。
    - 答案檔一個 case 的送出順序對調。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 5 節「spike 輸出與多層串接」：神經元編號、送出順序。
- [電路/convfire挑選.md](../../Concept/電路/convfire挑選.md) 第 2~4 節：為什麼不能照 bank 編號排、窗左上角決定讀的順序、優先權編碼器逐拍的例子。
