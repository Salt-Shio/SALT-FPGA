# SaltConv Part 4 神經元記憶體與清除

## 神經元記憶體單獨合成(2026-10-10)

### 條件

- 要回答什麼：神經元記憶體($M\times M$ 個 bank 加清除)實作完的資源。
- 電路：當時的 `NeuronMemory`(一個模組包 4 個 bank 跟清除)，訓練端 conv1、conv2 的形狀 × 兩版 $w$，`TIME_WIDTH = 16`，讀取延遲 1。
- 跑法：
    - out-of-context 合成，xck26，non-project。
    - 另跑 `-lint`。

### 結果

| 設定 | BRAM | LUT | FF |
|---|---|---|---|
| conv1，$w=12$ | 4 個 RAMB36(每個 bank 648×28，推成 1024×28) | 91 | 11 |
| conv1，$w=9$ | 4 個 RAMB36 | 85 | 11 |
| conv2，$w=14$ | 4 個 RAMB18(2 個 tile) | 90 | 10 |
| conv2，$w=11$ | 4 個 RAMB18 | 84 | 10 |

### 說明

- `-lint` 四組都是 0 個訊息。
- 合成報 `Synth 8-7052`(BRAM 沒有併入輸出暫存器)：
    - 讀取延遲 1 本來就沒有輸出暫存器。
    - $R=2$ 的處理在 SaltConv Part 8.2 讀取延遲 R。
