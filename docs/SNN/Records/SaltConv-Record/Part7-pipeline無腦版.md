# SaltConv Part 7 pipeline 無腦版

## 整層單獨合成(2026-10-12、10-13)

### 條件

- 要回答什麼：無腦版 SaltConv 整層的資源、最長路徑、`out_ready` 進狀態機的路徑多長。
- 電路：包裝 module 寫死參數例化 `SaltConv`，訓練端 conv1、conv2 × 繞回、飽和。
- 跑法：
    - out-of-context，xck26，non-project。
    - 10 ns 時脈，輸入輸出延遲 0，布局繞線後。
    - 另跑 `-lint`。腳本沒進 repo。
- 10-13 是 `NeuronMemory` 拆成單一 bank、`EventFIFO` 加 `ram_style` 之後重跑。

### 結果

10-13：

| 設定 | LUT(其中當記憶體) | FF | CARRY8 | BRAM | DSP | 最長路徑 | 最高時脈 | `out_ready` 起點最長 |
|---|---|---|---|---|---|---|---|---|
| conv1 $w=12$ 繞回 | 550(18) | 125 | 20 | 5 個 RAMB36 | 4 | 8.14 ns，17 層 | 116 MHz | 4.62 ns，8 層 LUT |
| conv1 $w=9$ 飽和 | 798(18) | 125 | 44 | 5 個 RAMB36 | 0 | 8.36 ns，19 層 | 113 MHz | 4.60 ns，8 層 LUT |
| conv2 $w=14$ 繞回 | 573(18) | 117 | 20 | 1 個 RAMB36 + 4 個 RAMB18 | 4 | 8.36 ns，17 層 | 112 MHz | 3.97 ns，7 層 LUT |
| conv2 $w=11$ 飽和 | 568(18) | 117 | 20 | 1 個 RAMB36 + 4 個 RAMB18 | 4 | 8.68 ns，19 層 | 108 MHz | 3.91 ns，7 層 LUT |

10-12(改之前)：LUT 556、799、573、566，FF 129、129、121、121，最高時脈 116、107、113、109 MHz，`out_ready` 起點 4.08、4.63、3.93、3.79 ns。BRAM、DSP、CARRY8 相同。

### 說明

- 最高時脈是用 10 ns 的餘裕換算的舊做法，偏低、單組有 ±10~20 MHz 的變動，只能看大方向。
- 10-12、10-13 的時脈、路徑差別在布局繞線的變動範圍內，資源只差 `ram_style` 的 4 個 FF 跟幾個 LUT。
- 最長路徑都是神經元記憶體讀出 → 膜電位更新 → 寫回同一個 bank，約 8~8.9 ns。
    - SaltConv Part 8 拆管線從這裡下手。
- `out_ready` 起點最長的一條：`out_ready` → 這個 $o_c$ 送完了 → 拿新事件 → 讀位址選 FIFO 還是事件暫存器 → `CandidateGrid` → BRAM 讀位址，不是最長路徑。
- conv1 $w=9$ 的乘法做成 LUT(0 DSP、LUT 多約 240)，是 Vivado 依位寬自己選的。
- `-lint`：每組 1~2 個 `ASSIGN-6`，是刻意丟掉的高位(見 SaltConv Part 5 膜電位更新 的 Record)。
- hold 有 30 個端點 −0.18 ns，起點都是輸入 port 進 FIFO 的資料陣列：out-of-context 把輸入延遲設 0 造成的，實際接上一層時訊號從暫存器出來。
