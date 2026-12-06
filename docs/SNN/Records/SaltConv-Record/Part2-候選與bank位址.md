# SaltConv Part 2 候選與 bank 位址

## 除法、乘常數用 LUT 還是 DSP(2026-10-06)

### 條件

- 要回答什麼：`CandidateAxis` 除以 $S$、除以 $M$，`CandidateGrid` 的乘常數，不是 2 的次方時 Vivado 會用 LUT 還是 DSP(UG901 沒寫)。
- 電路：
    - `CandidateAxis` 單獨($K=3,S=1$)。
    - `CandidateGrid` 預設參數($K=3,S=1,P=1$，64×64，$OC=16$，$M=3$)。
- 跑法：out-of-context 合成，xck26。

### 結果

| 電路 | LUT | CARRY8 | DSP |
|---|---|---|---|
| `CandidateAxis`($K=3,S=1$) | — | — | 0 |
| `CandidateGrid` 預設參數 | 306 | 54 | 0 |

### 說明

- 兩個都是 LUT，沒有用 DSP。
- 其他參數(包括訓練端 conv1、conv2)沒有單獨量。
    - 整層量測時看 utilization，必要時加 `USE_DSP="no"`。
