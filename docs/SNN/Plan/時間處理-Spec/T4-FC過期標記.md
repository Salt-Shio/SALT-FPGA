# 時間處理 T4 FC 過期標記

狀態：現行

## 範圍

- FC 的時間戳記繞回(問題見時間處理 T3 conv 掃描)：FC 整層共用一個 $t_{last}$ 暫存器，不用掃記憶體，改用一個過期標記。
- 共用 SaltConv 的開關 `STALE_CLEAR`。
    - 整條網路開開關的量測在時間處理 T5 開 STALE_CLEAR 量測。

## 決策與理由

- 每拍算「現在 − `event_time`」($W$ 位元減法，`event_time` 就是下一筆事件的 $t_{last}$)，最高位是 1(年紀 ≥ $2^{W-1}$)就設標記。
- 設了就保持，到交給下一筆事件才清：真實年紀超過 $2^W$ 之後減法又變小(例：$W=16$、`event_time` = 1,000，「現在」66,540 存成 1,004，算出 4)。
- 不寫 0：
    - 標記交給下一筆事件，那筆事件每一列都用 $A=0$ 算，$0\cdot\hat V+q$ 跟電位寫 0 的 $A\cdot0+q$ 相同。寫 0 的話要停事件、BRAM 一個位址一列要寫 $n_{row}$ 次。
    - 下一筆事件本來就讀寫每一列。
- 標記跟著 $t_{last}$ 走：
    - `event_time`、`event_last_time`、每個管線位置(`pipe_last_time`)旁邊各一份。
    - 拿新事件那一拍交接(偵測用的交給這筆事件、自己清 0)。
    - 每一列讀的時候取哪一份跟 $t_{last}$ 相同。每一列要自己帶：列重疊時，前一筆的後幾列還在算，時間暫存器可能已經換成下一筆。
- 換事件那一拍不另外看當下的判斷：標記用得到的情況(真實 $\Delta t\ge2^W$)，年紀在換事件之前就到過 $2^{W-1}$。
- 前提跟 conv 相同，不加新的：
    - 「現在」每次往前跳要小於 $2^{W-1}$(網路裡 conv 的 $J$ 更嚴)，年紀才一定會落在 $2^{W-1}\sim2^W$ 被看到。
    - 「現在」減掉還沒處理的最舊事件 < $2^{W-1}-\Delta t_{\max}$，標記到的下一筆真實 $\Delta t$ 才一定超過 $\Delta t_{\max}$。
- 「換成 $A=0$」寫在 SaltFC 裡 `DecayLookup` 後面，`DecayLookup` 不改。
    - reset 時標記 0。
    - `STALE_CLEAR = 0` 時沒有標記電路。
- 驗證只測 SaltFC(使用者交給 agent 選)：
    - testbench 直接餵 FC 事件、直接給「現在」，每種隔法都排得出來。
    - 另外把時間處理 T3 conv 掃描 那支整條網路的 testbench 打開 FC 標記重跑。沒選延用 T3 的串流：FC 什麼時候收到事件要靠 conv2 何時 fire 回推，很難剛好落在 $2^W\sim2^W+\Delta t_{\max}$。

## 實作規則

- `fc/SaltFC.sv`，參數 `STALE_CLEAR`(預設 0)：
    - 第 1 段：`event_time_stale`、`event_last_time_stale`(generate `stale_mark`，`event_time_age` = `current_time - event_time`)。
    - 第 2 段：`read_last_time_stale`(跟 `read_last_time` 同一個二選一)。
    - 第 3 段：`pipe_last_time_stale[1..L]`(generate，跟 `pipe_last_time` 一起推)。
    - 第 4 段：
        - `DecayLookup` 的輸出叫 `table_decay_code`。
        - `STALE_CLEAR = 1` 時 `decay_code` = 位置 $R$ 那一列帶的標記 ? 0 ：`table_decay_code`。
- `SaltConvFCNet`、`scripts/net/SaltStressNet.sv` 的 `STALE_CLEAR` 也接到每個 SaltFC：conv 掃描、FC 標記一起開關。

## 驗證

