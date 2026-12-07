# SaltFC Part 8 pipeline 整合

狀態：部分規則被後面的 Part 改過

## 範圍

- 把 SaltFC Part 3~7 的模組接成完整的 `SaltFC`：
    - 一筆事件 $(\text{src},t)$ 從第 0 列做到第 $n_{row}-1$ 列，一拍一列。
    - 含讀取延遲 $R$、計算拆級 $C$、列重疊 `OVERLAP`、讀寫衝突、spike 送出跟停住。
- 照 SaltFC 的段落分 6 步寫，每步給使用者看內容跟設計想法，確認才進下一步。
    - 先做不 fire，再加 fire。
- 不含膜電位輸出(SaltFC Part 9 膜電位輸出)。

## 決策與理由

- 直接寫最終的管線($R$、$C$、`OVERLAP` 參數、讀寫衝突)，不像 SaltConv 從無腦版一步一步做：conv 那樣做是因為每一步都要量划不划算，這些 conv 已經量過(SaltConv Part 8.1、8.2、8.3、8.x)，FC 照 conv 的結論寫。
- SaltFC 段號 0~5：SaltConv 的第 3 段(下一個 $o_c$ 碰到哪些神經元)FC 沒有，管線位置起比 SaltConv 少一。
- 推進規則跟 conv 相同，$o_c$ 換成列：
    - 這一拍做完 bitmask 變空就推進到下一列。
    - 最後一列的下一列是下一筆事件的第 0 列。
- 每一列帶自己的時間：送讀位址那一拍把 $t$、$t_{last}$、$y\cdot n_{col}$ 跟著這一列往後帶，算、送出都用這一列自己帶的值。
    - 列重疊時，同一拍管線前後段可能是不同筆事件的列。
        - 從時間暫存器拿會用到下一筆的 $t$(例：E1 的 $t=40$、上一筆 35，E2 的 $t=43$，算 E1 最後一列時暫存器已經換成 $(43,40)$，得到 $\Delta t=3$，應該是 5)。
    - 另一種做法是舊事件的列全部算完才讀新事件，每筆事件多等 $L-1$ 拍，換事件時列重疊就沒效果，不採用。
- 兩個時間暫存器(這筆事件的 $t$、上一筆的 $t$)換事件時一起往後推一格，要 reset：conv 的 $t_{last}$ 存在神經元記憶體裡跟著清除歸 0，FC 的存在暫存器。
- 門檻兩種並存，參數 `SHARED_THRESHOLD`(1：整層一個)：
    - 起因：
        - 訓練端中間層固定 per-channel，FC 的 channel 就是輸出神經元，每顆的步長 $s_i$ 不同，整數門檻 $\hat v_{th}[i]=\operatorname{round}(v_{th}/s_i\cdot2^{f_V})$ 每顆不同。
        - per-tensor 整層一個 $s$，整數門檻只有一個。訓練端 `LayerQuantSpec.per_channel` 本來就逐層，只是 config 只開放輸出層選。
    - 每顆一個：門檻 BRAM。
    - 整層一個：編譯期常數，不用 BRAM、沒有讀取延遲要對齊。
    - 參數名放在量化行為那組，conv、FC 同名。
        - SaltConv 也要對稱(列在 TODO 延後「SaltConv 門檻加整層一個參數」)。
    - 整層一個時的門檻檔先自己假設(訓練端還沒改)：只有一行，$w$ 位元二補數，$\lceil w/4\rceil$ 個 hex 字元，跟 conv 門檻檔一行的格式相同。
