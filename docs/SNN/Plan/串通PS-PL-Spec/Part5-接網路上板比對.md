# 串通 PS-PL Part 5 接網路上板比對

狀態：現行

## 範圍

### 這個 Part 在整條路的哪一格

```
PC：輸入檔、答案檔 ──scp──▶ PS(C 程式)
PS ──▶ 輸入 BRAM ──▶ ① EventPlayer ──64 位元事件、last──▶ ② MicrosecondToMillisecond
        ──▶ ③ 接線(x、y、極性、t、last) ──▶ ④ SaltConvFCNet
        ──update_done、V̂、t──▶ ⑤ ResultSender ──128 位元──▶ ⑥ DMA ──▶ DDR ──▶ ⑦ PS 比對
④ idle + ③ 的「last 被 conv1 收下」──▶ ⑧ sample_done ──▶ ⑤
```

| 方框 | 現況 | 這個 Part |
|---|---|---|
| ① `EventPlayer` | 做好了(串通 PS-PL Part 1 播放器)，上板驗過(串通 PS-PL Part 2 傳輸上板) | 不動。`out_last` 原本接 DMA 的 TLAST，改成跟著事件往後送 |
| ② `MicrosecondToMillisecond` | 做好了、測過(時間處理 T1 µs 換 ms)，還沒接過任何東西 | 接上。`last` 跟 $x$、$y$、極性一起放進 `in_payload` |
| ③ 接線 | 沒有 | 新做，放在串接模組(第 4-1 項)。事件字裡的 $x$、$y$、極性接到網路的 `in_x`、`in_y`、`in_channel`，$x$、$y$ 從 11 位元接低 6 位元 |
| ④ `SaltConvFCNet` | 模擬、合成做過，沒上過板 | 接進串接模組(第 4-1 項) |
| ⑤ `ResultSender` | 做好了(串通 PS-PL Part 4 結果送出)，只單獨模擬過 | 接上。`sample_done` 從 Part 4 的 testbench 給，改成 ⑧ 產生 |
| ⑥ DMA | 做好了(串通 PS-PL Part 2 傳輸上板)，stream 64 位元 | 改成 128 位元(串通 PS-PL Part 4 結果送出 第 2 項留到這個 Part 改) |
| ⑦ PS C 程式 | `transfer_test` 只比收回來的跟寫進去的相同 | 新的比對：照編號找答案、認出結尾、核對丟筆數 |
| ⑧ 判斷跑完 | 電路沒有 | 新做，放在串接模組(第 2 項、第 4-1 項) |

### 要解決的

- 整條網路 `SaltConvFCNet` 在 KV260 上跑，結果跟訓練端逐位元相同。
- 上板前先整串模擬：① 到 ⑤ 全接，DMA 那側隨機擋到丟筆。
- 樣本：N-MNIST test 前 10 筆，繞回、飽和兩版各跑一次。

### 為什麼現在接不起來

- 播放器送出整個 64 位元事件字，網路的輸入是分開的欄位，µs 要先換成 ms。
- 沒有 `sample_done`：`ResultSender` 不送結尾，DMA 收不到 TLAST，PS 只能等逾時。
- DMA 的 stream 64 位元，`ResultSender` 送出 128 位元。
- `SaltBoard` 專案只引用 `EventPlayer`。網路的 RTL、權重跟衰減表的 `.mem` 沒加進來，繞回、飽和兩版的 `.mem`、參數不同。
- 整串沒模擬過。網路包進 block design 跑 125 MHz，時序、資源沒量過。上板出錯時分不出是哪一格。
- PC 端沒有 32 byte 格式的答案檔，PS 沒有比對它的程式。

### 不含

- 接相機、`EvtDecoder`、跟相機之間的時脈跟反壓：事件輸入、系統整合。
- 乘 $s_i$、argmax：直接比 $\hat V$。
- 時脈拉到 200 MHz。
- `SaltConv`、`SaltFC` 開放 `FIFO_USE_BRAM`：網路照用 LUT 版，搬到 TODO 延後(第 3 項)。

## 決策與理由

### 1 事件欄位怎麼對到網路的輸入

- 直接接線，沒有要選的做法：播放器到網路傳的都是 $(x, y, c, t)$，只有位寬不同。

| 欄位 | 事件字裡 | 網路的輸入 | 接法 |
|---|---|---|---|
| $x$ | 位元 56~46，11 位元 | `in_x`，6 位元 | 接低 6 位元 |
| $y$ | 位元 45~35，11 位元 | `in_y`，6 位元 | 接低 6 位元 |
| $c$ | 位元 34，極性，1 位元 | `in_channel`，1 位元 | 直接接 |
| $t$ | 位元 33~0，µs，34 位元 | `in_time`，ms，16 位元 | 經過 `MicrosecondToMillisecond` |

- 座標只接低 6 位元，前提是座標在 0~33：產生輸入檔的腳本寫檔前已經跟訓練端讀出來的 $x$、$y$ 比過。

### 2 判斷跑完的電路放哪

- `sample_done`(`ResultSender` 的輸入)= 「帶 last 的那筆被 conv1 收下」AND `idle`(`SaltConvFCNet` 的輸出，串通 PS-PL Part 3 空了port)。
- 不能只看 `idle`：兩筆事件中間的空檔 `idle` 也是 1。
    - 例：第 1 筆 5 ms、第 2 筆 6 ms，125 MHz 下相隔 125,000 拍。網路幾十拍就算完第 1 筆，剩下的拍子 `idle` 都是 1，只看 `idle` 的話第 1 筆算完就送結尾。
