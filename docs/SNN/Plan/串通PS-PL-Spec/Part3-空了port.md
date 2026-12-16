# 串通 PS-PL Part 3 空了port

狀態：部分規則被後面的 Part 改過

## 範圍

- 起因：上板時要知道一筆樣本什麼時候跑完，串通 PS-PL Part 4 結果送出才能送帶 TLAST 的結尾。testbench 用 `net_idle()` 直接讀網路內部的訊號判斷，上板看不到內部，要電路自己報。
- 要解決的：`SaltConv`、`ConvToFCAdapter`、`SaltFC` 各開一個輸出 `idle`，報「這一拍我裡面沒有東西」。`SaltConvFCNet` 把它們合成一條 `idle`。
- 不含：
    - 「事件都送完了」(帶 last 的那筆被 conv1 收下)、跟 `idle` AND 成「這筆樣本跑完」：串通 PS-PL Part 5 接網路上板比對 的頂層，規則在 [Part 說明](README.md)「判斷跑完」。
    - 帶 TLAST 的結尾、把 `update_done` 打包：串通 PS-PL Part 4 結果送出。
    - `SaltConvNet`、`scripts/net/SaltStressNet.sv`：上板用不到，不接 `idle`。

## 決策與理由

### 為什麼每個模組開 port

- 每個模組自己報空了，頂層 AND 起來。
- 理由：testbench 看得到網路內部，上板看不到。固定等一段時間要估最壞拍數，估錯會漏。
- 性質是 debug 用：網路本身不用它，只給頂層判斷跑完。

### `idle` 是什麼意思

- `idle = 1`：這一拍模組裡沒有事件，也沒有東西正在送出。該交出去的都已經在前面的拍子交完。
- 只講這一拍：兩筆事件中間的空檔也是 1，分不出是空檔還是全部做完。分得出來的是頂層，它另外知道最後一筆進網路了沒(串通 PS-PL Part 5 接網路上板比對)。

### 各模組的條件

- 照 testbench 的 `net_idle()`，用的都是模組裡已經有的訊號：

| 模組 | 條件 | 訊號 |
|---|---|---|
| `SaltConv` | FIFO 沒有事件 | `fifo_empty`(FIFO 的 `empty`，串通 PS-PL Part 4 結果送出 改) |
| `SaltConv` | 事件暫存器那筆的 o_c 都送過讀位址了 | `event_all_read`(= `next_from_fifo`) |
| `SaltConv` | 管線每一級都沒有 o_c | `pipe_valid[1..L]` 全 0 |
| `SaltConv` | 不在清除 | `!clearing` |
| `SaltConv` | 不在掃描 | `!scan_hold`(`STALE_CLEAR = 0` 時固定 0) |
| `ConvToFCAdapter` | 暫存器裡沒有事件 | `!event_valid` |
| `SaltFC` | FIFO 沒有事件 | `fifo_empty`(FIFO 的 `empty`，串通 PS-PL Part 4 結果送出 改) |
| `SaltFC` | 管線每一級都沒有列 | `pipe_valid[1..L]` 全 0 |
| `SaltFC` | 沒有膜電位正在送 | `!membrane_valid` |
| `SaltFC` | 不在清除 | `!clearing` |
| `SaltConvFCNet` | 上面四個模組都空 | `idle` 全 1 |
| `SaltConvFCNet` | 這一拍沒有送出更新 | `!update_done` |

- 送不出去的 spike 停在最後一級時，`stall` 讓那一級的 `pipe_valid[L]` 保持 1，已經算在「管線每一級」裡，不另外加條件。
- `SaltConv` 的「事件暫存器那筆的 o_c 都送過讀位址了」是實作後加的：
    - 原本照 `net_idle()` 只有 FIFO、管線、清除、掃描四項。
    - 看到什麼：`tb_salt_conv_fc_net_stale_clear` 兩組各約 180 次「上一拍 `idle` = 1 而且沒收新事件，這一拍 `idle` = 0」，每一次都是 conv1(一次是 conv1、conv2 一起)，當時掃描、清除、FIFO 都是 0，管線卻多了一個 o_c。
    - 原因：一筆事件從 FIFO 拿進事件暫存器後，o_c 一拍一個送讀位址。讀到一半刻度到了，掃描擋住下一個 o_c，等管線全部寫回才開始讀。掃描結束那一拍 FIFO、管線都空、掃描也結束，`idle` 報 1，可是事件暫存器還有 o_c 沒讀，下一拍又進管線。
    - 只有掃描會這樣：其他擋住下一個 o_c 的情況(停住、等前一個 o_c、讀寫衝突)擋的時候管線裡一定有東西。`SaltFC` 沒有掃描，不加。
    - 上板的影響：最後一筆事件被掃描切開時，掃描結束那一拍頂層會判成跑完，結尾送在剩下 o_c 的更新之前。
    - 改成：加這一項，testbench 的 `net_idle()`、conv 單層的 `dut_idle()` 也加。
