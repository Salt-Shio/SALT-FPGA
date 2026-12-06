# SaltConv Part 7 pipeline 無腦版

狀態：整個被 SaltConv Part 8.1 管線化 取代(狀態機拿掉，改成管線位置，現行規則看 Part 8.1、8.2、8.x)。這份保留無腦版當時的設計。

## 範圍

- 把 SaltConv Part 1~6 的模組接成完整的 `SaltConv`，加上指揮每一拍做什麼的狀態機。
- 一個 $o_c$ 占 PROCESS 1 拍加 SENDING $\max(1,k)$ 拍，$k$ 是這個 $o_c$ fire 的個數。
    - conv1($OC=8$)一筆完全沒有 fire 的事件 $1+8\times2=17$ 拍。
- 不做：算的那拍直接送、快路徑的反壓、讀取延遲一般化(留給 SaltConv Part 8.1、8.2)。

## 決策與理由

- 狀態機直接寫在 `SaltConv` 裡，不另開模組：單獨拿出來沒有訓練端的答案可以比，最後都是測整個 `SaltConv`。
- 三個狀態 IDLE、PROCESS、SENDING：
    - IDLE：
        - 等事件。
        - FIFO 空、神經元記憶體清除中都停在這裡。
    - PROCESS：
        - 讀出的資料就緒，$M\times M$ 份膜電位更新一起算，合法候選寫回，$s\land\text{valid}$ 存進 bitmask。
        - 下一拍一定是 SENDING。
    - SENDING：
        - 選擇器挑一個送出，`out_ready=1` 才清 bit。
        - bitmask 會變空時同拍送下一個 $o_c$ 的讀位址。
    - 送讀位址不是獨立的狀態，在 IDLE 或 SENDING 的最後一拍順便做。
- 正在處理的事件存在事件暫存器：換事件那一拍同時要用兩筆事件(送出舊事件最後一個 fire 要舊事件的 $t$，讀位址要新事件的 $x,y,c$)，FIFO 一次只看得到最前面那一筆。
    - 送 $o_c=0$ 讀位址那一拍直接用 FIFO 最前面那筆，拍子結束時存進暫存器。
        - $o_c\ge1$ 的讀位址、算、送出的 $t$ 都用暫存器。
    - 不選「事件留在 FIFO、做完才拿掉」：
        - 每筆事件多 1 拍。
        - 管線化時前一筆還在算、下一筆已經在讀，一定要有這個暫存器。
- 反壓：`out_ready` 直接接進狀態機，`out_ready=0` 時 SENDING 停在原地(不清 bit、不換 $o_c$、不送讀位址、不從 FIFO 拿事件)。
    - 不能不管 `out_ready` 直接送：下一層收不下，spike 就丟了，下一層的膜電位跟訓練端不再一致。
    - 層跟層之間不另加 skid buffer：
        - 每一層輸入端的 FIFO 就是 skid buffer(規則見 SaltConv Part 1 輸入 FIFO 的 FWFT、`wr_ready = !full`)。
        - ready 的組合邏輯只從下一層 FIFO 的 `full` 走到這一層的狀態機，串幾層都一樣長。
    - 反壓最後會傳到 `EvtDecoder`，感測器那端能忍多久另外處理(待決 `FIFO_DEPTH`)。
- 讀寫不會撞同一顆神經元：寫回只在 PROCESS，送讀位址只在 IDLE、SENDING 的最後一拍，不會同一拍。
- `out_valid` 不能用到 `out_ready`，不然兩層之間會繞成組合邏輯迴圈。
- 這個 Part 整合合成時改了 SaltConv Part 1 輸入 FIFO 的寫法(資料陣列移出 reset、加 `ram_style`)，也把 SaltConv Part 4 神經元記憶體與清除 改成一個 bank 一個模組加 `NeuronMemoryClear`。
    - 規則跟理由寫在那兩份。

## 實作規則

- 接法：
    - FIFO：`in_ready` 是 FIFO 的 `wr_ready`，清除期間再強制成 0。
    - 事件暫存器、$o_c$ 計數器：$o_c$ 接 `CandidateGrid` 的 `out_channel`、權重記憶體的位址。
    - `CandidateGrid`：
        - 送讀位址那一拍算出的候選(每個 bank 的 valid、位址、$(o_y,o_x)$、$(k_y,k_x)$，加窗左上角的 bank)存進候選暫存器，PROCESS、SENDING 都用這一份，到下一次送讀位址才換。
        - tap 跟權重寬字對齊用的暫存器就是這一組。
    - 神經元記憶體：
        - 送讀位址那一拍 `read_enable` 接候選的 valid。
        - PROCESS 那一拍寫回，位址是存起來的 bank 位址，只寫合法候選。
        - $t_{last,new}=t$ 從事件暫存器接寫埠。
    - 門檻依 $o_c$ 選(`$readmemh(THRESHOLD_FILE)`，合成成 mux)。
    - 選擇器：
        - `pending` 是 bitmask，PROCESS 存 $s\land\text{valid}$。
        - `out_valid` $=$ 狀態是 SENDING 而且 `found`。
        - `out_x`、`out_y` 是選中的座標，`out_channel` 是 $o_c$，`out_time` 是事件暫存器的 $t$。
        - 送出成功(`out_valid && out_ready`)才用 `selected` 清 bit。
