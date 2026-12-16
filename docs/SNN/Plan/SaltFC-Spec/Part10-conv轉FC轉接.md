# SaltFC Part 10 conv 轉 FC 轉接

狀態：部分規則被後面的 Part 改過

## 範圍

- conv2(`SaltConv`)送出 `out_channel`($o_c$)、`out_y`($o_y$)、`out_x`($o_x$)、`out_time`($t$)，SaltFC 收 `in_neuron`($\text{src}$)、`in_time`($t$)。
    - 轉接模組換成 $\text{src}$，$t$ 原封不動。
- 只單獨測轉接模組。
    - 接上 conv2、SaltFC 跑資料在 SaltFC Part 11 整條網路比對。

## 決策與理由

- 換算跟訓練端攤平順序一樣：
    $$
    \text{src}=o_c\cdot H_{out}W_{out}+o_y\cdot W_{out}+o_x
    \qquad
    n_{in}=OC\cdot H_{out}W_{out}
    $$
    $H_{out}$、$W_{out}$、$OC$ 是上一層 conv 的輸出面大小、輸出 channel 數(訓練端 conv2 輸出 16 channel、$9\times9$，$n_{in}=1296$)。
- 層跟層之間的格式在寫進下一層的 FIFO 之前換好：
    - 每一層在自己的輸入端例化一份 `lib/EventFIFO`，不是放在兩層中間的獨立模組、也不分 conv 版、FC 版。
    - conv → conv、FC → FC 直接接線，conv → FC 經過轉接模組。
- 轉接模組放在 SaltFC 輸入 FIFO 的寫入端之前(`conv 輸出 → 暫存器 → 換算 → 輸入 FIFO`)，不放在 FIFO 讀出端：FIFO 最前面那筆直接用來算讀位址，換算接在那裡會拉長這條路徑，而且 SaltFC 就要知道上一層是 conv。
- 轉接模組由上層例化，不算 conv 層或 FC 層內部。
- 名字 `ConvToFCAdapter`，放 `fc/`：輸出的 $\text{src}$ 是 FC 的輸入格式，同 `FCMembraneRegister`。之後 `EvtDecoder → conv1` 的轉接模組套同一條規則(放下游那一層的資料夾)，放 `conv/`、取名照同一個格式。
- 參數只給 conv 的輸出形狀 `IN_CHANNELS`、`IN_ROWS`、`IN_COLS` 跟 `TIME_WIDTH`。
    - 座標位寬、`OUT_NEURONS`($n_{in}$)、`OUT_NEURON_WIDTH` 是 `localparam`，跟 SaltConv、SaltFC 同一套公式(數量大於 1 取 $\lceil\log_2\rceil$，否則 1)。上層把同一組形狀傳給三個模組，位寬就對得上。
    - 代價是公式在三個模組各寫一份。位寬開成 parameter 的做法沒採用：上游一定是 SaltConv，多開只多了寫錯的機會。
- port 同名直接接：
    - 輸入用 conv 輸入的名字(`in_x`、`in_y`、`in_channel`、`in_time`)，接 conv 的 `out_*`。
    - 輸出用 FC 輸出的名字(`out_neuron`、`out_time`)，接 SaltFC 的 `in_*`。
    - 多一個輸出 `idle`：暫存器裡沒有事件(串通 PS-PL Part 3 空了port 加)。
- 只做暫存器版(conv 輸出先存一級事件暫存器，下一拍換算)，不做成參數。跟純組合邏輯版(conv 的座標同一拍直接換算寫進 FIFO，valid、ready 原樣傳)比過：conv2 → 轉接模組 → SaltFC，訓練端形狀，兩層 $R=2,C=2$ 重疊，乘法 DSP 套 `DONT_TOUCH`，4.8 ns 布局繞線各一次(2026-11-09，斜線前是繞回、後是飽和)：

| 版本 | WNS | conv2 → 暫存器 | 暫存器 → FIFO | conv2 → FIFO | 反壓 | LUT(合成後) | FF(合成後) | 每筆多幾拍 |
|---|---|---|---|---|---|---|---|---|
| 暫存器 | +0.333 / +0.379 | +0.953 / +0.848 | +2.143 / +2.171 | — | +1.674 / +2.367 | 848 / 849 | 488 / 476 | 1 |
| 純組合邏輯 | +0.274 / +0.408 | — | — | +0.486 / +0.408 | +1.490 / +1.669 | 842 / 843 | 459 / 447 | 0 |

    - 純組合邏輯省下的 29 個 FF(座標 12 + $t$ 16 + valid 1)、1 拍(4.8 ns，跟 ms 單位的時間戳記比可以忽略)用不到，飽和版的跨層路徑還會變成整個設計最緊的地方(conv2 乘法 DSP → 挑選 → 換算 → FIFO，座標從 conv2 出來已經是時脈後 2.7~2.9 ns，換算再花 1.4~1.5 ns)。
    - 照之前層外小電路只選一種的慣例(最接近的是 SaltFC Part 9 膜電位輸出 的輸出暫存器)。
