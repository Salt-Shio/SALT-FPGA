# 串通 PS-PL Part 說明

這個 Plan 做什麼見 [Plan 索引](../README.md)。編號照實作順序。

| Part | 標題 | 做什麼 | spec | Record |
|---|---|---|---|---|
| 1 | 播放器 | 從輸入 BRAM 讀事件，照 $(t_i - t_0)\times k$ 送出，網路收不下就等。模擬驗證 | [Part1-播放器.md](Part1-播放器.md) | [Part1-播放器.md](../../Records/串通PS-PL-Record/Part1-播放器.md) |
| 2 | 傳輸上板 | block design(GPIO、輸入 BRAM、DMA)、u-dma-buf、PS 的 C 程式、app bundle。不接網路，播放器送出的事件直接經 DMA 送回，上板確認跟寫進去的相同 | [Part2-傳輸上板.md](Part2-傳輸上板.md) | [Part2-傳輸上板.md](../../Records/串通PS-PL-Record/Part2-傳輸上板.md) |
| 3 | 空了port | `SaltConv`、`SaltFC`、`ConvToFCAdapter` 加「空了」的 port `idle`，`SaltConvFCNet` 合起來。模擬時每拍跟 testbench 的判斷比，加行為檢查 | [Part3-空了port.md](Part3-空了port.md) | [Part3-空了port.md](../../Records/串通PS-PL-Record/Part3-空了port.md) |
| 4 | 結果送出 | `update_done` 打包成 32 byte → FIFO → AXI-Stream、丟筆計數、帶 TLAST 的結尾。模擬驗證 | — | — |
| 5 | 接網路上板比對 | 接上 `MicrosecondToMillisecond` 跟網路，PC 產生輸入檔、答案檔，PS 比對 10 筆，繞回、飽和兩版各跑一次 | — | — |

- Part 2 不接網路：上板出錯時分得出是傳輸還是網路的問題。
- µs 換 ms 已經做好、測過(時間處理 T1 µs 換 ms)，不另開 Part，在 Part 5 接上。

狀態：下面是拆 Part 之前定好的決定，寫各 Part 的 spec 時搬過去，搬完這份只留上面的 Part 表。

## 目標

- 優先確認整條網路 `SaltConvFCNet` 真的能在 KV260 上跑，結果跟訓練端逐位元相同。
- 不包括：
    - 接相機、`EvtDecoder` 的 64 位元格式轉接、窗起點：「事件輸入」。
    - 跟 `EvtDecoder` 的時脈、反壓：「系統整合」。
    - 乘 $s_i$、argmax：直接比 $\hat V$，用不到。

## 資料流

```
PC：產生輸入檔、答案檔 ──scp──▶ PS(KV260 上的 Linux，C 程式)
PS ──mmap──▶ 輸入 BRAM ──▶ 照時間送進網路 ──▶ MicrosecondToMillisecond ──▶ SaltConvFCNet
PS ──mmap──▶ AXI GPIO(reset、開始、事件數、k) ──▶ PL
SaltConvFCNet ──每次 FC 更新──▶ FIFO ──▶ AXI DMA ──▶ DDR(u-dma-buf) ──▶ PS 跟答案比對
```

## 決定

### 輸入

- 樣本：N-MNIST test 集前 10 筆，每筆前 2000 個事件，跟模擬用的同一批。
- 時間用 µs，在 PL 換成 ms：網路前面放 `lib/MicrosecondToMillisecond`(時間處理 T1 µs 換 ms)。
    - 理由：之後接相機本來就要在 PL 換，這次先在板子上跑到這顆電路。
    - 答案對得上：訓練端讀 N-MNIST 也是 $t = \lfloor t_{\mu s}/1000 \rfloor$。
- 一筆事件 64 位元，照 `EvtDecoder` 輸出的排法：
    - 位元 56~46：$x$。
    - 位元 45~35：$y$。
    - 位元 34：極性。
    - 位元 33~0：$t_{\mu s}$。
    - 理由：之後接相機時進來的就是這個格式，讀事件的邏輯照用。
- 一次放一筆樣本進輸入 BRAM(2000 × 64 位元，約 4 顆 BRAM36，估的)。
    - 理由：PL 只管一筆，邏輯最簡單。PS 跑 10 次迴圈只多花一點時間。
    - 樣本之間沒有真實時間要模擬：訓練端每筆樣本從零算，前一筆不影響後一筆。

### 樣本之間

