# SaltFC Part 3 輸入 FIFO

狀態：現行

## 範圍

- SaltFC 輸入端的事件緩衝。

## 決策與理由

- 直接用 `lib/EventFIFO`，不寫新模組：規則跟 conv 相同(SaltConv Part 1 輸入 FIFO)，只差一格裝的欄位。
- 例化寫在 SaltFC 本體，跟 pipeline 一起做(SaltFC Part 8 pipeline 整合)。
- 每一層的 FIFO 都在自己的輸入端，不是放在兩層中間的獨立模組，也不分 conv 版、FC 版。
    - 層跟層之間要換格式的，在寫進下一層的 FIFO 之前換好(SaltFC Part 10 conv 轉 FC 轉接)。

## 實作規則

- 一格是 $\{t,\text{src}\}$。
    - `in_ready` 是 FIFO 的 `wr_ready`，神經元記憶體清除期間再強制成 0。

## 驗證

- 模組本身由 `tb_event_fifo` 驗。
    - 接進 SaltFC 的部分由整層 testbench 驗(SaltFC Part 8 pipeline 整合)。
