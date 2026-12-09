# Plan 索引

- 目標：把 `D:\Project\SALT\Spiking-Affine-Lazy-Training` 訓練出來的 CSNN(conv1 → conv2 → FC)做成事件驅動 RTL，在 PL 端直接更新膜電位，不繞 PS。
    - 行為要跟訓練端的整數規格逐位元一致。
    - 功耗要打贏對應的 ANN 版本。
    - 跟 GENX320 的 [`ps_host_if` 替換](../../GENX320/Todo/ps_host_if_replacement_todo.md)平行進行。
- 一個 Plan 是一大塊功能，底下拆成 Part，每個 Part 一份 spec。

| Plan | 做什麼 | 狀態 | spec |
|---|---|---|---|
| SaltConv | conv 層事件驅動 RTL：從介面做到兩層串接 conv1 → conv2，跟訓練端逐位元相同 | 完成 | [SaltConv-Spec/](SaltConv-Spec/) |
| SaltFC | FC 層 RTL 跟層外的模組(膜電位暫存器、conv → FC 轉接)，串成整條網路 conv1 → conv2 → FC 跟訓練端逐次比對，再做合成量測 | 完成 | [SaltFC-Spec/](SaltFC-Spec/) |
| 時間處理 | µs 換 ms、時間戳記繞回(conv 掃描、FC 過期標記)，整條網路打開這些功能量 4.8 ns | 完成 | [時間處理-Spec/](時間處理-Spec/) |
| 串通 PS-PL | PS 送事件進 PL 的網路，PL 把輸出送回 PS，確認整個系統串得起來 | 還沒開始 | [串通PS-PL-Spec/](串通PS-PL-Spec/) |
| 事件輸入 | GenX320 的事件(`EvtDecoder` 的輸出)接進 conv1 | 還沒開始 | — |
| 系統整合 | 網路接進實際的 KV260 設計：跟 `EvtDecoder` 的時脈、反壓，PS 還收不收相機事件 | 還沒開始 | — |