- 每筆樣本開始前，PS 拉 `rst_n`，網路三層把神經元記憶體清成 0，等 `in_ready` 變 1(清完)再送。
- 理由：訓練端每筆樣本從零開始。網路現有的清除功能，testbench 每筆樣本前也這樣做。

### 照真實時間送

- PS 按開始的那一拍算時間 0，第 $i$ 筆事件在第 $(t_i - t_0)\times k$ 拍送出。
    - $t_0$：第一筆事件的時間。
    - $k$：每 µs 幾拍，等於時脈的 MHz 數，PS 經 GPIO 寫入。
- 網路收不下(`in_ready = 0`)時等它收，後面的事件照原本的時間表走。
    - 不丟：丟了就跟答案對不上。
- 送快送慢不影響結果：網路只用事件帶的時間算 $\Delta t$。SaltFC Part 11 整條網路比對的兩種餵法比同一份答案都通過。
- 時間處理 T3 conv 掃描的落後前提不會碰到：
    - 前提：「現在」減掉還沒處理完的最舊事件時間 $< 2^{W-1} - 75$ ms，$W = 16$ 時是 32,693 ms。
    - 一筆樣本從頭到尾只有 124~307 ms，整筆塞進去也不超過。

### 拿回什麼

- 每次 FC 更新(`update_done`)的 $t$ 跟 10 顆 $\hat V$，一筆樣本 1075~1972 次。
- 理由：跟模擬一樣每次都比。最後的結果就是最後一次更新。出錯時看得到從第幾次開始錯。
- 一筆更新 32 byte，切成 16 格 × 16 位元：
    - 第 0 格：$t$(ms)。
    - 第 1~10 格：10 顆 $\hat V$，補成 16 位元有號數。
    - 其他格：0。

### 送回 PS

- 用 AXI DMA 寫進 DDR，不放結果 BRAM。
    - 理由：全部放 BRAM 太佔 BRAM(2048 筆約 15 顆)。DDR 沒有容量問題，之後接相機也能沿用。
- 網路的輸出沒有 ready，DMA 前面放 FIFO 接住。
    - DMA 暫時不收的情況：PS 還沒啟動 DMA、DDR 跟 CPU 共用要等。
    - PS 先啟動 DMA 再按開始。短暫的等待由 FIFO 接住。
- FIFO 滿了就丟，丟幾筆記在丟筆計數器。正常應該一直是 0。

### 判斷跑完

- 頂層把 `SaltConvFCNet` 的 `idle`(串通 PS-PL Part 3 空了port)跟「事件都送完了」AND 起來，就是這筆樣本跑完。
- 「事件都送完了」：帶 last 標記的那筆事件被 conv1 收下。
    - 播放器的 `out_last` 放進 `MicrosecondToMillisecond` 的 payload，跟著事件一級一級往後推。頂層在 conv1 收下帶 last 的那筆時設一個暫存器，`rst_n` 時清 0。
    - 跟 testbench 的定義相同：`in_index == in_count`，最後一筆被網路收下。
    - 不用播放器的 `send_done`：它在最後一筆被 µs 換 ms 收下的下一拍就變 1，事件還在 µs 換 ms 的暫存器裡(輸入暫存器加 3 級乘積暫存器)。這時網路是空的，會判成跑完。
    - 不把 `send_done` 延後固定拍數：conv1 的 `in_ready = 0` 時 µs 換 ms 整條停住，事件在裡面待幾拍不固定。
- 跑完多送一筆帶 TLAST 的結尾，放更新次數、丟筆數。DMA 要收到 TLAST 才結束這次傳輸。

### 比對

- PC 產生：
    - 輸入檔：從 N-MNIST 原始檔讀出 µs 的事件(訓練端讀檔時直接換成 ms，拿不到 µs)。寫檔前檢查每筆 $\lfloor t_{\mu s}/1000 \rfloor$ 等於答案檔的 $t$。
    - 答案檔：只留 `fc_update`，轉成跟 DMA 送回來相同的 32 byte 格式。
    - 整包 scp 到板子上。
- PS 每跑完一筆就比，全部成立才通過：
    - 丟筆數是 0。
    - 更新次數等於答案的筆數。
    - 每一次更新的 $t$ 跟 10 顆 $\hat V$ 都相同。
- 不通過：印出從第幾次更新開始不同，這筆的結果存成檔，需要時 scp 回 PC。
- 10 筆全部通過才算整體通過。