- 座標、$t$ 的寫入開關維持「conv 有送而且 ready 是 1」：改成只看 ready，這段時序只多約 0.1~0.2 ns(跟布局變動差不多)，沒資料的拍子 28 個 FF 會跟著翻轉。
- 不加 skid buffer：給 conv 的 ready 同一拍看 SaltFC 的 `in_ready`(經過轉接模組的 1 級 LUT)，這條反壓路徑餘裕 +1.674、+2.367，不是最長路徑。
- 乘加不用 DSP：常數乘法合成成 LUT 加進位鏈。「乘加放進 DSP」的版本沒有量。

## 實作規則

- 檔案：
    - `SaltNET/SaltNET.srcs/sources_1/new/fc/ConvToFCAdapter.sv`，照事件流程分兩段：1 事件進來(事件暫存器、給 conv 的 ready)。
    - 2 換算、送出。
- `in_ready = !event_valid || out_ready`：
    - 暫存器空的，或下游這拍收。
    - 每拍都能收一筆，每筆 spike 晚 1 拍。
- `event_valid` 在 `in_ready` 時更新成 `in_valid`，要 reset。
    - 座標、$t$ 在 `in_valid && in_ready` 時寫，沒有 reset。
- `out_valid` 就是 `event_valid`，`out_neuron` 從存的座標算，`out_time` 是存的 $t$。

## 驗證

- elaborate(non-project `synth_design -rtl`)各組形狀都要展開、port 位寬正確(例：$16\times9\times9$ 座標各 4 位元、$\text{src}$ 11 位元，全部是 1 時 $\text{src}$ 1 位元)。
    - `-lint` 0 則訊息。
- 答案 `scripts/fc/gen_conv_to_fc_adapter_ref.py`：
    - 用 `reference_model.unravel_conv_source`(來源編號 $c\cdot H\cdot W+y\cdot W+x$ 拆回座標，也就是訓練端攤平順序的定義)(遷移到新訓練端 改)把 $0\sim n_{in}-1$ 每個 $\text{src}$ 拆成座標，每個 $\text{src}$ 放兩次、順序打亂。
    - 另外用 numpy `ravel_multi_index` 攤平回去，跟 $\text{src}$ 相同才寫檔。$t$ 不遞減、可以重複，含 0 跟 $2^{16}-1$。腳本也確認兩個量化資料夾的 conv2 輸出都是 $16\times9\times9$、輸出層 $n_{in}$ 都是 1296。
- 參數組 $(OC,H_{out},W_{out})$，`TIME_WIDTH = 16`：
    - 訓練端 (16,9,9)。
    - 都不是 2 的次方、列數跟行數不同 (3,5,7)。
    - 都是 2 的次方 (4,4,8)。
    - 只有一個 channel (1,9,9)。
    - 只有一列 (5,1,6)。
    - 只有一行 (6,5,1)。
    - (1,1,1)。
- testbench 只例化轉接模組，上游(conv)、下游(SaltFC 的輸入)都是 testbench。
    - `tb_conv_to_fc_adapter_common.svh` + `_ready_high.sv`(上游每拍送、下游一直收)、`_ready_random.sv`(兩邊各一半機率)。
    - 腳本 `scripts/fc/run_tb_conv_to_fc_adapter.tcl`。
    - 照答案檔順序送座標，沒被收下就維持。
        - 記一份「收進來、還沒送出去」的清單，每拍比 `out_valid` 等於清單不空、`out_valid=1` 時 `out_neuron`、`out_time` 等於清單第一筆(下游不收的拍子也比)、`in_ready` 等於「清單空的或下游這拍收」。
        - 送完多跑 3 拍、比總筆數。
    - `ready_high` 的拍數是「事件數 + 1 + 結尾 3 拍」，每拍過一筆、剛好晚 1 拍。
- 反向測試要抓到：
    - 列、行的乘數對調(列數跟行數不同的組 FAIL，只有一列的分不出來)。
    - ready 只看「暫存器空的」(實際會卡死：`event_valid` 也只在 ready 是 1 時更新，裝進一筆之後 ready 永遠是 0)。
    - ready 固定 1(下游不收時暫存器被蓋掉)。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 5 節「spike 往下一層送」：conv 接 FC 時座標換成編號。
