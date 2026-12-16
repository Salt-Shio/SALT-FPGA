# SaltConv Part 1 輸入 FIFO

狀態：部分規則被後面的 Part 改過

## 範圍

- 每層輸入端的事件緩衝：上游送來的事件先存著，層內一次拿最前面那筆。
- 只認 `DATA_WIDTH` 位元的資料進出，不管裡面裝什麼欄位。
    - pack/unpack 是呼叫端的事。
- 不做輸出端的緩衝。

## 決策與理由

- 只有輸入端有 FIFO：輸出端靠 bitmask 排序送出，下游 `ready=0` 時直接反壓，卡住整條內部管線。
- 獨立成參數化寬度的可重用模組，自己寫，不用 Xilinx IP：
    - 深度小(現行 16)，用不到 BRAM 的管理能力。
    - 介面是分欄位，套 AXI4-Stream IP 反而要多包一層 pack/unpack。
- 讀出端維持 FWFT：`rd_data` 直接是最前面那一筆，`rd_valid && rd_ready` 那一拍才移走(SaltConv Part 7 pipeline 無腦版 定)。靠它成立的兩件事：
    - 同一拍看下游 ready、同一拍決定拿不拿事件，讀出端不用另加 skid buffer。
    - 換事件那一拍直接用 FIFO 最前面那筆送讀位址，不多花拍數。
    - 一般模式(這拍讀、下一拍資料才出來)的話，資料出來時已經離開 FIFO，收不下就要另一格存，等於讀出端要再加 skid buffer，每筆事件也多 1 拍。
- 寫入端 `wr_ready = !full`，`full` 是暫存器，不看讀出端：上一層看到的 ready 不會跟這一層的控制串在一起，層跟層之間不用另加 skid buffer(SaltConv Part 7 pipeline 無腦版 定)。
- `full`、`empty` 是 push/pop 驅動的狀態暫存器，不是看讀寫指標的組合邏輯：不用預留一格，可以用滿 `DEPTH`。
- 資料陣列用 distributed RAM(`ram_style = "distributed"`)：
    - 深度小，讀出要組合邏輯(FWFT)，BRAM 讀出要多 1 拍。
    - 資源類型寫明，不交給 Vivado 依大小判斷(SaltConv Part 7 pipeline 無腦版 加)。
- 資料陣列的寫入放在沒有 reset 的 `always_ff`(SaltConv Part 7 pipeline 無腦版 改)：
    - 放在有非同步 reset 的 `always_ff` 裡，合成報 `Synth 8-7137`(Set、reset 同優先)，推不出 distributed RAM，16 格 × 29 位元全部變成暫存器(conv1 589 個 FF 裡約 464 個)。
        - 移出來之後是 18 個 LUT 當記憶體。
    - reset 期間就算寫進去，`w`、`r`、`empty` 都被 reset，讀不到，介面行為不變。
    - 依據：UG949「Memory arrays should not be reset」、UG901 Coding Guidelines「Do not asynchronously set or reset registers」。
- 深度開大換 BRAM：parameter `USE_BRAM = 1`。BRAM 讀出多 1 拍，頭那筆是上一拍才寫進去時，那一拍 `rd_valid = 0`。要判斷 FIFO 空了的模組看 `empty` port，不看 `rd_valid`，換 LUT 或 BRAM 外部不用改。(串通 PS-PL Part 4 結果送出 改)

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/lib/EventFIFO.sv`(SaltFC Part 0 專案結構 搬到 lib，兩層共用)。
- parameter：`DATA_WIDTH`、`DEPTH`(預設值是佔位)，`USE_BRAM`(預設 0，LUT)(串通 PS-PL Part 4 結果送出 加)。
- port：
    - `clk`。
        - `rst_n`(低態有效，非同步觸發、同步釋放)。
    - 寫入端：`wr_valid`、`wr_ready`、`wr_data`。
    - 讀出端：`rd_valid`、`rd_ready`、`rd_data`。
    - `empty`：裡面一筆都沒有(串通 PS-PL Part 4 結果送出 加)。
- 行為：
    - push $=$ `wr_valid && wr_ready`。
        - pop $=$ `rd_valid && rd_ready`。
    - `wr_ready = !full`。
        - LUT 版 `rd_valid = !empty`。BRAM 版頭那筆是上一拍才寫進去時 `rd_valid = 0`，其他時候 `!empty`(串通 PS-PL Part 4 結果送出 改)。
    - LUT 版 `rd_data = mem[r]`，組合邏輯讀。BRAM 版是讀出暫存器，每拍讀這拍過後的讀指標(串通 PS-PL Part 4 結果送出 改)。
    - 讀寫指標到 `DEPTH-1` 之後回到 0。
- SaltConv 的接法：
    - 一格是 $\{t,c,y,x\}$。
    - `in_ready` 是 FIFO 的 `wr_ready`，神經元記憶體清除期間再強制成 0(SaltConv Part 7 pipeline 無腦版 接)。

## 驗證

- testbench `sim_1/new/lib/tb_event_fifo.sv`，腳本 `scripts/lib/run_tb_event_fifo.tcl`。
- 答案不用答案檔：
    - testbench 用 SystemVerilog queue 當參考模型，每次真的發生 push/pop 才更新，逐筆比 `rd_data`。
    - 每一段檢查 `wr_ready`、`empty`，每拍照參考模型比 `wr_ready`、`empty`、`rd_valid`(串通 PS-PL Part 4 結果送出 改)。
- 情況：reset 後的初始狀態、單筆 push/pop、push 到 full、full 時只寫(要被擋)/只讀/同時讀寫、pop 到 empty、empty 時只讀(要被擋)/只寫/同時讀寫、指標繞圈(次數遠超過 `DEPTH`)、每拍同時 push + pop、隨機交握，寫到滿再讀到空、讀寫到一半 reset(串通 PS-PL Part 4 結果送出 加)。
- 參數組：`DATA_WIDTH = 8`、`DEPTH = 16`，`USE_BRAM` 0、1(串通 PS-PL Part 4 結果送出 改)。
