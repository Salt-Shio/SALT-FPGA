# SaltConv Part 6.5 補窗左上角 bank

## `CandidateGrid` 加輸出前後(2026-10-11)

### 條件

- 要回答什麼：`CandidateGrid` 多輸出窗左上角的 bank 之後多用多少。
- 電路：`CandidateGrid`，訓練端 conv1、conv2 的參數。
- 跑法：
    - out-of-context 合成，xck26。
    - 另跑 `-lint`。

### 結果

| 設定 | 改之前 LUT | 改之後 LUT |
|---|---|---|
| conv1 | 109 | 120 |
| conv2 | 105 | 105 |

### 說明

- 兩組都是 0 CARRY8、0 DSP，`-lint` 0 個訊息。
