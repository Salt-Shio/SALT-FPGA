# 時間處理 T5 開 STALE_CLEAR 量測

狀態：現行

## 範圍

- conv 掃描、FC 過期標記一起打開，整條網路 4.8 ns 還過不過、最長路徑在哪、多吃多少。
    - 時間處理 T3 conv 掃描 量的時候 `STALE_CLEAR` 只開了 conv 掃描。
- 只量測，RTL 不改。

## 決策與理由

- 參數跟 T3 那次相同(SaltFC Part 12 合成量測 的整條網路前兩組加 `STALE_CLEAR = 1`、`SCAN_CELLS_PER_TICK = 1`，`TIME_WIDTH = 16`)，繞回、飽和各一次，才能跟 T3、關掉時直接比。
- 結果資料夾跟 T3 同名，會蓋掉 T3 的：
    - T3 的報告先複製到 scratchpad，比完刪掉。
    - T3 的數字留在 T3 的 Record。

## 實作規則

- `scripts/net/synth_salt_conv_fc_net.tcl <版本> 4.8 stale_clear`，結果在 `SaltNET.runs/conv_fc_net_<版本>_4.8_stale_clear/`。

## 驗證

- 合成腳本確認 12 顆乘法 DSP 都套上 `DONT_TOUCH`。
    - 合成後每顆 BRAM 讀出那一埠的輸出暫存器都併進去(`bram_regs.txt` 跟關掉時相同)。
