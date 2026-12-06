# SaltConv Part 說明

這個 Plan 做什麼見 [Plan 索引](../README.md)。編號照實作順序。

| Part | 標題 | 做什麼 | spec | Record |
|---|---|---|---|---|
| 0 | 介面 | 介面規格(parameter、port) | [Part0-介面.md](Part0-介面.md) | 沒有量測：只定介面 |
| 1 | 輸入 FIFO | 輸入 FIFO `EventFIFO` | [Part1-輸入FIFO.md](Part1-輸入FIFO.md) | 沒有後驗量測：寫入移出 reset 的量測是決定的依據，寫在 spec |
| 2 | 候選與 bank 位址 | 候選神經元與 bank 位址 `CandidateAxis`、`CandidateGrid` | [Part2-候選與bank位址.md](Part2-候選與bank位址.md) | [Part2-候選與bank位址.md](../../Records/SaltConv-Record/Part2-候選與bank位址.md) |
| 3 | 權重讀取與 tap 選擇 | 權重 BRAM 讀取與 tap 選擇 | [Part3-權重讀取與tap選擇.md](Part3-權重讀取與tap選擇.md) | [Part3-權重讀取與tap選擇.md](../../Records/SaltConv-Record/Part3-權重讀取與tap選擇.md) |
| 4 | 神經元記憶體與清除 | 神經元 BRAM($\hat V, t_{last}$)、清除 | [Part4-神經元記憶體與清除.md](Part4-神經元記憶體與清除.md) | [Part4-神經元記憶體與清除.md](../../Records/SaltConv-Record/Part4-神經元記憶體與清除.md) |
| 5 | 膜電位更新 | 膜電位更新 `NeuronUpdate` | [Part5-膜電位更新.md](Part5-膜電位更新.md) | [Part5-膜電位更新.md](../../Records/SaltConv-Record/Part5-膜電位更新.md) |
| 6 | fire 挑選與送出 | fire 排序與輸出 `SpikeSelect`(後來改名 `ConvSpikeSelect`) | [Part6-fire挑選與送出.md](Part6-fire挑選與送出.md) | [Part6-fire挑選與送出.md](../../Records/SaltConv-Record/Part6-fire挑選與送出.md) |
| 6.5 | 補窗左上角 bank | 回頭幫 Part 2 補「輸出窗左上角的 bank」，給 Part 6 用 | [Part6.5-補窗左上角bank.md](Part6.5-補窗左上角bank.md) | [Part6.5-補窗左上角bank.md](../../Records/SaltConv-Record/Part6.5-補窗左上角bank.md) |
| 7 | pipeline 無腦版 | pipeline 整合，無腦版狀態機 | [Part7-pipeline無腦版.md](Part7-pipeline無腦版.md) | [Part7-pipeline無腦版.md](../../Records/SaltConv-Record/Part7-pipeline無腦版.md) |
| 8.1 | 管線化 | 算完那一拍直接送、直接讀下一個 $o_c$ | [Part8.1-管線化.md](Part8.1-管線化.md) | [Part8.1-管線化.md](../../Records/SaltConv-Record/Part8.1-管線化.md) |
| 8.2 | 讀取延遲 R | 讀取延遲 $R$ 做成參數 | [Part8.2-讀取延遲R.md](Part8.2-讀取延遲R.md) | [Part8.2-讀取延遲R.md](../../Records/SaltConv-Record/Part8.2-讀取延遲R.md) |
| 8.3 | 計算切點草稿量測 | 計算拆兩級($C=2$)要切在哪：草稿量測，程式沒進 repo | [Part8.3-計算切點草稿量測.md](Part8.3-計算切點草稿量測.md) | 沒有後驗量測：整個 Part 是決定之前的草稿量測，寫在 spec |
| 8.x | oc 重疊與時序改善 | $o_c$ 重疊、$C=2$、時序改善 | [Part8.x-oc重疊與時序改善.md](Part8.x-oc重疊與時序改善.md) | [Part8.x-oc重疊與時序改善.md](../../Records/SaltConv-Record/Part8.x-oc重疊與時序改善.md) |
| 9 | 兩層串接 | 兩層串接 `SaltConvNet` | [Part9-兩層串接.md](Part9-兩層串接.md) | [Part9-兩層串接.md](../../Records/SaltConv-Record/Part9-兩層串接.md) |