- 每顆一個門檻時，門檻 BRAM 比 $\hat V$ 晚一拍讀：
    - 門檻在計算第 2 級(位置 $L$)才比，$C=2$ 時那一列到位置 1 才用它帶的 $y$ 讀，$R$ 拍後剛好到位置 $L$。
    - $C=1$ 時跟 $\hat V$ 同一拍讀。
    - 比過另外兩種讀法，三種都不影響管線延遲：
        - 跟 $\hat V$ 同一拍讀、讀取延遲設 $L$：多一級讀出暫存器，上限 $n_{col}\cdot w$ 個 FF。
        - 讀取延遲 $R$、SaltFC 另寫一級暫存器：FF 一樣多，還多一段要對齊停住。
        - 晚一拍讀不多暫存器，代價只有門檻 BRAM 的讀位址、讀取開關跟另外兩顆不同，所以選它。
    - 第 6 步做完後，把「同一拍讀、讀取延遲 $L$」也合成一次來比(訓練端輸出層形狀 1296 → 10、$n_{col}=4$，$R=2,C=2$ 重疊，4.8 ns 布局繞線各一次，2026-11-05)：
        - WNS 繞回 +0.502、飽和 +0.473。
            - 現行的是 +0.368、+0.453(數字在同號 Record)。兩種的最長路徑都不經過門檻，差在單次布局的變動內。
        - LUT 幾乎相同，多 8 個 FF：
            - 多的那一級只留 8 位元，因為門檻檔只有 3 列，合成後門檻 BRAM 的 56 根輸出腳只接了 8 根。
            - 多的 FF 跟門檻內容、列數有關。
        - 從門檻 BRAM 出來最緊的路徑：現行 +2.590、+0.839，另一種 +1.648、+1.233，都不是最長路徑。
        - 現行的讀法不比較差，不換。
- 留不重疊模式(`OVERLAP = 0`)，照 SaltConv 兩種並存：
    - 不重疊時位置 $1\sim L-1$ 還有列就不讀(`wait_previous_row`)。
    - 不看位置 $L$，那一列這拍處理得完，下一列同一拍就能讀。
- 讀寫衝突：
    - 前後兩筆事件的同一列，在寫回之前讀會讀到舊值。
    - 下一列是新事件的第 0 列，而上一筆事件的第 0 列還在位置 $1\sim L$(停住的拍子也算)，就不讀(`read_conflict`)。
    - 什麼時候會撞：
        - 重疊時 $n_{row}\le L$。
        - 不重疊時只有 $n_{row}=1$。只在 $n_{row}\le L$ 時產生這段電路。
    - 不照通用寫法(拿每個位置的列號跟下一列比)：
        - `read_row` 經過「從 FIFO 拿還是同一筆事件」的選擇，比較器接在它後面再接到讀取開關，讀位址那條路徑變長(就是 TODO 延後「縮短讀位址路徑」那條)。
        - 只比第 0 列用「位置上的列是不是 0」加 `next_from_fifo`，行為跟通用規則相同。
    - 停住的拍子位置 $L$ 那一列其實已經寫回，照樣等是為了只留一套規則，$n_{row}=1$、上一筆 $k\ge2$ 時多 1 拍。
        - 跟 SaltConv 相同。
    - 不採用轉送：轉送的選擇器接在「讀出 → 算」這條最長的路徑上。
- 最後一列空位置的遮罩 `column_valid[x]`：
    - 前 `LAST_ROW_COLUMNS` 行是常數 1，後面的行是「位置 $L$ 那一列不是最後一列」。
    - 跟 $y\cdot n_{col}+x<n_{out}$ 等價，各行共用一個比較，整除時沒有邏輯。跟 spike 做 AND 放在第 5 段挑 fire 的地方。
- $\hat V$ 整列寫回，空位置算出來的值照寫，不另外寫 0：
    - 行跟行獨立，碰不到真的神經元。
    - 膜電位輸出的空位置沒有意義。
    - 整層 testbench 只比 $n_{out}$ 顆。
- 命名：
    - $y\cdot n_{col}$ 叫 `row_base`(`start` 範圍太廣)。
    - SaltFC 內部的 $\text{src}$ 叫 `src`(`fifo_src`、`event_src`、`read_src`)，`neuron` 只指這一層的神經元。
    - port `in_neuron` 不改。