- 「帶 last 的那筆被 conv1 收下」：
    - 播放器的 `out_last` 放進 `MicrosecondToMillisecond` 的 payload，跟著事件一級一級往後推。
    - conv1 收下(`in_valid && in_ready`)帶 last 的那筆時，1 位元暫存器設 1，`rst_n` 時清 0。
    - 跟整條網路 testbench 的定義相同：`in_index == in_count`，最後一筆被網路收下。
    - 不用播放器的 `send_done`：它在最後一筆被 µs 換 ms 收下的下一拍就變 1，事件還在 µs 換 ms 的暫存器裡(輸入暫存器加 3 級乘積暫存器)。這時網路是空的，會判成跑完。
    - 不把 `send_done` 延後固定拍數：conv1 的 `in_ready = 0` 時 µs 換 ms 整條停住，事件在裡面待幾拍不固定。
- 寫在第 4-1 項的串接模組裡，跟第 1 項的接線放一起：一個暫存器加一個 AND。(第 4-1 項改)
    - 原本寫的：寫在頂層 `SaltBoardTop`。
    - 改的理由：`SaltBoardTop` 裡有 block design，testbench 例化不了，寫在那裡整串模擬就跑不到它(第 4-1 項)。
    - 不單獨開模組：電路只有幾行，整串模擬一定經過它。錯了的話結尾會插在更新前面或不送，整串模擬看得出來。單獨開要多一份 testbench，換來的檢查整串模擬都有。

### 3 `SaltConv`、`SaltFC` 開放 `FIFO_USE_BRAM`

- 不在這個 Part 做，網路的 FIFO 照用 LUT 版(預設)，搬到 TODO 延後。
    - 起因：串通 PS-PL Part 4 結果送出 給 `EventFIFO` 加了 `USE_BRAM`，網路層之間應該也能選。
    - 不做的理由：上板用不到。網路忙時播放器會等，不丟事件，FIFO 用哪種、多深都不影響結果。
- 之後做時要改的地方(列問題時查到的)：
    - RTL：`SaltConv`、`SaltFC` 加 parameter 傳給 `EventFIFO`，`SaltConvFCNet`、`SaltConvNet` 每層往下傳。`idle` 已經看 `fifo_empty`，拿下一筆看 `fifo_read_valid`，BRAM 版晚 1 拍拿到，結果不變。
    - `tb_salt_conv_fc_net_common`、`tb_salt_fc_stale_clear` 找最舊事件時間用 `dut.fifo_read_valid`：BRAM 版寫進空 FIFO 的下一拍是 0，事件其實在 FIFO 裡，這一拍會漏看，前提不成立時可能沒報。要改。
    - `tb_salt_conv`、`tb_salt_fc` 比讀位址：比的是 DUT 送讀位址的順序，不是預測第幾拍送，看起來不受影響，要用 BRAM 版跑過確認。
    - 涵蓋統計的「下一筆在 FIFO」照用 `rd_valid`(串通 PS-PL Part 4 結果送出 定的)，不改。
    - 完整測試加 BRAM 版的參數組。

### 4 上板前的整串模擬

- 上板前在模擬裡把 ①~⑤ 接起來跑 10 筆樣本，結果跟答案比。
    - 理由：每個模組都單獨測過，沒有接在一起跑過。上板出錯時只看得到 PS 收到什麼，分不出是哪一格。
- 分四個小項：4-1 模擬的對象，4-2 跟什麼比、讀哪些檔，4-3 DMA 那側怎麼擋，4-4 播放器的 $k$。

#### 4-1 模擬的對象

- `board/` 開一個串接模組，`SaltBoardTop` 只接 block design 跟它。名字在實作規則定。

```
SaltBoardTop
├─ block design(PS、GPIO、BRAM、DMA)
└─ 串接模組 ← 整串模擬的 DUT
    ├─ EventPlayer → MicrosecondToMillisecond → SaltConvFCNet → ResultSender
    ├─ 第 1 項的接線
    └─ 第 2 項的判斷跑完
```

- testbench 例化串接模組，自己扮演輸入 BRAM(陣列，讀出 1 拍，跟 `tb_event_player` 相同)跟 DMA(拉 `out_ready`)。
- 理由：block design 不模擬(串通 PS-PL Part 2 傳輸上板：PS、DMA 要另外搭 Xilinx 的模擬模型，工很大)，testbench 例化不了 `SaltBoardTop`。接線、判斷跑完放在串接模組，模擬測到的跟上板跑的是同一份。
- 比過的做法：testbench 自己把四個模組接起來，`SaltBoardTop` 也接一次。接線寫兩份，上板那份沒模擬過，抄錯了模擬照樣過。

#### 4-2 跟什麼比、讀哪些檔

- 比兩個位置：

```
輸入檔(µs) → [播放器 → µs 換 ms → 接線] → 網路 → [ResultSender] → 出口
                                    ▲比對 1                           ▲比對 2
```

| 位置 | 比什麼 | 抓什麼錯 |
|---|---|---|
| 比對 1：網路入口 | conv1 收下的第 $i$ 筆 $(x, y, c, t)$ 等於輸入檔第 $i$ 筆換算的值，$t = \lfloor t_{\mu s}/1000 \rfloor$，testbench 自己算 | 接線、µs 換 ms 錯，看得到錯在哪一筆 |
| 比對 2：`ResultSender` 出口 | 每一筆的編號、$t$、$n_{out}$ 顆 $\hat V$ 照順序跟答案比，結尾的更新次數、丟筆數 | 判斷跑完錯(結尾插隊或沒送)、`ResultSender` 接錯 |

