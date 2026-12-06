# SaltConv Part 8.2 讀取延遲 R

## 正式版整層合成(2026-10-18)

### 條件

- 要回答什麼：推斷寫法加 `NeuronMemoryArray` 的 `soft` 之後，$R=2$ 的輸出暫存器有沒有併進 BRAM、時脈、資源。
- 電路：包裝 module 寫死參數例化 `SaltConv`，訓練端 conv1、conv2 × 繞回、飽和，$C=1$、$o_c$ 不重疊。
- 跑法：
    - out-of-context，xck26，non-project。
    - 10 ns 時脈，輸入輸出延遲 0，布局繞線後。
    - 最高時脈用 10 ns 的餘裕換算。
    - 合成後跟布局後各查一次每顆 BRAM 的 `DOB_REG`。腳本沒進 repo。

### 結果

| 設定 | 最高時脈 | 一個沒 fire 的 $o_c$ | LUT | FF | 合成後用到輸出暫存器 | 布局後還在 BRAM 裡 |
|---|---|---|---|---|---|---|
| conv1 $w=12$ 繞回 $R=1$ | 106.0 MHz | 9.4 ns | 581 | 125 | —($R=1$ 不用) | — |
| conv1 $w=12$ 繞回 $R=2$ | 105.3 MHz | 19.0 ns | 567 | 210 | 5 顆全部 | 神經元 1/4、權重 1/1 |
| conv1 $w=9$ 飽和 $R=2$ | 109.1 MHz | 18.3 ns | 793 | 176 | 5 顆全部 | 神經元 2/4、權重 1/1 |
| conv2 $w=14$ 繞回 $R=2$ | 113.5 MHz | 17.6 ns | 564 | 118 | 5 顆全部 | 全部 |
| conv2 $w=11$ 飽和 $R=2$ | 105.1 MHz | 19.0 ns | 559 | 118 | 5 顆全部 | 全部 |

### 說明

- 固定 10 ns 單次換算的舊做法，只能看大方向。
- $R=2$ 四組都沒有 `Synth 8-7052`。
    - $R=1$ 照舊有(本來就沒有輸出暫存器可併)。
- 布局後不在 BRAM 裡的，是 `place_design` 的 BRAM register optimization 判斷搬出來時序比較好才搬到 FF(log 有 `Physopt 32-665`)，不是合成時沒併。
    - 所以布局後的 FF 數不拿來比。
- 時脈跟加 `soft` 之前的推斷版、XPM 版差 4 MHz 以內，在布局繞線的變動範圍內。
    - BRAM、DSP 不變。
- $R=1$ 只有 conv1 繞回用正式版重量。
    - 另外三組 $R=1$ 是加 `soft` 之前的草稿(跟 SaltConv Part 8.1 管線化 差 2 MHz 以內、FF 相同)。
- `-lint` 只有已知的 `ASSIGN-6`。
    - hold 照舊 −0.18 ns(輸入 port 進 FIFO，out-of-context 輸入延遲 0 造成)。