- 這段期間的零星工作：
    - 訓練端 11-04 改了 API(`round_mode` 搬進每層 `QuantizedLayerParams`、`QuantBackend()` 不帶參數、`load_quantized` 不回傳 `round_mode`)：`gen_salt_conv_ref.py`、`gen_salt_fc_ref.py` 跟著改，重產的答案檔跟 HEAD 逐 byte 相同。
    - 輸出層 per-tensor(訓練端實驗 E，conv per-channel、輸出層 per-tensor，繞回版)的 `.mem` 匯出到 `sources_1/mem/best_val50_b7_fa6_fv0_round_pc_clip100_wrap_g1_out-pt/`($n_{col}=4$)：conv 的 6 個檔跟 per-channel 版相同，只有 `out_weight.mem` 不同。
    - 測試用哪個量化資料夾只寫在 `SaltNET/scripts/quant_versions.txt`(`wrap`、`saturate` 兩行)，答案腳本(`scripts/quant_versions.py`)、`run_tb_*.tcl` 跟合成腳本(`scripts/quant_versions.tcl`)都讀它，換權重只改這個檔。
        - 原本 9 支腳本各自寫死。`wrap` 指 per-tensor 那個資料夾，`saturate` 維持 per-channel(`..._saturate_iv9-11-11`)。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/fc/SaltFC.sv`，照事件流程分段：

| 段 | 內容 |
|---|---|
| 0 | 共用控制的宣告(第 5 段算，前面就要用) |
| 1 | 清除、輸入 FIFO、事件暫存器 $\text{src}$、兩個時間暫存器(`event_time`、`event_last_time`) |
| 2 | 列計數 $y$、$y\cdot n_{col}$ 累加(`last_read_row`、`last_read_row_base` 一起更新)、下一列從 FIFO 還是事件暫存器拿、BRAM 讀取開關。下一列是新事件時 $t_{last}$ 取 `event_time`(時間暫存器這拍結束才推進) |
| 3 | 管線位置 $1..L$ 帶 $y$、$y\cdot n_{col}$、$t$、$t_{last}$、valid。算的那一拍 |
| 4 | 三顆記憶體、1 份 `DecayLookup`、每行的 generate 區塊(切段、`NeuronUpdate`、最後一列空位置的遮罩) |
| 5 | 不重疊時等前一列、讀寫衝突、`read_next_row`。spike 輸出、停住 |

- 位置 $R$ 用這一列帶的 $t$、$t_{last}$ 算 $\Delta t$、衰減碼(計算第 1 級)。
    - 位置 $L$ 計算第 2 級、寫回、比門檻、挑 fire、送出。
- spike 輸出(`SPIKE_OUTPUT = 1`)：
    - `pending` $=$ 算的那一拍 ? `spike && column_valid` ：`bitmask` → `FCSpikeSelect` → 送出交握 → `pending_left` 存回 bitmask。
    - `stall` 只看個數(`pending_any`、`pending_multiple`)，同 SaltConv Part 8.x oc 重疊與時序改善。`SPIKE_OUTPUT = 0` 那一支 `stall` 固定 0。
- 整層一個門檻：讀進大小 1 的陣列，複製 $n_{col}$ 份接到每一行。
- 拍數(`out_ready` 一直 1)：
    - 一列占重疊 $\max(1,k)$、不重疊 $(L-1)+\max(1,k)$。
    - 一筆事件最少 $\max(n_{row},\ L+1)$ 拍($n_{row}\le L$ 時被讀寫衝突擋)。

## 驗證

- 第 1~4 步只確認 elaborate(non-project `synth_design -rtl`，不碰 `.xpr`)：控制訊號到第 5 步才驅動，模擬沒有意義。
- 第 5 步(不 fire)整層模擬 `sim_1/new/fc/tb_salt_fc_no_spike.sv`，答案 `scripts/fc/gen_salt_fc_ref.py`，腳本 `scripts/fc/run_tb_salt_fc_no_spike.tcl`：
    - 答案照 SaltConv：
        - 訓練端 salt 的整數版網路(官方)跟逐筆迴圈(`decay_lookup` + `neuron_update`)互相比對(遷移到新訓練端 改)。
        - 官方 `v_final` 有 catch-up，逐筆迴圈補上同一步對上後，testbench 比 catch-up 之前的 $\hat V$。拍數、檔名常數、`signed_range`、`write_lines` import `gen_salt_conv_ref.py`。
        - 權重檔、衰減表檔用 `scripts/fpga_export.py` 的 `fc_weight_lines`、`decay_lines` 寫，跟答案一起放 `sim_1/new/fc/ref/`。
    - 訓練端輸出層：
        - 繞回($w=14$)、飽和($w=11$)× $n_{col}=4$、10。
        - 輸入是 test 前 10 筆經訓練端 conv1 → conv2 的輸出，換成 $\text{src}=o_c\cdot H_{out}W_{out}+o_y\cdot W_{out}+o_x$。
    - 人工參數 $(n_{in},n_{out},n_{col})$：
        - (7,10,3)、(7,10,4)、(5,3,4)、(7,5,1)、(1,1,1)。
        - 量化行為變化 `ROUND`、`SATURATE`、小 $w$、一組 $f_V>0$。
        - 事件時間含第一筆 $t=0$、同一毫秒、間隔超過 $\Delta t_{\max}$。
    - 每組跑 7 種 $(R,C,\text{OVERLAP})$。
    - testbench 單一 `initial`，上游一直有事件。
        - 樣本結束比 $n_{out}$ 顆最後的 $\hat V$(階層路徑讀 BRAM)、最後的 `event_time`、拍數。
        - 每拍比讀出的 $\hat V$、權重寬字等於記憶體內容(讀到還沒寫回的舊值當拍抓到)。
    - 反向測試要抓到：
        - 讀寫衝突永遠不擋($n_{row}=1$ 的組全部 FAIL，$n_{row}=3$ 只有 R2C2 重疊($L=3$)FAIL，$n_{row}\ge4$ 碰不到)。
        - `DecayLookup` 改接時間暫存器、不用位置 $R$ 帶的 $t$、$t_{last}$(只有 $R=2$ 重疊、而且沒被讀寫衝突隔開的組 FAIL)。
- 第 6 步(fire)：
    - `gen_salt_fc_ref.py` 加 7 組會 fire 的人工參數(排在最後，不 fire 那幾組抽到的亂數不變)：
        - 每顆一個門檻 4 組、整層一個 3 組，涵蓋 $n_{col}=1、3、4、8$(2 的次方接位元)、$n_{row}=1$、最後一列不滿、$f_V>0$、truncate、飽和。門檻大多壓低。
        - 最後一列權重取絕對值、用低門檻(換事件那一拍被擋才碰得到)。
        - $n_{row}=1$ 照 conv $OC=1$ 的做法累積幾筆才 fire。檔名多 `_SH<0|1>`。
        - 答案檔第一行的涵蓋同 conv(`stall_last_of_oc` 換成 `stall_last_of_row`)。
    - `tb_salt_fc_common.svh` + `tb_salt_fc_ready_{high,random,burst,alternate}.sv`，照 conv 四支。
        - FC 另外比 `event_time`、每顆一個門檻時算的那一拍門檻讀出值等於門檻 ROM。腳本 `scripts/fc/run_tb_salt_fc.tcl`，7 組 × 7 種 $(R,C,\text{OVERLAP})$，要求的涵蓋項目都要碰到。
    - 反向測試要抓到：
        - `compute_cycle` 不看 `pipe_held`(停住的拍子再寫回一次)。
        - `pending_left` 不看是不是送成功(沒送成也清掉)。
        - BRAM 輸出暫存器停住時照樣推進(只有 $R=2,C=2$ 重疊會 FAIL：$C=1$ 時停住的列已經算完，不重疊時後面沒有列，只有重疊 + $C=2$ 時位置 $R$ 那一列正在算第 1 級，資料被換掉)。
- 換量化資料夾：
    - `wrap` 指到 per-tensor 那個資料夾後，FC 的訓練端參數組重產只有繞回版那 6 個檔變了。
    - $n_{col}=4$ 時腳本寫的權重檔、衰減表檔要跟匯出的 `out_*.mem` 相同。
    - conv、lib、net 的答案重產跟 HEAD 逐 byte 相同。

## 概念

- [電路/SaltFC管線.md](../../Concept/電路/SaltFC管線.md) 第 3~7 節：無腦版到管線化的逐拍表、每一列帶自己的時間、列重疊、讀寫衝突跟一筆事件的拍數下限。