- 比對 1 的理由：只比出口也抓得到錯，但分不出錯在網路前面還是後面。比對 1 由 testbench 從輸入檔算，不用另外的答案。
- 模擬跟上板讀同一份檔：
    - 輸入檔：串通 PS-PL Part 2 傳輸上板 產生的 10 筆 µs 輸入檔。
    - 答案檔：第 7 項給 PS 用的那份，格式在第 7 項定。
    - 理由：檔案產生錯了，模擬就抓得到，上板時不用再懷疑檔案。跟串通 PS-PL Part 2 傳輸上板「上板跟模擬讀同一份」相同。

#### 4-3 DMA 那側怎麼擋

- 上板時 DMA 會不會擋、擋多久，看 PS 當時讀寫 DDR 多忙，PL 算不出來。模擬由 testbench 擋。
- 三種情況，每種都跑 10 筆樣本、繞回飽和兩版：

| 情況 | DMA 怎麼收 | 應該看到 | 在確認什麼 |
|---|---|---|---|
| 一直收 | 每拍都收 | 丟筆數 0，每一筆跟答案相同 | 基本情況 |
| 隨機收 | 每拍一半機率收 | 收到的每一筆跟答案裡同編號的相同。有沒有丟看更新多密，不保證 | DMA 時收時不收，資料不亂 |
| 擋到丟筆 | 樣本跑完(`sample_done`)之前完全不收，之後才收 | 收到編號 0 到 $\min(\text{更新次數}, 512) - 1$，每筆跟答案裡同編號的相同。收到筆數加丟筆數等於更新次數 | 一定丟筆(更新超過 512 次的樣本)。結尾等 FIFO 送空才送，不插隊 |

- 擋到丟筆的理由：Part 說明寫「隨機擋到丟筆」，只靠隨機收不保證會丟。
- 為什麼串通 PS-PL Part 4 結果送出 單獨測過還要再測：那裡的更新是 testbench 造的。這裡是網路真正的更新節奏碰上 DMA 擋，確認判斷跑完跟結尾的先後。照編號找答案的比法也是第 8 項 PS 的比法，先在模擬跑過。

#### 4-4 播放器的 $k$

- $k = 1$：10 筆樣本、繞回飽和兩版、4-3 的三種情況全跑。
- $k = 125$：第 0 筆樣本、繞回版、DMA 一直收，跑一次。跟上板的設定相同。
- 理由：
    - $k$ 不影響結果(網路只用事件帶的時間，SaltFC Part 11 整條網路比對 兩種餵法比同一份答案都通過)，只影響模擬跑多久。
    - 參考 `tb_salt_conv_fc_net_input_high`：10 筆約 40 萬拍跑 9 秒。10 筆樣本加起來約 2 秒(µs 換算)，$k = 1$ 約 200 萬拍，一次最多約 1 分鐘。$k = 125$ 約 2.5 億拍，一次最多約 1.5 小時，6 次最多約 9 小時(估的，空檔不算網路，實際較快)。
    - 判斷跑完怕的「空檔被當成跑完」，$k = 1$ 就碰得到(1 ms 是 1000 拍，網路幾十拍算完一筆)。網路收不下、播放器等、last 跟著那筆停住，$k = 1$ 常發生，$k = 125$ 幾乎碰不到。
    - $k = 125$ 多的只有空檔是真實長度，跑一筆確認跟上板相同的設定。一筆最長 307 ms，約 3,800 萬拍，最多約 15 分鐘(估的)。
    - 繞回版：$\hat V$ 位寬 14，兩版裡最寬(同串通 PS-PL Part 4 結果送出 第 8 項)。
- 比過的做法：$k = 125$ 配縮短的輸入。答案是整筆算的，沒記哪次更新是哪個輸入事件造成的，切不出要比到哪，要另外產生答案。跑一筆完整樣本測到的一樣，不用多產生檔案。

### 5 block design 改哪些

- DMA 的 stream(`c_s_axis_s2mm_tdata_width`)、寫 DDR 那一端(`c_m_axi_s2mm_data_width`)從 64 改成 128。
    - 理由：`ResultSender` 一個字 128 位元(串通 PS-PL Part 4 結果送出 第 2 項)。寫 DDR 那一端跟 `S_AXI_HPC0_FPD` 同寬，中間不用轉換。
    - 「stream 128、寫 DDR 那端維持 64」Xilinx 允不允許沒查到文件，沒有列成選項。
    - 長度不用改：一筆樣本最多約 63 KB(1972 筆 × 32 byte 加結尾)，長度暫存器 26 位元、接收區 1 MB 都夠。
- GPIO 通道 2 從 1 位元改成 3 位元：

| 位元 | 放什麼 |
|---|---|
| 0 | `send_done`(照串通 PS-PL Part 2 傳輸上板) |
| 1 | `last_accepted`：帶 last 的那筆被 conv1 收下(第 2 項的暫存器) |
| 2 | `idle`：`SaltConvFCNet` 空了 |

- 理由：2 秒逾時時 PS 讀這 3 位元，分得出卡在哪一段。`sample_done` 是位元 1、2 AND 起來，不另外拉。

| `send_done` | `last_accepted` | `idle` | 卡在哪 |
|---|---|---|---|
| 0 | — | — | 播放器沒送完，網路一直不收 |
| 1 | 0 | — | 最後一筆還沒進網路(卡在 µs 換 ms) |
| 1 | 1 | 0 | 網路一直在算 |
| 1 | 1 | 1 | 網路判定跑完，卡在 `ResultSender` 或 DMA |

- 狀態不放進 DMA 送的資料：卡住時結尾送不出來，DMA 收不到 TLAST，PS 看不到完整的資料。GPIO 隨時讀得到。
- GPIO 通道 1、輸入 BRAM、各 IP 的位址照串通 PS-PL Part 2 傳輸上板，不改。