- `event_all_read` 跟 `next_from_fifo` 是同一條線，另取名字給 `idle` 用：`next_from_fifo` 在原本的地方問的是「下一個 o_c 從哪裡來」，`idle` 問的是「這筆事件的 o_c 送完了沒」。整個換名會讓原本那 6 處讀起來要多繞一步，也破壞跟 `SaltFC` 同名的對稱。
- FC 的過期標記(`event_time_stale`)不算：它只在下一筆事件進來時才用到，自己不產生輸出。

### `SaltConvFCNet` 多看 `update_done`

- `update_done` 比 FC 最後一次送膜電位晚 1 拍。例：一筆事件 3 列在第 50~52 拍寫回，FC 在第 51~53 拍送 `membrane_valid`，`update_done` 在第 54 拍。各層第一次全空也是第 54 拍。
- 不看的話，結果打包在第 54 拍同時收到最後一筆更新跟「跑完了」，要自己排先後，結尾排在前面，DMA 收到 TLAST 就結束傳輸，最後一筆更新會丟掉。
- 看了之後第 55 拍才是 1，跟各層同一條規則：conv 停在最後一級的 spike、FC 正在送的膜電位都算沒空，網路正在送的 `update_done` 也算沒空。
- 用 `idle` 的電路不用知道網路裡有幾層、晚幾拍。

### port 的形式

- 名字 `idle`，組合邏輯直接輸出，不加暫存器。
- 理由：
    - 每一拍跟 testbench 的判斷在同一拍比。
    - 這條線只往頂層判斷跑完走，不回到網路裡，不在網路的關鍵路徑上。

### reset 後掃描第 0 格的那一下

- `STALE_CLEAR = 1` 時，清除結束那一拍 conv 的 `idle` 是 1，下一拍開始掃描第 0 格又變 0，掃完(`READ_LATENCY` + 2 拍)再變 1。
    - 原因：reset 後「現在」= 0 剛好在刻度 0。清除結束那一拍 `StaleScan` 才看到刻度到了，下一拍才進入掃描。
- 不改電路：
    - 那一拍裡面確實沒有東西，`idle = 1` 是照實報。
    - 上板沒影響：那時最後一筆還沒進網路，頂層不拿它判斷跑完。
- 代價：「沒收新事件，`idle` 就不會從 1 掉回 0」在 reset 後到第一筆事件之前不成立。驗證的行為檢查從第一筆事件被收下之後才開始。

## 實作規則

- 每個模組的 `idle` 放在 port 列表最後。

| 檔案 | `idle` | 放在哪一段 |
|---|---|---|
| `conv/SaltConv.sv` | `fifo_empty && event_all_read && pipeline_empty && !clearing && !scan_hold`(串通 PS-PL Part 4 結果送出 改) | 第 6 段最後 |
| `fc/ConvToFCAdapter.sv` | `!event_valid` | 第 2 段最後 |
| `fc/SaltFC.sv` | `fifo_empty && pipeline_empty && !membrane_valid && !clearing`(串通 PS-PL Part 4 結果送出 改) | 第 5 段最後 |
| `net/SaltConvFCNet.sv` | 四個模組的 `idle` AND `!update_done` | 新開第 6 段「空了」 |

