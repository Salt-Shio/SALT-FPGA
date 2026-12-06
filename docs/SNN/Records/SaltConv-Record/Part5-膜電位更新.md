# SaltConv Part 5 膜電位更新

## 膜電位更新單獨合成(2026-10-11)

### 條件

- 要回答什麼：一顆神經元的更新電路(當時 ①~④ 都在 `NeuronUpdate`、純組合邏輯、乘法沒指定資源)用多少資源、組合邏輯多長。
- 電路：`NeuronUpdate`，訓練端各層的位寬 × 捨入、溢位設定。
- 跑法：
    - out-of-context 合成，xck26，non-project。
    - 另跑 `-lint`。

### 結果

| 設定 | LUT | CARRY8 | DSP | FF | 組合邏輯延遲 |
|---|---|---|---|---|---|
| conv1 $w=12$，round、繞回 | 83 | 5 | 1 | 0 | 5.65 ns |
| conv1 $w=9$，round、飽和 | 143 | 11 | 0 | 0 | 5.66 ns |
| conv2 $w=14$，round、繞回 | 88 | 5 | 1 | 0 | 5.77 ns |
| conv2 $w=11$，round、飽和 | 86 | 5 | 1 | 0 | 5.77 ns |
| conv1 $w=12$，truncate、繞回 | 83 | 5 | 1 | 0 | 5.65 ns |
| conv1 $w=12$，truncate、飽和 | 88 | 5 | 1 | 0 | 5.81 ns |
| conv1 $w=12$，round、飽和 | 88 | 5 | 1 | 0 | 5.81 ns |

### 說明

- $w=9$ 的乘法被 Vivado 做成 LUT(143 LUT、0 DSP)，其他都用 1 個 DSP。之後 SaltConv Part 9 兩層串接 改成乘法一律用 DSP。
- round 跟 truncate 用量相同：加半格併進 DSP 了。
- 衰減表的 LUT 包在總數裡，沒有單獨拆出來。
- 組合邏輯約 5.7 ns，只算這個模組，不含 BRAM 讀出、繞線。
- `-lint` 每組 1~2 個 `ASSIGN-6`(有些位元沒被讀)，都是刻意丟掉的高位：`shifted_product` 第 $w$ 位以上($D$ 一定放得進 $w$ 位元)、`unfitted` 第 $w$ 位以上(繞回只取低 $w$ 位，只在 `SATURATE = 0` 出現)。