### 6 繞回、飽和兩版怎麼切

- 兩版各出一個 bitstream：建置腳本多一個參數選版本。上板跑完一版，PS 卸載、載入另一個 bitstream 再跑。
- 兩版的電路不同，執行中切不了：

| | 繞回版 | 飽和版 |
|---|---|---|
| 膜電位位寬(conv1 / conv2 / FC) | 12 / 14 / 14 | 9 / 11 / 11 |
| 超出範圍 | 繞回 | 卡在最大或最小值 |
| `.mem` | `quant_versions.txt` 的 `wrap` | `quant_versions.txt` 的 `saturate` |

- 理由：串接模組維持一個網路，跟之後接相機的樣子相同。
- 比過的做法：一個 bitstream 放兩個網路，GPIO 多一位元選哪一個。資源夠(一個網路約 2,000 LUT、12.5 顆 BRAM、12 顆 DSP，時間處理 T5 開STALE_CLEAR量測)，但串接模組要多一組切換電路跟它的驗證，接相機時要拆掉，省下的只是載入一次 bitstream。
- 其他網路參數照整條網路模擬的目標設定(`run_tb_salt_conv_fc_net.tcl` 每筆樣本 reset 的那幾組)：$R=2$、$C=2$ 重疊，FC 一列 4 顆，FIFO 深度 16，`STALE_CLEAR = 0`，`TIME_WIDTH = 16`。
    - 理由：這組設定用同一批 10 筆樣本比對過答案。每筆樣本開始都 reset，一筆最長 307 ms，16 位元的時間不會繞回，用不到掃描。
- 參數只寫在一個地方，整條網路模擬、整串模擬、上板建置腳本都從那裡讀，不各抄一份。

### 7 PC 產生的輸入檔、答案檔

- 輸入檔：用串通 PS-PL Part 2 傳輸上板 產生的 10 筆(`event_player_nmnist_k125.txt`、`event_player_nmnist<i>_k125.txt`，$i = 1 \sim 9$)，不另外產生。
    - 整串模擬讀同一份，$k$ 用 testbench 設的(第 4-4 項)，不用檔案裡的 `cycles_per_us`。只為了 $k$ 不同再產生一份，模擬跟上板就不是讀同一份檔。
- 答案檔：從整條網路的答案檔(`salt_conv_fc_net_SAT<0|1>.txt`)抽出 `fc_update` 行，一筆樣本一個文字檔，繞回、飽和兩版共 20 個。
    - 一行一次更新：$t$ 跟 $n_{out}$ 顆 $\hat V$，十進位。
    - 不寫編號：第 $n$ 行就是編號 $n$。PS 用 DDR 裡每一筆的編號找答案的第幾行，丟筆時跳過的行就是丟掉的。
    - 理由：比錯時本來就要把 $t$、$\hat V$ 拆開印，文字檔打開就能對照。整串模擬的 testbench 也讀這份。
    - 比過的做法：
        - 轉成跟 DMA 送回來相同的 32 byte 二進位。比對最直接，但檔案要用工具才看得到數字。
        - 直接用整條網路的答案檔。不用轉，但一個約 33 MB，大部分是 PS 用不到的行(conv 每一次寫回)。

### 8 PS C 程式的比對

- 新寫 `SaltBoard/software/net_test.c`，`transfer_test` 從目前版本拿掉。
    - 理由：`transfer_test` 測播放器直接接 DMA 那條路，Part 5 之後板子上沒有這條路，新的 bitstream 跑不了。要再跑得連建置腳本回到串通 PS-PL Part 2 傳輸上板 的 commit，C 程式也跟著回去。
    - 開 `/dev/mem`、GPIO、DMA、u-dma-buf、讀輸入檔這些搬進 `net_test.c`，只剩一支程式用，不拆共用檔。
    - 跑一筆樣本的步驟照串通 PS-PL Part 2 傳輸上板 第 9 條。
- 照 DDR 裡每一筆的編號找答案檔的第幾行比(第 7 項)。
- 丟筆不算錯，列出來：DMA 會不會擋看 PS 當時多忙，控制不了，編號就是用來容忍跳號。
- 算 FAIL 的只有：
    - 收到的某一筆跟答案那一行不同。
    - 筆數對不上：收到筆數 + 丟筆數 ≠ 更新次數，或更新次數 ≠ 答案行數。
    - 2 秒內 DMA 沒完成，或 DMA 狀態有錯誤位元。
    - GPIO 通道 2 讀到的跟該有的不同(上板時加)：放開 reset 後 10 ms 內沒讀到 `send_done 0 last_accepted 0 idle 1`，整筆樣本沒讀過一次 `idle` 0，或 DMA 完成後不是 1、1、1。
        - 理由：第一次上板時只有 `nodma` 讀過 GPIO 通道 2，讀到 1、1、1，三條線接反或卡在 1 都分不出來。放開 reset 後網路先清神經元記憶體(一拍清一個位址，這段 `idle` 0)，清完才是 0、0、1。跑的時候網路忙，`idle` 會是 0。結尾在 `sample_done` 之後才送，DMA 完成時三個都是 1。
        - 抓得到：任一條卡在 0 或 1，`idle` 跟另外兩條其中一條對調。
        - 抓不到：`send_done` 跟 `last_accepted` 對調。兩條差幾拍(µs 換 ms 的級數)就一起變 1，PS 讀一次 GPIO 比這慢。對調只會讓逾時時「卡在哪一段」講錯，不影響比對。
