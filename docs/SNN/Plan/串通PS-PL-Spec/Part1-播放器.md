# 串通 PS-PL Part 1 播放器

狀態：部分規則被後面的 Part 改過

## 範圍

- 起因：上板時事件從 PS 來。PS 一筆一筆寫暫存器跟不上真實時間，所以 PS 先把整筆樣本寫進輸入 BRAM，PL 裡要有一個電路照事件時間把它送出去。
- 要解決的：從輸入 BRAM 讀出一筆樣本的 $N$ 個事件，照事件帶的 µs 時間送出，代替 `EvtDecoder`。
- 不含：
    - 輸入 BRAM、AXI BRAM Controller、AXI GPIO、DMA：串通 PS-PL Part 2 傳輸上板。
    - µs 換 ms、網路：串通 PS-PL Part 5 接網路上板比對。
    - 判斷網路跑完：串通 PS-PL Part 3 空了port、Part 4 結果送出。

## 決策與理由

### 播放器的 RTL 放在哪裡

- 放在 `SaltNET` 的新資料夾 `board/`(上板測試用的模組)，上板專案引用它。
- 理由：Part 3、5 要把播放器跟網路接在一起模擬，放在 `SaltNET` 就能沿用現有的模擬腳本。跟「上板專案引用 `SaltNET` 的 RTL」同一種做法。

### 輸入 BRAM 由誰例化

- block design 拉 Block Memory Generator(雙埠)：A 埠接 AXI BRAM Controller 給 PS 寫，B 埠給播放器讀。播放器只有讀的邏輯。
- 理由：少一個要自己驗證的記憶體模組。BRAM Controller 加 Block Memory Generator 是 Xilinx 的標準接法。
- 代價：模擬用 testbench 寫的記憶體模型代替 IP，讀取延遲照 IP 的設定寫，到 Part 2 傳輸上板才驗證到實際的 IP。

### 第 $(t_i - t_0)\times k$ 拍送出用什麼電路算

- 用計數器，不用乘法：一個計數器數到 $k$ 就讓 µs 計數器 $u$ 加 1、自己歸零，$u \ge t_i - t_0$ 就送第 $i$ 筆。
    - $u$ 在第 $k$、$2k$、$3k$… 拍加 1，到 $t_i - t_0$ 剛好是第 $(t_i - t_0)\times k$ 拍，跟乘法算出來的相同。
    - 例：$k = 100$、$t_i - t_0 = 3$ µs，第 300 拍送出。
- 比較用 $\ge$：網路擋住時事件晚送，晚了照樣送。同一 µs 的好幾筆一筆接一筆送。
- 比過的做法：數拍數 $C$，$C \ge (t_i - t_0)\times k$ 就送。要 34 × 8 位元的乘法器(DSP)、42 位元的計數器跟比較器，送出時間一樣。用量是估的，沒有合成。

### 連續兩筆最快隔幾拍

- 讀一筆、送一筆：這一筆被收下之後才讀下一筆，最快約 3~4 拍一筆(看 BRAM 讀取延遲)。
- 理由：
    - 實際資料平均每筆隔 62~153 µs(125 MHz 時 7,750~19,125 拍)，晚送幾拍可以忽略，而且晚送不影響結果。
    - 播放器手上最多一個字，網路擋住時拿著等就好。這個電路只是驗證用的。
- 比過的做法：提前讀下一筆，最快 1 拍一筆。擋住時已經在讀的字還是會從 BRAM 出來，要多幾個暫存器接住、記哪格有東西、放滿就停止讀，或把 BRAM 讀出暫存器一起停住，都要多寫、多驗證。
- 代價：同一 µs 的好幾筆隔 3~4 拍送一筆。

### 送出去的事件長什麼樣

- BRAM 讀出來的 64 位元整個字直接送(照 `EvtDecoder` 的排法)，valid/ready 握手。
- 理由：播放器代替 `EvtDecoder`，後面接的電路不管輸入來自相機還是 PS 都一樣。Part 2 傳輸上板直接接 DMA，Part 5 接網路時頂層照位元切開接 `MicrosecondToMillisecond`，只是接線。

### 控制訊號：開始怎麼觸發、送完怎麼告訴外面

- 開始：`start` 從 0 變 1 的那一拍才開始(用 `clk` 取樣，存上一拍的 `start` 比較)。
    - 理由：GPIO 寫出去的值會維持。看電位的話，上一筆跑完 `start` 還是 1，reset 一放開就馬上送出 BRAM 裡還沒換掉的資料。看 0 → 1 只多 1 個暫存器，PS 寫錯順序也不會送錯。
    - 每筆樣本之間照樣 reset。
- 送完：
    - `send_done`：第 $N$ 筆被收下之後變成 1，維持到下一次開始或 reset。PS 經 GPIO 通道 2 讀。判斷網路跑完不用它，最後一筆被收下時還沒進網路(串通 PS-PL Part 3 空了port 改)。
    - `out_last`：跟第 $N$ 筆事件一起拉高，Part 2 傳輸上板拿它當 TLAST。Part 5 接網路上板比對跟著事件穿過 µs 換 ms，conv1 收下這筆才算事件都送完了(串通 PS-PL Part 3 空了port 加)。
