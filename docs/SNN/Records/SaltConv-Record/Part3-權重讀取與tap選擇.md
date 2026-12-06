# SaltConv Part 3 權重讀取與 tap 選擇

## 權重記憶體、tap 選擇單獨合成(2026-10-07)

### 條件

- 要回答什麼：權重記憶體、tap 選擇實作完的資源。
- 電路：
    - `WeightMemory`(指定 `rom_style = "block"`)用訓練端 conv1、conv2 的參數。
    - `WeightTapSelect` $K=3,S=2$($M=2$，4 個 9 選 1)。
- 跑法：
    - out-of-context 合成，xck26。
    - 另跑 `-lint`。

### 結果

| 電路 | BRAM | LUT |
|---|---|---|
| `WeightMemory` conv1(深度 16) | 1 個 RAMB36 | 0 |
| `WeightMemory` conv2(深度 128) | 1 個 RAMB36 | 0 |
| `WeightTapSelect` $K=3,S=2$ | 0 | 112 |

### 說明

- `-lint` 三個都是 0 個訊息。
- 合成報 `Synth 8-7052`：
    - BRAM 沒有併入輸出暫存器。這時讀取延遲是 1 拍，本來就沒有輸出暫存器可併。
    - $R=2$ 的處理在 SaltConv Part 8.2 讀取延遲 R。
- `WeightTapSelect` 之後在 SaltFC Part 5 神經元與門檻記憶體 拿掉，改寫在 SaltConv 每個 bank 的 generate 區塊。