- 每筆樣本印一行：收到幾筆、丟幾筆、更新幾次、答案幾行、比錯幾筆，接 `PASS` 或 `FAIL`。
    - 比錯時印第一筆錯的編號、答案、實際值，收到的整塊存成檔。
    - 逾時時印 GPIO 通道 2 的 3 位元(第 5 項)跟 DMA 狀態暫存器。
- 全部樣本 `PASS` 才印 `ALL PASS`，有 FAIL 時程式回傳非 0。
- 反向測試用 `--inject`，不改程式碼：

| `--inject` | 弄壞什麼 | 預期 | 在確認什麼 |
|---|---|---|---|
| `flip` | 比對前把答案某一行的某顆 $\hat V$ 翻一個位元 | 那筆 FAIL，印出編號、答案、實際值 | 比對真的有在比 |
| `drop` | 比對前拿掉收到的某一筆，結尾的丟筆數加 1 | `PASS`，印出丟 1 筆 | 容忍跳號：照編號找到對的行 |
| `lose` | 比對前拿掉收到的某一筆，丟筆數不改 | FAIL，筆數對不上 | 筆數檢查抓得到少收 |
| `count` | GPIO 的 $N$ 寫成 $\lfloor N/2 \rfloor$ | FAIL，更新次數 ≠ 答案行數 | 網路少吃事件時抓得到 |
| `nodma` | 不給 DMA 接收區(跳過寫位址、長度) | 2 秒逾時 FAIL，GPIO 通道 2 是 1、1、1 | 第 5 項的 3 位元分得出卡在哪 |

- `drop` 是唯一預期 `PASS` 的一項，跟 `lose` 一對。真的丟筆上板逼不出來，在第 4-3 項擋到丟筆測過。
- `count` 寫成 $\lfloor N/2 \rfloor$(寫實作規則時改)：
    - 原本寫的：$N - 1$。
    - 改的理由：少吃最後一筆時，那一筆不一定讓 conv2 送出事件，FC 可能一次更新都不少，結果跟答案完全相同，照規則是 `PASS`，反向測試抓不到東西。少吃一半，只要後半段的事件有造成更新，更新次數就一定變少。產生答案檔的腳本檢查每筆樣本最後一次更新的 $t$ 大於第 $\lfloor N/2 \rfloor - 1$ 筆事件的 $t$：時間不倒退，所以最後一次更新是後半段的事件造成的。
- 串通 PS-PL Part 2 傳輸上板 的 spec(C 程式、block design 的 DMA 寬度、GPIO 通道 2)實作時照 workflow 1.3 標「串通 PS-PL Part 5 接網路上板比對 改」。

### 9 合成、時序的通過條件

- 繞回、飽和兩個 bitstream 各跑一次布局繞線，8 ns 下 setup、hold 餘裕都 $\ge 0$，兩個都過才上板。
    - hold 也列：串通 PS-PL Part 2 傳輸上板 的 hold 餘裕只有 +0.011(AXI Interconnect)。
- Record 寫：setup、hold 餘裕，最長路徑經過哪裡。資源依模組分開列(block design、播放器、µs 換 ms、網路、`ResultSender`)，跟各自單獨合成的數字對照。
- 不量串接模組在 4.8 ns：拉到 200 MHz 在這個 Part 的不含裡。
- 網路的 `idle` 是組合邏輯(串通 PS-PL Part 3 空了port：只往頂層走，不在網路的關鍵路徑上)，這個 Part 接進判斷跑完、`ResultSender`、GPIO。8 ns 的報告裡它成了最長路徑的話，Record 寫出來。

## 實作規則

### 檔案

| 檔案 | 是什麼 |
|---|---|
| `SaltNET/SaltNET.srcs/sources_1/new/board/BoardChain.sv` | 串接模組(第 4-1 項)：播放器 → µs 換 ms → 接線 → 網路 → `ResultSender`，加判斷跑完 |
| `SaltNET/scripts/net/salt_conv_fc_net_params.tcl` | 網路參數的目標設定、兩版的資料檔，唯一的一份(第 6 項) |
| `SaltNET/scripts/net/run_tb_salt_conv_fc_net.tcl`、`synth_salt_conv_fc_net.tcl` | 改讀上面那份，產生的 generic 跟改前是同一組 |
| `SaltNET/SaltNET.srcs/sim_1/new/board/tb_board_chain_common.svh` | 整串模擬共用的部分 |
| `SaltNET/SaltNET.srcs/sim_1/new/board/tb_board_chain_dma_ready.sv`、`_dma_random.sv`、`_dma_block.sv` | 第 4-3 項的三種情況，一種一支 |
| `SaltNET/scripts/board/run_tb_board_chain.tcl` | 整串模擬腳本 |
| `SaltNET/scripts/board/gen_board_net_answer.py` | 從整條網路的答案檔抽出答案檔、寫情境清單(第 7 項) |
| `SaltBoard/rtl/SaltBoardTop.sv` | 改成 block design 接 `BoardChain` |
| `SaltBoard/scripts/create_project.tcl` | DMA 128 位元、GPIO 通道 2 3 位元、加 SaltNET 的 RTL |
| `SaltBoard/scripts/build_bitstream.tcl` | 多一個參數選版本，帶入網路參數 |
| `SaltBoard/app_bundle/load-salt-board.sh` | 多一個參數選載入哪一版 |
| `SaltBoard/software/net_test.c`、`Makefile` | PS 的 C 程式(第 8 項)，`transfer_test.c` 拿掉 |