- `SaltConv` 的 `pipeline_empty`(管線位置 1..L 都沒有 o_c)原本寫在掃描的 generate 區塊裡，只有 `STALE_CLEAR = 1` 才有。搬到第 4 段 `pipe_valid` 後面，掃描跟 `idle` 共用。
- `SaltConv` 第 2 段 `next_from_fifo` 旁邊加 `event_all_read = next_from_fifo`。
- `SaltFC` 照同一個名字在第 3 段 `pipe_valid` 後面加 `pipeline_empty`。
- `SaltConvFCNet` 例化時接各模組的 `idle`(`conv1_idle`、`conv2_idle`、`conv_to_fc_idle`、`fc_idle`)。檔頭的段落清單加第 6 段。
- 例化 DUT 用 `.*` 的 testbench 都要宣告 `logic idle`，不然編不過：`tb_salt_conv_common.svh`、`tb_salt_fc_common.svh`、`tb_salt_fc_no_spike.sv`、`tb_salt_fc_stale_clear.sv`、`tb_conv_to_fc_adapter_common.svh`、`tb_salt_conv_fc_net_common.svh`。
- 其他用具名連接例化的地方(`SaltConvNet`、`SaltStressNet`)不接 `idle`。

## 驗證

### testbench 加的三種檢查

- 加在上面 6 份 testbench。三份 SaltFC 的檢查相同，收成 `fc/tb_salt_fc_idle_check.svh`，跟 `tb_salt_fc_membrane_check.svh` 一樣 `include`，三支腳本的模擬集檔案清單跟著加。

| 檢查 | 怎麼做 | 抓什麼 |
|---|---|---|
| 每拍比對 | `idle` 跟 testbench 原本的判斷每一拍相同 | 極性接反、漏接一層、條件接錯訊號 |
| 行為檢查 | 不看內部訊號，規則見下面 | 條件少一項 |
| 樣本結束看 `idle` | 判斷樣本結束改看 DUT 的 `idle`，之後照原本多跑幾拍查多寫、多送 | `idle` 太嚴、永遠不變 1(撞到原本的「跑了 N 拍還沒結束」) |

- 每拍比對的對象：

| testbench | 比對的對象 |
|---|---|
| `tb_salt_conv_common` | `dut_idle()` |
| `tb_salt_fc_common`、`tb_salt_fc_no_spike`、`tb_salt_fc_stale_clear` | `dut_idle() && !membrane_valid` |
| `tb_conv_to_fc_adapter_common` | `!dut.event_valid` |
| `tb_salt_conv_fc_net_common` | `net_idle() && !update_done` |

- 行為檢查的規則，從這筆樣本(或這條串流)第一筆輸入被收下的下一拍開始查：
    - `idle = 1` 的那一拍，DUT 的輸出都是 0：`out_valid`(conv、轉接模組、開 spike 的 FC)、`membrane_valid`(開膜電位的 FC)、`update_done`(網路)。
    - `idle = 1` 而且這一拍沒有收進輸入(`in_valid && in_ready` 是 0)，下一拍 `idle` 還是 1。
    - 為什麼抓得到條件少一項：漏掉的那一項代表有東西留在模組裡卻報空了。那個東西下一拍會往前走，不是讓別的條件變 1(`idle` 掉回 0)，就是變成輸出，兩種都違反規則。例：conv 漏了 FIFO，事件剛寫進 FIFO、管線還空的那拍報 1，下一拍事件進管線，`idle` 變 0。
- 樣本結束改看 `idle` 之後，`tb_salt_conv_fc_net_common` 的 `done` 拍數(log 的 latency 行)在最後一筆更新那拍會晚 1 拍。只印不比，不影響通過條件。
- `tb_conv_to_fc_adapter_common` 本來就是全部送完之後固定多跑幾拍，結束方式不改。

### 照樣要通過

- 上面 6 份 testbench 腳本的全部參數組都 ALL PASS(`run_tb_salt_conv.tcl`、`run_tb_salt_fc.tcl`、`run_tb_salt_fc_no_spike.tcl`、`run_tb_salt_fc_stale_clear.tcl`、`run_tb_conv_to_fc_adapter.tcl`、`run_tb_salt_conv_fc_net.tcl` 的三支 testbench 含 `tb_salt_conv_fc_net_stale_clear`)。
- 只加 port，DUT 的其他行為不變。

### 反向測試

- 一次拿掉 RTL `idle` 的一項，要 FAIL。跑完還原。