- 事件數 $N$、$k$ 直接用 GPIO 的值，PS 在播放中不改。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/board/EventPlayer.sv`。
- parameter：
    - `ADDR_WIDTH`：輸入 BRAM 位址位寬，預設 11(2048 格)。事件數 $N$ 也是這個位寬，最多 2047。
    - `READ_LATENCY`：BRAM 從送位址到字出來的拍數，1 或 2，照 Block Memory Generator 的設定給。
    - $k$ 固定 8 位元(最多 255)，事件字固定 64 位元，時間在位元 33~0。
- port：

| port | 方向 | 位寬 | 是什麼 |
|---|---|---|---|
| `clk` | 輸入 | 1 | |
| `rst_n` | 輸入 | 1 | active-low，非同步觸發、同步釋放 |
| `start` | 輸入 | 1 | 0 → 1 那拍開始 |
| `event_count` | 輸入 | `ADDR_WIDTH` | $N$ |
| `cycles_per_us` | 輸入 | 8 | $k$ |
| `send_done` | 輸出 | 1 | 第 $N$ 筆被收下之後是 1，維持到下一次開始或 reset |
| `bram_enable` | 輸出 | 1 | BRAM 讀取開關 |
| `bram_addr` | 輸出 | `ADDR_WIDTH` | 第幾格(以字為單位) |
| `bram_word` | 輸入 | 64 | `bram_enable` 那拍的 `READ_LATENCY` 拍後有效 |
| `out_valid` | 輸出 | 1 | |
| `out_ready` | 輸入 | 1 | |
| `out_event` | 輸出 | 64 | BRAM 讀出來的字 |
| `out_last` | 輸出 | 1 | 這一筆是第 $N$ 筆 |

- 一筆樣本的流程：
    - 開始：`start` 這拍是 1、上一拍是 0，而且不在播放中，這拍記為第 $s$ 拍。$i$、$u$、拍數計數器清 0，`send_done` 清 0。播放中再出現 0 → 1 不理。
    - 讀：下一拍拉 `bram_enable`、`bram_addr` $= i$，`READ_LATENCY` 拍後把字存進輸出暫存器。$i = 0$ 時同時存 $t_0$。
    - 等：$u \ge t_i - t_0$(34 位元減法)時拉 `out_valid`，維持到被收下，期間 `out_event` 不變。
    - 收下之後：$i = N - 1$ 就拉 `send_done`、停止。否則 $i$ 加 1，回到「讀」。
- 時間：
    - 拍數計數器每拍加 1，加到 $k - 1$ 的下一拍歸 0、$u$ 加 1。第 $s + c$ 拍時 $u = \lfloor c/k \rfloor$。
    - $u$ 34 位元。一筆樣本播超過 $2^{34}$ µs 不支援。
- 第 $i$ 筆最早在第 $\max(p_{i-1} + R + 2,\ s + (t_i - t_0)\times k)$ 拍拉 `out_valid`：
    - $p_{i-1}$ 是第 $i-1$ 筆被收下的那拍，$p_{-1} = s$。$R$ 是 `READ_LATENCY`。
    - $R + 2$：收下的下一拍送位址、$R$ 拍後字出來、再下一拍存進輸出暫存器。$R = 1$ 時 3 拍，$R = 2$ 時 4 拍。
- 上層保證 $N \ge 1$、$k \ge 1$，播放中不改，不符合時行為不保證。
- `bram_addr` 以字為單位。IP 那一埠要的位址單位(字或 byte)到 Part 2 傳輸上板查 IP 文件，在接線時換算。

## 驗證

### testbench 測什麼

- 檔案：testbench `sim_1/new/board/tb_event_player.sv`，腳本 `scripts/board/run_tb_event_player.tcl`。
- 記憶體：testbench 用陣列代替 Block Memory Generator，讀取延遲做成參數，1、2 拍都跑。
- 輸入資料：手寫的小例子，加一筆真的 N-MNIST 樣本(test 第 0 筆的前 2000 個事件，時間用 µs)。由 `scripts/board/gen_event_player_mem.py` 寫成 `.mem`，放 `sim_1/new/board/ref/`。
- 該送出的拍數由 testbench 照實作規則的公式自己算：這是播放器才有的規則，訓練端沒有對應的函式。

| 情境 | 應該 | 在防 |
|---|---|---|
| 一般播放 | 送出 $N$ 筆，順序、內容跟 BRAM 相同，`out_last` 只在第 $N$ 筆 | 漏送、多送、送錯格 |
| 每一筆的時間 | 不早於開始後第 $(t_i - t_0)\times k$ 拍 | 比較寫錯、µs 計數器數錯 |
| 下游一直收 | 到了該送的時間、離上一筆也夠久，就馬上送 | 該送沒送 |
| 下游隨機擋、長時間擋 | 擋住期間 valid 維持、資料不變，擋完照順序繼續 | 反壓時掉資料、資料被換掉 |
| 同一 µs 好幾筆 | 一筆接一筆送 | 同時間的事件被跳過 |
| 送完後 `start` 一直是 1、reset 時 `start` 是 1 | 不重新開始 | 開始看成電位 |
| `send_done` | 第 $N$ 筆被收下之後變成 1 | 太早或太晚通知 |
| 邊界 | $N = 1$、$k = 1$、$k = 255$ | 只在一般值才對 |

- 反向測試(要 FAIL)：
    - $\ge$ 改成 $>$：每筆晚 $k$ 拍。
    - 開始改成看電位：「reset 時 `start` 是 1」那組 FAIL。
    - `out_last` 提早一筆拉高。
- 不測 $t$ 跨過 34 位元繞回：N-MNIST 的時間只有 23 位元，碰不到。接相機時播放器換成 `EvtDecoder`。

### 合成量測用哪個時脈

- 125 MHz(8 ns)，流程照 `synth_common.tcl`(out-of-context)，`READ_LATENCY` 1、2 各量一次。腳本 `scripts/board/synth_event_player.tcl`。
