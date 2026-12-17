# 串通 PS-PL Part 4 結果送出

狀態：現行

## 範圍

### 這個 Part 在整條路的哪一格

```
SaltConvFCNet 裡：SaltFC ──每寫回一列──▶ ① FCMembraneRegister
                                              │ update_done 那一拍：10 顆 V̂、t
                                              ▼
                                        ② 結果送出模組(這個 Part)
                                              │ AXI-Stream
                                              ▼
                                        ③ DMA ──▶ DDR ──▶ PS 跟答案比對
```

| 方框 | 現況 | 新的更新來了怎麼辦 | 這個 Part |
|---|---|---|---|
| ① `FCMembraneRegister` | 做好了(SaltFC Part 9 膜電位輸出) | 直接蓋掉舊的，只存最新 | 不動 |
| ② 結果送出模組 | 沒做。[FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 3 節有原本的設計 | 原本的設計：正在送就把新的丟掉，只要最新的完整一筆 | 新做，改成每一筆都送 |
| ③ DMA | 做好了(串通 PS-PL Part 2 傳輸上板)，stream 64 位元 | 收不下就拉低 TREADY | 不動 |

### 要解決的

- ② 要把每一次更新都交給 ③：PS 每一筆都跟答案比。
    - 每次都比的理由：跟模擬一樣。最後的結果就是最後一次更新。出錯時看得到從第幾次開始錯。
    - 經 DMA 寫進 DDR，不放結果 BRAM：每次都存進 BRAM 太佔(32 byte × 2048 筆約 15 顆 BRAM36)。DDR 沒有容量問題，之後接相機也能沿用。
- 跑完時多送一筆「結尾」：不是更新結果，是 `ResultSender` 自己數的這筆樣本統計(更新次數、丟筆數)，跟一般更新一樣大，最後一個字帶 TLAST。
    - DMA 收到帶 TLAST 的字才結束這次傳輸，PS 才知道收完了。一般更新都不帶 TLAST。
- 模擬驗證。

### 為什麼 ① 不能直接接 ③

- ① 只在 `update_done` 那一拍保證 10 顆是同一筆，下一拍就可能開始被下一筆改。網路沒有 ready，不能叫它等。
- ② 送得比 ① 出得慢：一筆 32 byte，64 位元一拍送 8 byte，要 4 拍。FC 一筆事件寫 3 列，事件連續來時最快每 3 拍一筆(FC膜電位輸出.md 第 2 節)。③ 也會暫時不收。
- 所以 ② 要先存起來排隊(FIFO)，排滿了只能丟，丟了要數，PS 才知道這次比對不算數。

### 不含

- 產生「這筆樣本跑完了」的電路：條件是網路裡空了(`idle`)，而且最後一筆事件已經進了網路。這個電路還沒有，等網路接上板子時才做(串通 PS-PL Part 5 接網路上板比對)。② 只吃這條線，這個 Part 模擬時由 testbench 給。
- 網路接上板子、PS 的 C 程式跟答案比對：還沒做，同上。

## 決策與理由

### 1 模組的邊界：吃哪些訊號、交出什麼、放哪個資料夾

- 模組 `ResultSender`，放 `SaltNET` 的 `board/`，跟 `EventPlayer` 放一起。
    - 理由：放 `SaltNET` 才能用現有的模擬腳本，跟網路接起來一起模擬。上板專案引用這個檔，不複製。
    - 比過的做法：放上板專案 `SaltBoard/rtl/`，模擬腳本要另外搭。
    - 不放進 `SaltConvFCNet`：網路不綁「送給 PS」這種用法。
- 吃什麼、交出什麼：

| port | 方向 | 是什麼 |
|---|---|---|
| `clk`、`rst_n` | 輸入 | `rst_n` 跟播放器同一條 |
| `update_done`、`membranes`、`update_time` | 輸入 | `SaltConvFCNet` 的同名輸出：一次更新完、10 顆 $\hat V$、$t$ |
| `sample_done` | 輸入 | 這筆樣本跑完了，不會再有更新。這個 Part 模擬時由 testbench 給 |
| `out_valid`、`out_ready`、`out_data`、`out_last` | 輸出、輸入 | 接 DMA 的 `S_AXIS_S2MM` |

- 要 `sample_done` 的理由：DMA 收到 TLAST 才結束傳輸，TLAST 要放在最後一次更新後面。更新之間本來就會空好幾拍，一筆樣本更新幾次也不固定，模組自己看不出哪一次是最後一次。
- 更新次數、丟筆數只放進結尾那一筆，跟著 DMA 寫進 DDR。
    - 比過的做法：另外接 GPIO 給 PS 讀。要多接線，PS 也要多讀一次。

### 2 stream 的字寬、一筆怎麼排進字裡、參數超出 16 格 × 16 位元怎麼辦

- 一個字 128 位元，一筆更新 2 個字(32 byte)。
    - 理由：FC 一筆事件寫 3 列，事件連續來時最快每 3 拍一筆更新。128 位元 2 拍送一筆，比進來快，FIFO 只要接住 DMA 暫時不收的時候。跟 HPC0 同寬。
    - 比過的做法：維持 64 位元，4 拍送一筆，事件密集時 FIFO 越積越多，例：連續 100 筆積 25 筆。256 位元 1 拍送一筆，比 HPC0 寬，沒有多的好處。
    - block design 的 DMA(stream、寫 DDR 那一端)要從 64 改成 128，網路接上板子時改。
- 一筆切成 16 位元的格子：第 0 格 $t$，第 1~2 格編號(第 3 項，32 位元，低 16 位元在第 1 格)，第 3 格起每顆神經元的 $\hat V$ 一格，補成 16 位元有號數，後面補 0 補到整數個字。
    - 第 $i$ 格在這筆的第 $16i$~$16i+15$ 位元。DMA 把字的低位元組寫在較低的位址(串通 PS-PL Part 2 傳輸上板 收回的 64 位元事件跟寫進去的相同)，PS 用 `int16_t` 陣列讀，第 $i$ 個就是第 $i$ 格。
    - 例：$n_{out}=10$ 用 13 格 26 byte，補到 2 個字 32 byte，第 13~15 格是 0。
    - 只要 26 byte，補成 32 byte 不多花：$\hat V$ 照 14 位元緊排是 $16 + 32 + 10 \times 14 = 188$ 位元，一樣要 2 個字。
- 格數跟著 $n_{out}$ 變，$n_{out}$ 不限。$\hat V$ 的位寬 $w$ 或 `TIME_WIDTH` 超過 16 時，elaboration 報錯，不支援。
    - 比過的做法：固定 16 格，$n_{out} \le 15$ 才能用。

### 3 FIFO 存什麼、多深、用哪種記憶體

- 每筆更新帶編號：這筆樣本的第幾次 `update_done`，從 0 開始。
    - 理由：FIFO 滿了會丟。PS 照編號找答案的同一筆比，跳號的就是掉的，掉了也能比收到的那些，不用整筆樣本不比。
    - 不能用 $t$ 認：同一毫秒可能有好幾次更新。
    - `ResultSender` 自己數，`FCMembraneRegister`、網路不改。每次 `update_done` 都加 1，這筆有沒有放進 FIFO 都一樣，所以丟掉的那筆也佔一個編號。
    - 計數器 32 位元，每筆帶完整的 32 位元。結尾的更新次數也是這個計數器。一筆樣本到 $2^{32}$ 次才繞回，不用處理繞回。
    - 比過的做法：每筆只帶低 16 位元，省一格。繞回要 PS 接回去，前提是連續掉的不超過 65535 筆。$n_{out}=10$ 時一筆一樣是 2 個字，省一格沒有好處。
- `ResultSender` 每一個 `update_done` 都要在同一拍接到：同一拍算編號，FIFO 有空位就同一拍寫進去。輸入這一側不能有忙到不收的狀態，慢的只能是送給 DMA 那一側。
    - 理由：`FCMembraneRegister` 只在 `update_done` 那一拍保證 10 顆全是這一筆，下一拍就可能被下一筆蓋掉。$n_{out} \le 4$ 時 FC 只有 1 列，可能每拍都有 `update_done`。
- FIFO 一筆存排好格子的 $t$、編號、$n_{out}$ 顆 $\hat V$(第 2 項的格子，$n_{out}=10$ 時 13 格 208 位元)。補 0 送出時再補。(實作時改)
    - 原本寫的：$t$、編號、$\hat V$ 照原本的位寬緊排存($n_{out}=10$、$w=14$ 時 188 位元)，送出時才排成格子。
    - 改的理由：緊排要在 FIFO 出口把一筆拆回 $t$、編號、$\hat V$ 再排成格子，程式裡同一筆排了兩次。進 FIFO 前排好，出口只要補 0。
    - 代價：一筆多 20 位元。深度 512 時一樣是 3 顆 BRAM36(第 8 項的合成)。深度開大、BRAM 每顆變窄時可能多用，沒有量。
- 深度是參數，預設 512，用 BRAM。上板丟筆數不是 0 再看要不要改 2048。
    - 512 深 × 208 位元是 3 顆 BRAM36(一顆 512 × 72)。
    - DMA 會不會停、停多久，看 PS 裡 DDR 當時多忙，PL 算不出上限。
    - 比過的做法：

| 深度 | 記憶體 | 用量 | 事件最密(每 3 拍一筆)、DMA 完全不收時能撐多久 |
|---|---|---|---|
| 16 | LUT(現有的 `EventFIFO`) | 約 100 顆 LUT(估的) | 48 拍，0.4 µs |
| 512 | BRAM | 3 顆 BRAM36 | 1536 拍，12 µs |
| 2048 | BRAM | 9 顆 BRAM36 | 一筆樣本最多 1972 筆，全部存得下 |

- 比過擋 FC 的輸入、不丟：FIFO 快滿時 `SaltConvFCNet` 不讓轉接模組送進 FC，網路一層一層停下來。網路慢一點算結果不變，深度約 20 多筆就夠。沒有選：要改 `SaltConvFCNet`，帶編號之後丟了也能比。

- FIFO 用 `lib/EventFIFO`，加一個參數選 LUT 或 BRAM，預設 LUT。
    - 選 BRAM 時陣列在 `EventFIFO` 裡自己寫(`ram_style = "block"` 的陣列加讀出暫存器)，讀寫指標、滿、空照用原本的。(實作時改)
        - 原本寫的：陣列換成 `lib/NeuronMemoryArray`。
        - 改的理由：它的內容是通用的 BRAM 陣列，但名字、檔頭都是神經元記憶體，`EventFIFO` 依賴它讀的人看不懂，改它時也會連帶影響 FIFO。它多做的 `keep_hierarchy` 是為了 `READ_LATENCY = 2` 讓第二級併進 BRAM，FIFO 用 1 級用不到。自己寫約 10 行，跟 LUT 版寫法對稱。
        - 比過的做法：`NeuronMemoryArray` 改成通用名字兩邊共用。要動 `NeuronMemory` 跟提到它的文件，超出這個 Part。
    - `SaltConv`、`SaltFC` 例化的照預設，不受影響。
    - 比過的做法：Xilinx 的 XPM FIFO(`xpm_fifo_sync`)。專案的記憶體都自己寫，「權重記憶體改 XPM」也排在延後，不為這一個 FIFO 開先例。
- BRAM 讀出晚 1 拍：`rd_valid` 照 valid/ready 的意思(出口有資料可以拿)，「空了」另外拉一個 port `empty`。(實作時改)
    - 原本寫的：BRAM 版外面看到的行為跟 LUT 版相同，`rd_valid = 1` 那拍資料就在，補一級出口暫存器，它的「有資料」位元接 reset。
    - 實作時看到的：寫進去的那筆下一拍就是頭時(空的時候寫，或剩 1 筆時同時寫、讀)，那一拍 BRAM 還沒讀出它。這一拍裡面有東西(`empty = 0`)，出口卻拿不到。
    - 用 FIFO 判斷「空了」的模組都拿 `!rd_valid` 當空：`SaltConv`、`SaltFC` 的 `idle`(串通 PS-PL Part 3 空了port)，`ResultSender` 的結尾。程式註解寫的意思都是「FIFO 沒有事件」。LUT 版從寫進去到出口沒有延遲，兩個值剛好相等，才一直混著用。
    - 改成：`rd_valid` 在出口拿不到時是 0(照 AXI 的規定)，`empty` 拉成 port，三個模組改看 `empty`。用 FIFO 的模組不用管裡面是 LUT 還是 BRAM。
    - 比過的做法：那一拍另外留一份剛寫進去的資料，從這份拿，`rd_valid` 照樣等於 `!empty`，三個模組不用改。BRAM 版多一筆寬的暫存器跟選擇器(FIFO 一筆多寬就多寬，$n_{out}=10$ 時約 208 個 FF、208 個 LUT，估的)。沒有選：`!rd_valid` 當空是把兩個意思綁在一起，換了實作就要靠額外的電路撐住。
    - `SaltConv`、`SaltFC` 用 LUT 版，`empty` 就是原本的 `!rd_valid`，電路不變：Part 3 的 testbench 重跑，整條網路改前、改後合成比資源(第 8 項)。
- 接法：

| `EventFIFO` 的 port | `ResultSender` 接什麼 |
|---|---|
| `wr_valid` | `update_done` |
| `wr_data` | $t$、編號、$n_{out}$ 顆 $\hat V$ 排成格子(實作時改) |
| `wr_ready` | 0 是滿了：這一筆丟掉，丟筆數 +1 |
| `rd_valid`、`rd_data` | 有一筆在等送，切成字、補 0 送給 DMA |
| `rd_ready` | 這一筆的最後一個字被 DMA 收下那一拍拉 1 |
| `empty` | 1 是 FIFO 裡的更新都送完了：可以送結尾(第 5 項) |

### 4 FIFO 滿了丟哪一筆、丟筆怎麼數

- FIFO 滿了丟新來的：那一拍 `wr_ready = 0`，寫不進去的就是這一筆。
    - 不能丟最舊的：最舊那筆可能正在送給 DMA，送到一半不能抽掉。其他舊的在 BRAM 中間，不能單獨抽掉一筆。
- 丟筆數 32 位元，跟更新次數的計數器一樣寬，放進結尾那一筆。
- ② 原本的設計([FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 3 節)是 1 格送出暫存器、送的時候來的丟掉、只要最新。這個 Part 每筆都要比對，改成排進 FIFO、帶編號、滿了丟新的。Concept 那一節照這個 Part 改。

### 5 結尾那一筆：什麼時候送、放什麼、怎麼保證排在所有更新後面

- `sample_done` 變 1 之後，等 FIFO 裡的更新全部送完才送結尾。結尾不經過 FIFO，不會因為 FIFO 滿被丟。
    - 一定排在所有更新後面：`sample_done` 的條件裡有網路空了(`idle`，含這一拍沒有 `update_done`)，之後不會再有更新。FIFO 送空時，所有更新都送出去了。
    - 送空看 FIFO 的 `empty`，不看 `rd_valid`：BRAM 版剛寫進去的那筆，下一拍 `rd_valid = 0` 但還在 FIFO 裡(第 3 項)。(實作時改)
    - 一筆樣本只送一次：`sample_done` 跑完之後一直是 1，要記已經送過了。
- 內容：跟一般更新一樣大($n_{out}=10$ 時 2 個字)。最後一個字 `out_last = 1`，一般更新的字都是 0。

| 格 | 放什麼 |
|---|---|
| 0~1 | 更新次數，32 位元(第 3 項的計數器) |
| 2~3 | 丟筆數，32 位元 |
| 其他 | 0 |

- PS 看位置認出結尾：DMA 收完回報總共收了幾 byte，最後 32 byte 是結尾。不放標記：一般更新每一格什麼值都可能有，放了也分不開。
- PS 拿來核對：收到的更新筆數加丟筆數，等於更新次數。

### 6 reset、一筆樣本的開始跟結束

- `rst_n` 接每筆樣本的 reset(GPIO 通道 1 位元 0)，跟播放器、網路同一條，不接系統 reset(`pl_resetn0`)。
    - 理由：計數、FIFO 每筆樣本都要從頭來。兩個 reset 分開的原因見串通 PS-PL Part 2 傳輸上板 第 5 條。
    - 剛載入 PL 時系統 reset 把 GPIO 清成 0，`ResultSender` 停在 reset，等 PS 放開。
- reset 清：FIFO 的讀寫指標、滿、空，更新次數、丟筆數，`trailer_sent`，送出的狀態(送到第幾個字、`out_valid`)。
    - FIFO 的陣列不清：`empty = 1` 時讀不到舊的。陣列放進有 reset 的 `always_ff` 推不出記憶體(`EventFIFO` 檔頭)，BRAM 也不能一拍清完。
    - BRAM 版記「頭那筆讀出來了沒」的位元不清：reset 後 `empty = 1`，`rd_valid` 一定是 0。reset 後第一次寫一定寫進空的 FIFO，會把它重新設好。(實作時改)
- `trailer_sent`：1 位元暫存器，結尾最後一個字被 DMA 收下那一拍設 1。是 1 時不再送結尾。沒有它的話，`sample_done` 一直是 1，結尾會一直重送。
- 正常時 reset 前上一筆的結尾已經被 DMA 收下，`out_valid = 0`，reset 不會切到正在送的字。出錯時(例：2 秒逾時)可能送到一半被 reset，PS 照串通 PS-PL Part 2 傳輸上板 第 9 條 reset DMA，收到一半的整個丟掉。
- 整筆樣本一次更新都沒有，照樣送結尾，更新次數是 0。不然 DMA 收不到 TLAST，PS 只能等逾時，看不出是沒更新還是壞了。
- 上層保證 `sample_done` 之後不會再有 `update_done`，不符合時行為不保證。

### 7 驗證：接整條網路還是單獨測、怎麼逼出 FIFO 滿

- `ResultSender` 單獨測，情境、參數在驗證段。
    - 理由：現在的網路最快每 3 拍一次更新，$n_{out}$ 固定 10，造不出每拍都有更新、$n_{out} = 4$ 或 20、一次更新都沒有這幾種情況。`ResultSender` 只看 `update_done` 那一拍的值，資料真的還是隨機的沒有差別。
- `EventFIFO` 的 BRAM 版用現有的 `tb_event_fifo` 加參數組。

### 8 合成量哪個時脈

- `ResultSender` 單獨合成(FIFO 用 BRAM、深度 512，$n_{out}=10$、$w=14$)：
    - 8 ns：上板跑 125 MHz，布局繞線後餘裕 $\ge 0$ 才通過。
    - 4.8 ns：網路的目標，只記錄。之後板子要拉到 200 MHz，先知道會不會卡在它。
    - $w = 14$ 是繞回版，兩版裡最寬的。
- 整條網路，`EventFIFO` 改前、改後各合成一次：conv、FC 用的是預設的 LUT 版，確認電路沒變。

## 實作規則

### 檔案

| 檔案 | 是什麼 |
|---|---|
| `SaltNET.srcs/sources_1/new/lib/EventFIFO.sv` | 加 parameter `USE_BRAM`、輸出 port `empty` |
| `SaltNET.srcs/sources_1/new/conv/SaltConv.sv`、`fc/SaltFC.sv` | `idle` 裡的 `!fifo_read_valid` 改成 FIFO 的 `empty`(實作時加) |
| `SaltNET.srcs/sim_1/new/` 底下 `SaltConv`、`SaltFC`、整條網路的 testbench | 當「FIFO 空了」「清除期間 FIFO 有事件」用的 `dut.fifo_read_valid` 改成 `dut.fifo_empty`。讀 FIFO 頭那筆的資料、涵蓋統計的「下一筆可以拿」照用 `rd_valid`(實作時加) |
| `SaltNET.srcs/sources_1/new/board/ResultSender.sv` | 新模組 |
| `SaltNET.srcs/sim_1/new/lib/tb_event_fifo.sv`、`scripts/lib/run_tb_event_fifo.tcl` | 加 BRAM 的參數組、每拍比 `empty`、兩個情境 |
| `SaltNET.srcs/sim_1/new/board/tb_result_sender.sv`、`scripts/board/run_tb_result_sender.tcl` | `ResultSender` 單獨測 |
| `scripts/board/synth_result_sender.tcl` | `ResultSender` 單獨合成，照 `synth_common.tcl` |

- 整條網路的改前、改後合成用現有的 `scripts/net/synth_salt_conv_fc_net.tcl`。

### `EventFIFO` 加 BRAM 選項

- parameter `USE_BRAM`：0 用 LUT(預設，現在的寫法不動)，1 用 BRAM。
- 輸出 port `empty`：FIFO 裡一筆都沒有。兩版都是原本的 `empty` 暫存器。要判斷 FIFO 空了的模組看它，不看 `rd_valid`。(實作時改)
- 兩版都一樣的：`rd_valid = 1` 那拍 `rd_data` 就有效，pop 之前不變，`rd_valid` 拉起來後 pop 之前不掉，存得滿 `DEPTH` 筆，`wr_ready = !full`。
- `rd_valid`：(實作時改)
    - LUT 版：`!empty`。
    - BRAM 版：頭那筆是上一拍才寫進去的，這拍 0(BRAM 還沒讀出)，其他時候 `!empty`。
- `USE_BRAM = 1`：
    - 陣列：`ram_style = "block"`，寫入、讀出暫存器各一個沒有 reset 的 `always_ff`，讀出 1 拍(實作時改)。讀寫指標、`full`、`empty` 照用原本的。
    - 每拍送讀位址：這拍過後的讀指標(這拍 pop 就是下一格)，下一拍讀出的就是那時的頭。
    - 1 位元暫存器記頭那筆讀出來了沒：這拍寫進去的就是下一拍的頭(寫的位址等於這拍過後的讀指標)時是 0，其他時候 1。不接 reset(第 6 項)。(實作時改)
    - 陣列內容不 reset。
- 檔頭「之後深度開大換 BRAM 時……」那句改成現在的寫法。

### `ResultSender` 的 parameter

| parameter | 預設 | 是什麼 |
|---|---|---|
| `OUT_NEURONS` | 10 | $n_{out}$ |
| `MEMBRANE_WIDTH` | 14 | $\hat V$ 的位寬 $w$ |
| `TIME_WIDTH` | 16 | $t$ 的位寬 |
| `FIFO_DEPTH` | 512 | |
| `FIFO_USE_BRAM` | 1 | 傳給 `EventFIFO` 的 `USE_BRAM` |

- localparam：
    - 一格 16 位元，一個字 128 位元。
    - 一筆的格數 $= 3 + n_{out}$：$t$ 1 格、編號 2 格、$\hat V$ $n_{out}$ 格。
    - 一筆的字數 $= \lceil (3 + n_{out}) \times 16 / 128 \rceil$。$n_{out} = 10$ 時 2。
    - FIFO 一筆的位寬 $= (3 + n_{out}) \times 16$，不跟 `TIME_WIDTH`、$w$ 變。(實作時改，原本是 `TIME_WIDTH` $+ 32 + n_{out} \times w$)
- `MEMBRANE_WIDTH` 或 `TIME_WIDTH` 超過 16 時報錯：照其他模組的寫法，`initial` 裡 `$fatal`。(實作時改)

### port

| port | 方向 | 位寬 | 是什麼 |
|---|---|---|---|
| `clk` | 輸入 | 1 | |
| `rst_n` | 輸入 | 1 | active-low，非同步觸發、同步釋放 |
| `update_done` | 輸入 | 1 | 一筆更新完，接 `SaltConvFCNet` |
| `membranes` | 輸入 | `OUT_NEURONS` × `MEMBRANE_WIDTH` | 第 $i$ 顆在第 $iw$ 到 $(i+1)w-1$ 位元，跟 `SaltConvFCNet` 相同 |
| `update_time` | 輸入 | `TIME_WIDTH` | |
| `sample_done` | 輸入 | 1 | 這筆樣本跑完了，不會再有更新 |
| `out_valid` | 輸出 | 1 | |
| `out_ready` | 輸入 | 1 | |
| `out_data` | 輸出 | 128 | |
| `out_last` | 輸出 | 1 | 結尾的最後一個字是 1 |

### 一筆怎麼拼

- 一般更新，第 $i$ 格在這筆的第 $16i$~$16i+15$ 位元，第 $k$ 個字是第 $128k$~$128k+127$ 位元：

| 格 | 放什麼 |
|---|---|
| 0 | $t$，前面補 0 |
| 1 | 編號的低 16 位元 |
| 2 | 編號的高 16 位元 |
| $3 + i$ | 第 $i$ 顆的 $\hat V$，補成 16 位元有號數(高位補符號位元) |
| 其他 | 0 |

- 結尾：

| 格 | 放什麼 |
|---|---|
| 0~1 | 更新次數(低 16 位元在第 0 格) |
| 2~3 | 丟筆數(低 16 位元在第 2 格) |
| 其他 | 0 |

### 每拍做什麼

- 收(輸入那側，每拍都收，沒有忙的狀態)：
    - `update_done = 1` 那拍：更新次數加 1。
    - FIFO 有空位(`wr_ready = 1`)：同一拍排成格子寫進 FIFO，編號是更新次數加 1 之前的值。(實作時改)
    - FIFO 滿了：不寫，丟筆數加 1。
- 送一般更新：
    - FIFO 有一筆(`rd_valid = 1`)：`out_valid = 1`，`out_data` 是這筆補 0 後的第 `word_index` 個字，`out_last = 0`。
    - 被收下(`out_valid && out_ready`)：不是最後一個字，`word_index` 加 1。是最後一個字，`word_index` 歸 0，同一拍 `rd_ready = 1`，FIFO 換下一筆。
    - FIFO 出口在 pop 之前不變，`out_valid` 期間 `out_data` 不變。
- 送結尾：
    - `sample_done = 1`、FIFO 空(`empty = 1`，實作時改)、`trailer_sent = 0` 時，一個字一個字送結尾，最後一個字 `out_last = 1`。
    - 最後一個字被收下那拍 `trailer_sent = 1`。之後不再送。
- reset 清：FIFO 的指標、`full`、`empty`，更新次數、丟筆數，`word_index`、`trailer_sent`。(實作時改)
- 上層保證 `sample_done` 之後沒有 `update_done`，不符合時行為不保證。

## 驗證

### `EventFIFO`

- `run_tb_event_fifo.tcl` 的參數組加 `USE_BRAM = 1`，原本的 LUT 組照跑。
- 每拍比 `rd_valid`、`empty`、`wr_ready`，期待值照上面的規則算：`empty` 看 testbench 的 queue 空不空，BRAM 版頭那筆上一拍才寫進去時 `rd_valid = 0`。(實作時改)
- 讀的步驟(`pop_n`)改成讀到真的讀出幾筆為止：BRAM 版有幾拍 `rd_valid = 0`。(實作時加)
- `tb_event_fifo` 加兩個情境：
    - 寫到滿再讀到空。
    - 讀寫到一半 reset，之後不能吐出 reset 前的資料。防 reset 漏清指標、空滿。(實作時改)

### `ResultSender` 單獨測(`tb_result_sender`)

- testbench 自己造 `update_done`、隨機的 $\hat V$、$t$、`sample_done`，DMA 那側照情境擋。參考是 testbench 裡的 queue：每次 `update_done` 記下這筆的值跟編號。

- 哪幾筆該丟，testbench 照規則算：寫之前 FIFO 裡已經有 `FIFO_DEPTH` 筆就丟。一筆的最後一個字被收下才減 1。收到的每一筆跟「該收到的」queue 最前面那筆逐欄比。任何深度都比得出丟錯哪一筆。(實作時加)

| 情境 | 應該 | 在防 |
|---|---|---|
| 更新稀疏，DMA 一直收 | 每筆都收到，編號連續，丟筆數 0 | 漏抄、格子排錯 |
| 每拍都有 `update_done` | 每一個都抄到。深度 512 編號不跳，深度 4 丟的跟規則算的相同 | 輸入那側漏接 |
| DMA 擋很久，先塞 `FIFO_DEPTH` 筆再多 4 筆 | 滿了丟新的：丟筆數 4，丟的是最後 4 筆，收到的筆數加丟筆數等於更新次數 | 丟錯筆、丟了沒數 |
| `sample_done` 時 FIFO 還有東西 | 更新全部送完才送結尾。含一筆更新的下一拍就 `sample_done`(BRAM 版這拍 `rd_valid = 0` 但 FIFO 不空) | 結尾插隊，TLAST 太早 |
| `sample_done` 一直是 1 | 結尾只送一次 | 沒有 `trailer_sent` |
| 一次更新都沒有 | 照樣送結尾，更新次數 0 | DMA 等不到 TLAST |
| 送到一半 reset | reset 後重新開始，不吐舊的 | reset 漏清 |

- 參數：`OUT_NEURONS` 跑 10、4(FC 只有 1 列)、20(超過 16 格)，`FIFO_USE_BRAM` 0、1，`FIFO_DEPTH` 4、512(實作時改：原本只有一個情境設 4，同一支 testbench 只有一個 DUT，改成每個情境兩種深度都跑)，共 12 組。$\hat V$ 的值包含 $w$ 位元有號數的最大、最小值，檢查補符號位元。

### 每個情境都查

- 每拍檢查 AXI 的規則：`out_valid` 拉起來後被收下之前不能掉，`out_data`、`out_last` 不能變。
- 只有結尾的最後一個字 `out_last = 1`。
- 每一個 `update_done` 都數到：結尾的更新次數等於 testbench 數到的 `update_done` 次數。

### 反向測試(要 FAIL，跑完還原)

| 改壞什麼 | 預期哪支、哪個情境抓到 |
|---|---|
| 丟的時候不加丟筆數 | `tb_result_sender` DMA 擋很久、FIFO 設 4 那個情境：收到加丟筆數不等於更新次數 |
| 丟的時候編號不加 1 | 同上：收到的編號跟 testbench 記的那筆對不上 |
| 結尾不等 FIFO 送空就送 | `sample_done` 時 FIFO 還有東西那組：結尾後面還有更新 |
| 拿掉 `trailer_sent` | `sample_done` 一直是 1 那組：結尾送了不只一次 |
| `EventFIFO` BRAM 版 `rd_valid` 照用 `!empty`(不等頭那筆讀出)(實作時改) | `tb_event_fifo` `USE_BRAM = 1`：寫進空的 FIFO 下一拍 `rd_valid` 不符、讀出的不是剛寫的 |
| `ResultSender` 結尾條件看 `!rd_valid` 不看 `empty`(實作時加) | `tb_result_sender` `FIFO_USE_BRAM = 1`，一筆更新的下一拍就 `sample_done`：結尾插到那筆前面 |

### 合成

| 量什麼 | 時脈 | 通過條件 |
|---|---|---|
| `ResultSender`(`FIFO_USE_BRAM = 1`、深度 512，$n_{out}=10$、$w=14$)，`synth_result_sender.tcl` | 8 ns | 布局繞線後餘裕 $\ge 0$ |
| 同上 | 4.8 ns | 只記錄 |
| 整條網路，`EventFIFO` 改前、改後(含 `SaltConv`、`SaltFC` 的 `idle` 改看 `empty`)，`synth_salt_conv_fc_net.tcl` 繞回、飽和兩版，開 `stale_clear` | 4.8 ns | 合成後 LUT、FF、BRAM 不變 |

- 用到 `SaltConv`、`SaltFC` 的模擬腳本重跑：`run_tb_salt_conv.tcl`、`run_tb_salt_fc.tcl`、`run_tb_salt_fc_no_spike.tcl`、`run_tb_salt_fc_stale_clear.tcl`、`run_tb_salt_conv_net.tcl`、`run_tb_salt_conv_fc_net.tcl`。`idle` 改看 `empty`，testbench 的判斷也改看它。(實作時加)

- 數字寫進 Record。

## 概念

- 接 PS 為什麼每筆都抄、AXI-Stream 的限制：[FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 3 節。
