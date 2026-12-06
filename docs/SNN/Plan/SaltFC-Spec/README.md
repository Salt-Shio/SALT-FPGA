# SaltFC Part 說明

這個 Plan 做什麼見 [Plan 索引](../README.md)。編號照實作順序。

| Part | 標題 | 做什麼 | spec | Record |
|---|---|---|---|---|
| 0 | 專案結構 | 專案改名 `SaltNET`、資料夾重分。規則在 [workflow.md](../../workflow.md) 第 4 節「檔案規則」，過程看 git | — | — |
| 1 | 訓練端匯出 | 訓練端匯出 FC 的權重、門檻、衰減表 | [Part1-訓練端匯出.md](Part1-訓練端匯出.md) | 沒有量測：程式在訓練端 |
| 2 | 介面 | 介面規格(parameter、port) | [Part2-介面.md](Part2-介面.md) | 沒有量測：只定介面 |
| 3 | 輸入 FIFO | 直接用 `lib/EventFIFO` | [Part3-輸入FIFO.md](Part3-輸入FIFO.md) | 沒有量測：直接用 `lib/EventFIFO` |
| 4 | 權重記憶體共用 | 4a conv 權重改用 `lib/ReadOnlyMemory`、4b 位址計算兩層共用 `lib/WeightMemory` | [Part4-權重記憶體共用.md](Part4-權重記憶體共用.md) | [Part4-權重記憶體共用.md](../../Records/SaltFC-Record/Part4-權重記憶體共用.md) |
| 5 | 神經元與門檻記憶體 | 神經元 BRAM、門檻 BRAM、清除 | [Part5-神經元與門檻記憶體.md](Part5-神經元與門檻記憶體.md) | [Part5-神經元與門檻記憶體.md](../../Records/SaltFC-Record/Part5-神經元與門檻記憶體.md) |
| 6 | 膜電位更新拆模組 | 膜電位更新拆成 `lib/DecayLookup` + `lib/NeuronUpdate` | [Part6-膜電位更新拆模組.md](Part6-膜電位更新拆模組.md) | [Part6-膜電位更新拆模組.md](../../Records/SaltFC-Record/Part6-膜電位更新拆模組.md) |
| 7 | spike 挑選 | spike 選擇 `fc/FCSpikeSelect` | [Part7-spike挑選.md](Part7-spike挑選.md) | 沒有量測：要接進 SaltFC 才有電路，在 Part 12 合成量測 量 |
| 8 | pipeline 整合 | pipeline 整合 | [Part8-pipeline整合.md](Part8-pipeline整合.md) | [Part8-pipeline整合.md](../../Records/SaltFC-Record/Part8-pipeline整合.md) |
| 9 | 膜電位輸出 | 膜電位輸出、層外的 `fc/FCMembraneRegister` | [Part9-膜電位輸出.md](Part9-膜電位輸出.md) | [Part9-膜電位輸出.md](../../Records/SaltFC-Record/Part9-膜電位輸出.md) |
| 10 | conv 轉 FC 轉接 | conv → FC 轉接 `fc/ConvToFCAdapter` | [Part10-conv轉FC轉接.md](Part10-conv轉FC轉接.md) | [Part10-conv轉FC轉接.md](../../Records/SaltFC-Record/Part10-conv轉FC轉接.md) |
| 11 | 整條網路比對 | 整條網路 `net/SaltConvFCNet` 跟訓練端逐次比對 | [Part11-整條網路比對.md](Part11-整條網路比對.md) | 沒有量測：合成在 Part 12 合成量測 |
| 12 | 合成量測 | 整條網路、極限測試的合成量測 | [Part12-合成量測.md](Part12-合成量測.md) | [Part12-合成量測.md](../../Records/SaltFC-Record/Part12-合成量測.md) |