- 拍數：$\text{gap}=1+\max(1,k)$。

## 驗證

- 答案 `scripts/conv/gen_salt_conv_ref.py`，兩份互相比對，一致才寫答案檔：
    - 官方：
        - 訓練端 `ConvLayer.forward` + `QuantBackend`(整層整數掃描，輸出事件流照訓練端排序)。
        - 佇列容量不夠會截斷，這時放大到 `diag.needed` 再跑。
    - 逐筆迴圈：
        - 照硬體做法一筆事件、一個 $o_c$ 算，候選用 `_axis_candidates`，更新用 `apply_decay_table_int` + `process_event`。
        - 官方答案沒有的 $t_{last}$、每個 (事件，$o_c$) 的 fire 數 $k$(算拍數)從這裡來。
    - 訓練端 `v_final` 多做一步 catch-up(每顆衰減到樣本最後一筆事件的時間，權重 0)，硬體不做：
        - testbench 比 catch-up 之前的 $\hat V$。
        - 逐筆迴圈補上 catch-up 之後要等於官方的 `v_final`。
- 參數組：
    - 訓練端 conv1、conv2 × 繞回、飽和，輸入是 test 前 10 筆(量化資料夾 `eval/test.yaml` 記的評估取樣)，conv2 的輸入是訓練端 conv1 的輸出。
        - 每層 spike 數跟 `eval/test_outputs.npz` 比，匯出的三個檔跟 `model.npz` 比。
    - 人工 5 組：
        - $M=1$($K=1,S=2$)。
        - $M=3$($C$、$OC$ 不是 2 的次方，`FIFO_DEPTH=4`)。
        - $K=5,S=2$($M=3$，$f_V=2$)。
        - $M=4$(`FIFO_DEPTH=2`)。
        - 1×1 輸出、$OC=1$。
        - `ROUND`、`SATURATE` 四種組合分散在各組。門檻大多壓低(同一個 $o_c$ 常有多個 fire)，最後一個 $o_c$ 權重取絕對值、門檻壓低(換事件那一拍被擋住的情況才碰得到)。
- testbench `tb_salt_conv`(之後在 SaltConv Part 8.1 管線化 拆成四支)，每筆樣本四種模式各跑一次，中間 reset：
    - A：`out_ready` 一直 1、輸入一直有，另外比拍數($\sum(1+\max(1,k))$)。
    - B：`out_ready` 每拍隨機、輸入隨機斷。
    - C：
        - `out_ready` 隨機長度的連續 0、連續 1 交替(最長 80 拍，超過 FIFO 深度)。
        - 輸入隨機斷，偶爾等整層空下來再送。
    - D：`out_ready` 每拍 0、1 交替、輸入一直有。
    - 四種都比：
        - 輸出事件逐筆照順序。
        - 樣本結束時每顆神經元的 $(\hat V,t_{last})$，從記憶體內容讀出來。
    - 每拍檢查協定：
        - 送不出去時下一拍 `out_valid` 還是 1、資料不變。
        - 同一拍改 `out_ready`，`out_valid` 不能跟著變。
        - 清除期間 `in_ready=0`、FIFO 沒收進事件。
        - `out_valid`、`in_ready` 不是 X。上游清除期間也會拉高 `in_valid`。
    - 涵蓋 8 項，要求的 0 次就 FAIL：
        - 下游不收的四種情況(這個 $o_c$ 還剩 2 個以上、$o_c$ 的最後一個、事件的最後一個且 FIFO 有下一筆、事件的最後一個且 FIFO 空)，加上 `out_valid=0` 時不收、FIFO 滿擋住上游、樣本中途回 IDLE 再接事件、清除期間送事件。
        - 前四項碰不碰得到由答案檔的 coverage 行決定。
- 反向測試要抓到：
    - SENDING 不看 `out_ready` 照樣清 bit。
    - 換事件那一拍讀位址用事件暫存器。
    - bitmask 不跟 valid 做 AND。
    - 不合法的候選也寫回(1×1 那組候選永遠合法，分不出來)。
    - 答案檔改一個輸出座標。

## 概念

- [電路/SaltConv管線.md](../../Concept/電路/SaltConv管線.md) 第 2 節「無腦版」：三個狀態、一個 $o_c$ 占幾拍、浪費在哪。
