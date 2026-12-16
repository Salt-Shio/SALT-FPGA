# SaltFC Part 11 整條網路比對

狀態：部分規則被後面的 Part 改過

## 範圍

- 整條網路 conv1 → conv2 → `ConvToFCAdapter` → SaltFC → `FCMembraneRegister` 放進同一個頂層，軟體跟硬體每一層、每一次更新的 $(t,\hat V)$、每一個 spike 都要對上。
- 在這之前各段都單獨比過(SaltConvNet 的輸出跟最終狀態、SaltFC 吃訓練端 conv2 的輸出)，硬體 conv2 接硬體 FC 也對是推論，沒跑過。
- 合成量測在 SaltFC Part 12 合成量測。

## 決策與理由

- 頂層 `net/SaltConvFCNet` 直接例化這五個模組，不經過 `SaltConvNet`(使用者要求重新接，`SaltConvNet` 跟它的 testbench 不動)。SaltFC 是輸出層，固定不 fire、開膜電位輸出。
- 樣本用 test 前 10 筆，跟單層測試同一批。
    - 答案照之前的做法由腳本叫訓練端的 salt 算(遷移到新訓練端 改)。
    - 不用訓練端存的 `reference.npz` 比：
        - 它跟 `eval/test_outputs.npz` 欄位相同，每筆樣本只有輸出層最後的 $\hat V$、每層 spike 總數、溢位與截斷旗標，比不到逐次更新。
        - 新訓練端不存逐筆結果，腳本不再比 spike 數跟 `v_final_int`(遷移到新訓練端 改)。
- catch-up 比對時跳過：
    - 訓練端壓縮佇列後補一步(每顆神經元衰減到這一層最後一筆輸入事件的時間，權重 0)，讓 `v_final` 等於「每筆事件每顆都走一步」的密集版。
    - 不影響 spike、下一層的輸入。硬體只在事件來時更新，不做這一步。conv 的逐次更新拿掉最後那一步，最終狀態比 catch-up 之前的值。
    - FC 每筆事件更新全部神經元，catch-up 的 $\Delta t$ 一律是 0。
- 比對項目：
    - conv1、conv2 每一次更新：寫回神經元 BRAM 那一拍的 bank、位址、$(t,\hat V)$，依 bank 照順序比，不能多寫、少寫。寫入開關是 `compute_cycle && 候選合法`，停住的拍子不寫，每筆事件碰到的每顆神經元剛好寫一次。
    - 每個 spike：conv1 → conv2、conv2 → 轉接模組、轉接模組 → SaltFC 三個介面交握成功那一拍逐筆比。
    - FC 每一次更新：每次 `update_done` 比 10 顆的 `membranes`、`update_time`，次數等於 FC 的輸入事件數。
    - 三個介面的握手規則。
        - 樣本結束時兩層 conv 的最終狀態。
- 參數組：
    - 繞回、飽和 × (FC $n_{col}=4$、FIFO 16，實際設定，FC $n_{col}=1$、FIFO 2，FC 每筆事件 10 拍，逼出反壓)，共 4 組。
    - $R=2,C=2$ 重疊。
- testbench 只差上游怎麼餵(這條網路最後是膜電位輸出，沒有 ready)。
    - 各介面被擋的拍數只印在 log，不當通過條件。
- 答案檔(每個約 37 MB，幾乎都是 conv 的逐次更新)不進 git，跑模擬前用腳本產生。
    - FC 的權重檔、衰減表檔照常進 git。

## 實作規則

- 檔案：
    - `SaltNET/SaltNET.srcs/sources_1/new/net/SaltConvFCNet.sv`，照事件流程分 5 段(conv1、conv2、轉接、FC、膜電位暫存器)。
    - 時間處理 T2 現在 起第 1 段是「conv1、現在」。
    - 串通 PS-PL Part 3 空了port 起加第 6 段「空了」：輸出 `idle` = 四個模組的 `idle` AND `!update_done`(串通 PS-PL Part 3 空了port 加)。
- conv2 輸出形狀、FC 的 $n_{in}$、層間位寬都在頂層推出來。
- SaltFC 固定 `SPIKE_OUTPUT = 0`、`MEMBRANE_OUTPUT = 1`、`SHARED_THRESHOLD = 0`。
    - spike 輸出不接、`out_ready` 接 1。