| 拿掉哪一項 | 跑哪支 | 原本預期哪個檢查抓到 | 實際 |
|---|---|---|---|
| `SaltConv` 的 FIFO | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對 |
| `SaltConv` 的事件暫存器(`event_all_read`) | `tb_salt_conv_fc_net_stale_clear` | 行為檢查 | 每拍比對、行為檢查 |
| `SaltConv` 的管線 | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對(印出的 20 筆) |
| `SaltConv` 的掃描 | `tb_salt_conv_fc_net_stale_clear` | 行為檢查 | 沒抓到 |
| `SaltConv` 的清除 | `tb_salt_conv_ready_high` | 每拍比對 | 每拍比對 |
| `ConvToFCAdapter` 的暫存器 | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 沒抓到 |
| `ConvToFCAdapter` 的暫存器 | `tb_conv_to_fc_adapter_ready_random`(看了結果才加) | — | 每拍比對、行為檢查 |
| `SaltFC` 的 FIFO | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對、行為檢查、樣本提早結束 |
| `SaltFC` 的管線 | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對、行為檢查、樣本提早結束 |
| `SaltFC` 的膜電位 | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對、行為檢查 |
| `SaltFC` 的清除 | `tb_salt_fc_ready_high` | 每拍比對 | 每拍比對 |
| `SaltConvFCNet` 的 `!update_done` | `tb_salt_conv_fc_net_input_high` | 行為檢查 | 每拍比對、行為檢查 |

- 清除那兩項只有每拍比對抓得到：清除只在 reset 之後、第一筆事件之前，行為檢查不查這段，少了這一項也不會有輸出。
- 「樣本提早結束」：`idle` 太早變 1，樣本結束時 FC 更新的次數比答案少一次。
- 跟原本預期不同的三處，看了結果才補說明，通過條件不變(拿掉之後要 FAIL)：
    - `SaltConv` 的 FIFO、管線只有每拍比對抓到：`input_high` 是 conv1 收得下就送，少了這一項而錯報 1 的那幾拍剛好都有新事件進來，不符合行為檢查「沒收新事件」的前提。
    - `ConvToFCAdapter` 的暫存器在整條網路抓不到：暫存器只放一拍，這一拍 FC 或 conv 通常還在忙，`idle` 照樣是 0。改用轉接模組自己的 testbench，兩種檢查都抓到。
    - `SaltConv` 的掃描哪裡都沒抓到：掃描只在「現在」被新事件往前推時開始，這幾支 testbench 裡推動「現在」的那筆事件掃描期間還在 FIFO 或事件暫存器，conv 已經因為別的條件報 0。保留這一項：只有 1 個 o_c 的 conv(事件在掃描開始前就全部送進管線)、conv2 要掃的格子比 conv1 多時，會只剩掃描在忙，目前的參數碰不到。列在 TODO「沒測到的」。

### 合成

- `scripts/net/synth_salt_conv_fc_net.tcl` 繞回、飽和兩版，開 `stale_clear`，4.8 ns，跟時間處理 T5 開 STALE_CLEAR 量測 同一組設定。
- 改前改後各跑一次，通過條件：
    - 合成後(`util_synth.rpt`)只多 `idle` 的幾顆 LUT，FF、`bram_regs.txt` 不變。`pipeline_empty` 搬位置不應該改變電路。
    - 布局繞線後 WNS 是正的。
- 通過條件是看了結果才改的：
    - 原本寫「每個 path group 的 WNS 不變差」。
    - 看到什麼：第一次改後(還沒加 `event_all_read`)合成後只多 3 顆 LUT，FF、BRAM 暫存器相同，但布局繞線後 WNS 繞回 +0.150 → +0.266、飽和 +0.247 → +0.147，各 path group 有升有降，最差的路徑在 conv2 裡面的乘法，不經過 `idle`。
    - 改成上面兩條：電路只差幾顆 LUT 時，布局繞線重排一次，各路徑的餘裕本來就會上下跳，比每個 path group 量的是布局的隨機變動，不是這個 Part 的改動。
- 加了 `event_all_read` 之後，飽和版合成後 LUT 反而少 11 顆，不符合「只多 `idle` 的幾顆 LUT」。查合成後的分層資源，差異全在 conv1：合成器把 `neuron_memory_clear` 跟共用清除位址的 `stale_scan`、`neuron_memory` 合在一起最佳化，FF 相同。接受，數字跟原因在 Record。
- 數字寫進 Record。