- 不進 git：`net_test` 執行檔、`salt-board-<版本>.bit.bin`、`SaltBoard/software/cases/` 裡新產生的答案檔跟清單(整個資料夾本來就不進 git)。`.gitignore` 各寫一行註明怎麼產生，拿掉 `transfer_test`、`salt-board.bit.bin` 那兩行。
- Tcl 只用 ASCII。

### `BoardChain` 的 parameter

| parameter | 預設 | 是什麼 |
|---|---|---|
| `SaltConvFCNet` 的全部 parameter | 跟 `SaltConvFCNet` 相同 | 原樣往下傳 |
| `ADDR_WIDTH` | 11 | 播放器、輸入 BRAM 的位址位寬 |
| `PLAYER_READ_LATENCY` | 1 | 輸入 BRAM 讀出幾拍，給播放器的 `READ_LATENCY`(網路的 `READ_LATENCY` 是另一個) |
| `PRODUCT_STAGES` | 3 | µs 換 ms 乘法後幾級 |
| `RESULT_FIFO_DEPTH` | 512 | `ResultSender` 的 `FIFO_DEPTH` |
| `RESULT_FIFO_USE_BRAM` | 1 | `ResultSender` 的 `FIFO_USE_BRAM` |

- elaboration 檢查(`initial` 裡 `$fatal`)：`IN_CHANNELS` 不是 2(極性 1 位元)、`IN_COLS` 或 `IN_ROWS` 超過 2048(事件字的座標 11 位元)。

### `BoardChain` 的 port

| port | 方向 | 位寬 | 接到 |
|---|---|---|---|
| `clk`、`rst_n` | 輸入 | 1 | `rst_n` 是每筆樣本的 reset，播放器、µs 換 ms、網路、`ResultSender`、`last_accepted` 共用 |
| `start`、`event_count`、`cycles_per_us` | 輸入 | 1、`ADDR_WIDTH`、8 | 播放器 |
| `bram_enable`、`bram_addr`、`bram_word` | 輸出、輸出、輸入 | 1、`ADDR_WIDTH`、64 | 播放器，`bram_addr` 以格為單位 |
| `out_valid`、`out_ready`、`out_data`、`out_last` | 輸出、輸入、輸出、輸出 | 1、1、128、1 | `ResultSender` |
| `send_done`、`last_accepted`、`idle` | 輸出 | 1 | GPIO 通道 2(第 5 項) |

### `BoardChain` 裡面

- 播放器的事件字拆成欄位：$x$ = 位元 56~46 的低 `IN_X_WIDTH` 位元，$y$ = 位元 45~35 的低 `IN_Y_WIDTH` 位元，極性 = 位元 34，$t_{\mu s}$ = 位元 33~0(第 1 項)。位寬照 `SaltConvFCNet` 的公式自己算。
- µs 換 ms 的 payload = `{last, 極性, y, x}`，`TIME_WIDTH` 跟網路相同。
- µs 換 ms 的輸出直接接網路的輸入，網路的 `in_ready` 接回 µs 換 ms 的 `out_ready`。網路輸入那幾條線取名 `net_in_*`。testbench 比對 1 讀網路例化的 port(`net.in_*`)，last 不是網路的 port，讀 `net_in_last`。(實作時改)
- `last_accepted`：1 位元暫存器，`rst_n` 清 0。網路收下(`net_in_valid && net_in_ready`)帶 last 的那筆時設 1，之後保持到 reset。
- `sample_done = last_accepted && net_idle`，接 `ResultSender`。
- `ResultSender`：`OUT_NEURONS = FC_OUT_NEURONS`、`MEMBRANE_WIDTH = FC_MEMBRANE_INT_WIDTH + MEMBRANE_FRAC_WIDTH`、`TIME_WIDTH` 跟網路相同。

### `SaltBoardTop`

- parameter：`SaltConvFCNet` 的全部 parameter，預設跟 `SaltConvFCNet` 相同，原樣傳給 `BoardChain`。建置腳本用 generic 帶入(第 6 項)。
- 接線：

| `BoardChain` | 接到 |
|---|---|
| `rst_n`、`start`、`cycles_per_us`、`event_count` | GPIO 通道 1 位元 0、1、15~8、26~16(照串通 PS-PL Part 2 傳輸上板) |
| `bram_*` | B 埠，位址補 3 個 0(照串通 PS-PL Part 2 傳輸上板) |
| `out_*` | DMA 的 `S_AXIS_S2MM`，TKEEP 接 16 個 1 |
| `send_done`、`last_accepted`、`idle` | GPIO 通道 2 位元 0、1、2 |

### block design

- `axi_dma`：`c_s_axis_s2mm_tdata_width`、`c_m_axi_s2mm_data_width` 改 128，其他照串通 PS-PL Part 2 傳輸上板。
- `axi_gpio`：`C_GPIO2_WIDTH` 改 3，對外的 `gpio_in` 改 3 位元。
- DMA 的 stream 對外 port 從 `player_axis` 改名 `result_axis`：接的是 `ResultSender`，不是播放器。(實作時加)
- 其他不改。

### 建置、載入

- `create_project.tcl`：加 `SaltNET.srcs/sources_1/new/` 底下 `lib`、`conv`、`fc`、`net`、`board` 全部的 `.sv`(跟合成腳本同一套)，引用不複製。
- `build_bitstream.tcl <wrap|saturate> [jobs]`：讀 `salt_conv_fc_net_params.tcl` 的目標設定跟這一版的資料檔，`set_property generic` 到 `sources_1`。
    - bitstream 複製成 `app_bundle/salt-board-<版本>.bit.bin`，報告放 `project/reports/<版本>/`。
    - 報告多一份 `worst_hold.rpt`(最差 10 條 hold 路徑)，`util_hier.rpt` 分到網路的每一層(深度 4)：第 9 項要比 hold、要依模組列資源。(實作時加)
    - 時序不過就停，不複製 bitstream(照串通 PS-PL Part 2 傳輸上板)。
