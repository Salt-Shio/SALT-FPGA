# 時間處理 Part 說明

這個 Plan 做什麼見 [Plan 索引](../README.md)。編號照實作順序。

| Part | 標題 | 做什麼 | spec | Record |
|---|---|---|---|---|
| T1 | µs 換 ms | µs 換 ms `lib/MicrosecondToMillisecond` | [T1-µs換ms.md](T1-µs換ms.md) | [T1-µs換ms.md](../../Records/時間處理-Record/T1-µs換ms.md) |
| T2 | 現在 | 頂層存「現在」，SaltConv、SaltFC 多一個 `current_time` 輸入 | [T2-現在.md](T2-現在.md) | 沒有量測：只接線，合成跟改前逐行相同 |
| T3 | conv 掃描 | SaltConv 的掃描 `conv/StaleScan` | [T3-conv掃描.md](T3-conv掃描.md) | [T3-conv掃描.md](../../Records/時間處理-Record/T3-conv掃描.md) |
| T4 | FC 過期標記 | SaltFC 的過期標記 | [T4-FC過期標記.md](T4-FC過期標記.md) | 沒有量測：整條網路開開關的量測在 T5 |
| T5 | 開 STALE_CLEAR 量測 | 整條網路開 `STALE_CLEAR` 量 4.8 ns | [T5-開STALE_CLEAR量測.md](T5-開STALE_CLEAR量測.md) | [T5-開STALE_CLEAR量測.md](../../Records/時間處理-Record/T5-開STALE_CLEAR量測.md) |