- 答案檔格式(`sim_1/new/net/ref/salt_conv_fc_net_SAT<0|1>.txt`)：每筆樣本 `sample <in> <conv1_out> <conv2_out> <conv1_write> <conv2_write> <conv1_state> <conv2_state>`，接 `in <x> <y> <c> <t>`、`conv1_out <o_c> <o_y> <o_x> <t>`、`conv2_out <o_c> <o_y> <o_x> <t> <src>`、`conv1_write`/`conv2_write <row_bank> <col_bank> <addr> <V̂> <t>`、`fc_update <t> <V̂_0> … <V̂_9>`、`conv1_state`/`conv2_state <row_bank> <col_bank> <addr> <V̂> <t_last>`，最後 `end <sample_count>`。

## 驗證

- elaborate(non-project `synth_design -rtl`)：
    - 飽和 $n_{col}=4$、繞回 $n_{col}=1$ 都展開、port 位寬對。
    - `-lint` 新頂層沒有訊息(SaltFC、`NeuronUpdate` 不 fire 時沒用到的訊號照舊)。
- 答案 `scripts/net/gen_salt_conv_fc_net_ref.py`：
    - 單層腳本跟著改(行為不變)：
        - `gen_salt_conv_ref.py` 的逐筆迴圈多回傳 `writes`(每一次更新，照硬體順序)，官方 forward 加 `trace`。
        - 抽出 `load_trained_version`(讀量化模型、test 樣本)、`trained_layer_model`、`bank_location`，`gen_salt_fc_ref.py` 改用同一套。重產的單層答案檔、資料檔要跟 HEAD 逐 byte 相同。
    - conv 每一次更新交叉比對：
        - 逐筆迴圈的 `writes` 依神經元(`o_c·H·W + o_y·W + o_x`，channel 在最外層)分開，跟官方軌跡每顆前 n_real 步的 `v_steps`、`step_times`、`fired` 逐次比。
        - n_real 從 `step_is_real` 的步數拿(catch-up 那一步跟補齊的步是 False)，並確認真事件的步都在最前面。
- testbench `tb_salt_conv_fc_net_common.svh` + `_input_high.sv`(conv1 收得下就送)、`_input_random.sv`(每拍 7 成機率送)，腳本 `scripts/net/run_tb_salt_conv_fc_net.tcl`(支援 `NAME:value` 篩參數組，找不到答案檔時提示先跑答案腳本)。conv 的寫 port、記憶體快照用 generate 裡的 assign / `always @(snapshot_request)` 搬出來，判斷都在單一 `initial` 流程。
- $n_{col}=4$、FIFO 16 時 FC 從來沒擋過上游。
    - $n_{col}=1$、FIFO 2 時反壓從 SaltFC 傳回轉接模組、conv2，兩組都要碰到。
- 反向測試要抓到：
    - conv 寫入開關改成 `pipe_valid[L] && 候選合法`(停住的拍子也寫)：停住時寫進去的位址、值都不對，舊的 `tb_salt_conv_net_ready_high`(只比最終狀態)也會 FAIL，所以這項證明不了逐次比對多抓到什麼。
    - 轉接模組 `in_ready` 固定 1：
        - $n_{col}=4$ 照樣 ALL PASS(FC 不擋)。
        - $n_{col}=1$ FAIL(暫存器那筆被蓋掉，SaltFC 少收)。
    - 答案檔改掉 conv2 中間一次更新的 $\hat V$：只有那一次更新報錯，最終狀態、輸出事件都沒報(證明逐次比對比最終狀態多抓到的)。
    - 答案檔改掉 FC 一筆更新的一顆：報 1 個錯。
- 涵蓋(從兩個答案檔數，都在 ALL PASS 的模擬裡)：
    - 同一顆神經元同一毫秒再更新($\Delta t=0$)、兩次更新隔超過衰減表深度、剛好隔 75 ms(conv1)、膜電位夾在上下限(飽和版)、寫回 0、輸入連續兩筆同一毫秒、各層互相反壓都有碰到。其他只在單層測試的人工參數組測過。
    - 沒測到的列在 Records/現況.md。

## 概念

- [電路/FC膜電位輸出.md](../../Concept/電路/FC膜電位輸出.md) 第 2 節：為什麼只有 `update_done` 那一拍的值是完整的一筆。