- `load-salt-board.sh <wrap|saturate>`：把那一版的 bitstream 以 `salt-board.bit.bin` 的名字放進 `/lib/firmware/xilinx/salt-board/` 再載入。`.dts`、app 名字只有一份，不跟版本分。

### 答案檔、情境清單(`gen_board_net_answer.py`)

- 讀 `sim_1/new/net/ref/salt_conv_fc_net_SAT0.txt`(繞回)、`_SAT1.txt`(飽和)，寫到 `SaltBoard/software/cases/`。
- 答案檔 `net_answer_<wrap|saturate>_<i>.txt`，第 $i$ 筆樣本，格式照輸入檔的寫法：

```
neurons <n_out>
count <m>
update <t> <V̂_0> ... <V̂_{n_out-1}>   × m，十進位，第 n 行是編號 n
```

- 情境清單 `net_cases_<wrap|saturate>.txt`：一行一筆樣本，`<輸入檔> <答案檔>`，路徑相對於清單所在的資料夾。
- 寫檔前檢查，不成立就停：
    - 整條網路答案檔第 $i$ 筆的 `in` 行等於輸入檔第 $i$ 筆換算的 $(x, y, c, \lfloor t_{\mu s}/1000 \rfloor)$，筆數相同。
    - 每筆樣本最後一次更新的 $t$ 大於第 $\lfloor N/2 \rfloor - 1$ 筆事件的 $t$(`net_test --inject count` 的前提，第 8 項)。

### `net_test`

- 用法：`sudo ./net_test [--k <1..255>] [--inject flip|drop|lose|count|nodma] cases/net_cases_<版本>.txt`。
- `--k`(上板時加)：每筆樣本都用這個 $k$ 播，不用輸入檔裡的 `cycles_per_us`。
    - 理由：上板也要跑 $k = 1$(網路收多快就播多快)，跟整串模擬第 4-4 項一樣。答案跟 $k$ 無關：網路看的是事件裡的時間，不是事件什麼時候到。照第 7 項不為了 $k$ 不同再產生一份輸入檔。
- 位址、暫存器、跑一筆樣本的步驟照 `transfer_test`(串通 PS-PL Part 2 傳輸上板 第 9 條)，差在：
    - 步驟 3 填全 1 的範圍：(答案行數 + 1) × 一筆的 byte 數。
    - 步驟 4 放開 reset 之後，輪詢 GPIO 通道 2 到讀到 0、0、1 才往下，10 ms 內沒讀到就 FAIL、不 start。步驟 4、7 輪詢時都看 `idle` 有沒有讀過 0(上板時加，第 8 項)。
    - 步驟 8 改成第 8 項的比對，加上 GPIO 通道 2 要是 1、1、1(上板時加)。
- 一筆的 byte 數 = $\lceil (3 + n_{out}) \times 16 / 128 \rceil \times 16$，$n_{out}$ 從答案檔的 `neurons` 讀。
- DMA 收到的 byte 數要是一筆 byte 數的整數倍、至少一筆。最後一筆是結尾，前面的是一般更新。
- 一般更新：第 0 格 $t$、第 1~2 格編號、第 $3+i$ 格 $\hat V_i$(16 位元有號)，其餘格是 0。結尾：第 0~1 格更新次數、第 2~3 格丟筆數，其餘格是 0(串通 PS-PL Part 4 結果送出)。補的 0 不是 0 也算 FAIL。
- 編號要嚴格遞增、小於更新次數。
- 一行的格式：`<輸入檔> received <r> dropped <d> updates <u> answer <a> mismatched <m> PASS|FAIL`，FAIL 時下面印原因。
- 比錯或筆數對不上時，收到的整塊存成 `received_<輸入檔>.bin`。
- 逾時時印 `DMASR`、GPIO 通道 2 的三個位元跟第 5 項表上卡在哪一段。

## 驗證

### 整串模擬

- 三支 testbench 共用 `tb_board_chain_common.svh`，差在 DMA 那側怎麼擋(第 4-3 項)：

| testbench | `out_ready` |
|---|---|
| `tb_board_chain_dma_ready` | 一直是 1 |
| `tb_board_chain_dma_random` | 每拍一半機率是 1 |
| `tb_board_chain_dma_block` | `sample_done = 0` 時是 0，之後是 1 |

- 參數組(網路參數讀 `salt_conv_fc_net_params.tcl`)：

| testbench | 版本 | $k$ | 樣本數 |
|---|---|---|---|
| 三支都跑 | 繞回、飽和 | 1 | 10 |
| `tb_board_chain_dma_ready` 多一組 | 繞回 | 125 | 1(第 0 筆) |

- testbench 讀 `net_cases_<版本>.txt`(由 `SATURATE` 選)，輸入檔、答案檔跟上板同一份，$k$ 用 testbench 的 parameter(第 7 項)。答案目錄用 `+REF_DIR` 帶入 `SaltBoard/software/cases`。
- 輸入 BRAM 用陣列代替，讀出 1 拍，讀取開關關著時保持(跟 `tb_event_player` 相同)。
- 一筆樣本：reset → 事件寫進 BRAM → 放開 reset → `start` 0 → 1 → 跑到結尾的最後一個字被收下 → 再跑 300 拍。
- 每拍檢查：