- `STALE_CLEAR = 0`(行為不變)：
    - `SaltConvFCNet` 只合成兩版，改前(HEAD 另開 worktree 跑，跑完刪掉)改後 `util_synth.rpt`(去掉表頭)、`bram_regs.txt` 逐行相同，警告種類、個數相同。
    - `tb_salt_fc_no_spike` 全部、`tb_salt_fc_ready_high` R2C2 重疊、`tb_salt_conv_fc_net_input_high` $n_{col}=4$ ALL PASS(含拍數比對)。
- `STALE_CLEAR = 1`：
    - 新 testbench `tb_salt_fc_stale_clear`，答案 `scripts/fc/gen_salt_fc_stale_clear_ref.py`，腳本 `scripts/fc/run_tb_salt_fc_stale_clear.tcl`。
    - 答案檔、資料檔(`salt_fc_stale_clear_*`)在 `sim_1/new/fc/ref/`，不大，進 git。
    - 輸入(一條、不 reset、120 筆、到 21,249 ms)：
        - 先 12 筆密集事件，之後 9 段，每段一筆跟上一筆隔 2,048、2,100、2,123、2,124、600、4,106、1,500、50、6,149 ms，再接 11 筆密集事件(彼此隔 0~8 ms)。
        - src 固定 seed 亂數。
    - 沒有標記會算錯的是 2,048(繞回後 $\Delta t=0$，$A=1.0$)、2,100(52)、2,123(75)、4,106(兩圈，10)、6,149(三圈，5)這 5 段的第一筆：腳本用 `reference_model` 的更新算式拿繞回後的 $\Delta t$ 再算一次，不同的剛好是這 5 筆，不是就報錯。2,124(76)、600、1,500 查表本來就 $A=0$，50 在表內不標記。
    - 答案：
        - 訓練端 salt 整數版(開軌跡)跟逐筆迴圈互相比對，用完整時間算，答案檔時間 mod $2^W$，in 行多一欄完整時間。
        - $n_{col}=4$ 的權重檔、衰減表檔跟 `sources_1/mem` 匯出的相同。
    - 「現在」由 testbench 給：
        - 一筆被收下時 = 它的完整時間。
        - 下一筆跟「現在」隔超過 300 ms 時，等 SaltFC 空下來，每 3 拍往前 300 ms，隔不到 300 才送。
        - 隔不到 300 的直接送。每拍檢查上面兩條前提。
    - 涵蓋：
        - 帶標記拿進來的事件(marked_event)。
        - 帶標記、繞回後 $\Delta t$ 在表內(marked_in_table，要等於答案裡沒有標記會算錯的筆數)。
        - 位置 $R$ 那一列的標記跟正在讀的這筆不同(mark_overtaken，$R\ge2$、$n_{row}>L$ 才碰得到，其他設定不要求)。
    - 參數組：訓練端輸出層繞回、飽和 × $n_{col}$ 4、1 × (R2C2 重疊、R1C1)，`TIME_WIDTH` 11、FIFO 16。
    - 反向測試要抓到：
        - 標記一律當 0(第一個錯在隔 2,048 那筆)。
        - 位置 $R$ 改用暫存器的標記、不用每一列帶的(只有 $n_{col}=1$、R2C2 的組 FAIL：$n_{row}\le L$ 時下一筆的第 0 列要等上一筆第 0 列寫回，$R=1$ 時最後一列在拿進下一筆那一拍算 $A$，其他組本來就碰不到)。
        - 標記不保持、每拍照判斷結果(第一個錯在隔 2,123 那筆：「現在」一步一步往前時先跨過一圈，年紀又變小)。
- 時間處理 T3 conv 掃描 那支 `tb_salt_conv_fc_net_stale_clear` 重跑(conv 掃描、FC 標記一起開，答案不用重產)，兩版 ALL PASS、寫回次數跟 T3 相同。這條串流 FC 有一次隔 1,989 ms(超過門檻 1,024)，標記會設，那筆真實 $\Delta t$ 本來就超過 $\Delta t_{\max}$：在真實串接下測到「設了不誤傷」。