| 檢查 | 在防 |
|---|---|
| 比對 1：網路收下的第 $i$ 筆 $(x, y, c, t)$(網路例化的 port)等於輸入檔第 $i$ 筆換算的值，last = ($i = N - 1$) | 接線、µs 換 ms、last 沒跟著那筆走 |
| `sample_done = 1` 時，前面的拍子已經收下全部 $N$ 筆 | 判斷跑完太早(含收下最後一筆那拍就判成跑完) |
| 收下最後一筆的下一拍，`sample_done = 0`(第 2 項) | 那筆已經在 conv1 裡，`idle` 要是 0 |
| `sample_done` 變 1 之後不再掉回 0，也不再有 `update_done` | `ResultSender` 的前提 |
| `out_valid` 拉起來到被收下之前不掉，`out_data`、`out_last` 不變 | AXI 規則 |
| `out_last = 1` 只在結尾的最後一個字 | TLAST 位置 |
| 結尾之後的 300 拍 `out_valid = 0` | 結尾送了不只一次 |

- 每筆樣本結束時檢查：

| 檢查 | 哪支 |
|---|---|
| 收到的每一筆，第 0 格、第 $3+i$ 格等於答案編號那一行的 $t$、$\hat V_i$，其餘格是 0。編號嚴格遞增 | 三支 |
| 結尾的更新次數 = 答案行數 = testbench 數到的 `update_done` 次數，收到筆數 + 丟筆數 = 更新次數 | 三支 |
| 丟筆數 0 | `dma_ready` |
| 收到的是編號 0 到 $\min(\text{更新次數}, \text{RESULT\_FIFO\_DEPTH}) - 1$ | `dma_block` |
| 逾時(最後一筆事件的送出拍數加 200 萬拍還沒收到結尾)算錯 | 三支 |

- 總結行：參數 `NAME=value`(網路的整數參數加 `CYCLES_PER_US`、`SAMPLE_COUNT`)開頭，接 `ALL PASS` 或 `FAIL`。

### 整串模擬的反向測試(改 RTL，要 FAIL，跑完還原)

| 改壞什麼 | 預期哪支、哪個檢查抓到 |
|---|---|
| `sample_done` 只看 `net_idle`(拿掉 `last_accepted`) | 三支：`sample_done = 1` 時還沒收完 $N$ 筆 |
| `last_accepted` 改成播放器的 `send_done` | 三支：`sample_done = 1` 時還沒收完 $N$ 筆(最後一筆還在 µs 換 ms 裡) |
| `sample_done` 也看這拍收下帶 last 的那筆(`net_in_valid && net_in_ready && net_in_last`) | 三支：收下最後一筆那拍就判成跑完 |
| 網路的 `in_x`、`in_y` 對調 | 三支：比對 1 |
| payload 不放 last，網路收下時的 last 改看播放器那一拍的 `out_last` | 三支：比對 1 的 last |

- 比對 1 改讀網路例化的 port(看了結果才改)：
    - 原本讀 `BoardChain` 裡接過去之前的線 `net_in_*`。
    - 看到什麼：$x$、$y$ 對調那一項三支都 FAIL，但抓到的是比對 2($\hat V$ 不對)，比對 1 沒報。改壞的是例化網路時的接線，`net_in_*` 本身是對的。
    - 改成讀 `dut.net.in_*`，比的是網路真正收到的值。重跑這一項，三支都在比對 1 的第 0 筆報錯。
    - 判定標準沒改(改壞要 FAIL)，改的是比對 1 讀哪裡。

### 參數改讀共用檔

- `run_tb_salt_conv_fc_net.tcl` 三支 testbench 全部參數組 ALL PASS。
- `synth_salt_conv_fc_net.tcl` 產生的 generic 跟改前是同一組 `NAME=value`(順序不計)：臨時腳本印出改前、改後的 generic 排序後比對，腳本不進 repo。

### 上板前

- 兩版的 block design 通過 `validate_bd_design`。
- 兩版布局繞線後 8 ns 的 setup、hold 餘裕 $\ge 0$(第 9 項)。數字寫 Record。
- `net_test` 用 WSL 的 `aarch64-linux-gnu-gcc` 編得過，`-Wall -Wextra` 沒有警告。
- `net_test` 的比對(`compare_records`)在 PC 上先跑一次(實作時加)：
    - 臨時的主機程式(不進 repo)`#include` `net_test.c`，照 `ResultSender` 的排法從答案檔造出 DMA 會寫的緩衝區，直接呼叫 `compare_records`。
    - 情況跟預期：全收、`drop`、只留前 512 筆並記丟筆是 `PASS`。`flip`、`lose`、丟筆沒記、更新次數變少、改一顆 $\hat V$、補的 0 不是 0、結尾補的 0 不是 0、長度不是整數筆、編號沒有遞增是 FAIL。
    - 理由：板子還沒接，先把比對規則跑過，上板時只剩 DMA 寫進 DDR 的排法、暫存器這些 PC 上測不到的。

### 上板

- 兩版各跑 `sudo ./net_test cases/net_cases_<版本>.txt`，ALL PASS。
- 兩版各跑 `sudo ./net_test --k 1 cases/net_cases_<版本>.txt`，ALL PASS(上板時加)。
- 同一份清單重複跑多輪，每輪都 ALL PASS(上板時加)。
    - 理由：跑一次 PASS 只說明那一次對。時序邊緣、DDR 忙的時候這種偶發的錯，要多跑幾輪才看得到。
- 反向測試照第 8 項的 `--inject` 表，繞回版跑一次。
- GPIO 通道 2 的新檢查(第 8 項，上板時加)沒有反向測試：要讓它 FAIL 得改 RTL 把線接錯、重建 bitstream。只驗到該 PASS 時 PASS。
