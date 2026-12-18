# TODO

- 現在做什麼、沒測到的、待決、延後。流程照 [workflow.md](workflow.md)。
- 「細節在哪」寫「舊 TODO」的，指 `7986c8d` 版本的舊 TODO(`docs/SNN/Todo/csnn_pl_implementation_todo.md`)。

## 現在

- 串通 PS-PL Part 5 接網路上板比對：實作。[spec](Plan/串通PS-PL-Spec/Part5-接網路上板比對.md)，Part 列在 [串通PS-PL-Spec/README.md](Plan/串通PS-PL-Spec/README.md)。
    - [ ] 網路參數收成 `salt_conv_fc_net_params.tcl`，整條網路模擬、合成腳本改讀它(做完，待使用者確認)
    - [ ] `BoardChain`(做完，待使用者確認)
    - [ ] `gen_board_net_answer.py` 產生答案檔、情境清單(做完，待使用者確認)
    - [ ] 整串模擬三支 testbench、反向測試(做完，待使用者確認)
    - [ ] `SaltBoardTop`、block design、建置腳本，兩版出 bitstream，時序過(做完，待使用者確認)
    - [ ] `net_test`、`load-salt-board.sh`(做完，待使用者確認)
    - [ ] 上板：兩版 `net_test` ALL PASS、`--inject` 反向測試，上板時加 GPIO 通道 2 的檢查、`--k 1`、重複跑(做完，待使用者確認)
    - [ ] Record、串通 PS-PL Part 2 傳輸上板 spec 標被改的規則(做完，待使用者確認)
- 待使用者確認(agent 自己定的，使用者還沒看)：
    - 時間處理 T3：合成腳本的 `stale_clear` 選項、答案腳本容量不夠時反覆放大、`tb_salt_conv_fc_net_common.svh` 的幾處改動。細節在舊 TODO「時間處理 → T3」。
    - 時間處理 T4：暫存器名字(`event_time_stale`、`table_decay_code`)、testbench 的「現在」怎麼走、testbench 的小函式沒收成共用檔。細節在舊 TODO「時間處理 → T4」。

## 沒測到的

| 沒測到的 | 從哪個 Part |
|---|---|
| 整條網路真的發生繞回：真實資料一筆都沒有，也沒用人工參數跑過 | SaltFC Part 11 |
| 整條網路的其他管線設定：只跑 $R=2$、$C=2$ 重疊 | SaltFC Part 11 |
| 整條網路的 conv FIFO 深度：conv 一律 16，只有 FC 換過 2 | SaltFC Part 11 |
| 整條網路裡 FC fire：輸出層不 fire | SaltFC Part 11 |
| 樣本中途 reset、清除時 FIFO 還有事件：中途 reset 會丟事件，是已知行為 | SaltFC Part 11 |
| 事件特別密或特別稀的樣本：只用 test 前 10 筆 | SaltFC Part 11 |
| 時間戳記繞回只用 `TIME_WIDTH = 11` 測過，16 位元的整條網路沒跑到繞回 | 時間處理 T3 |
| 播放器的 $t$ 跨過 34 位元繞回：N-MNIST 碰不到 | 串通 PS-PL Part 1 播放器 |
| DMA 每拍一半機率收沒有逼出丟筆：丟筆只靠「跑完才收」那支測 | 串通 PS-PL Part 5 接網路上板比對 |
| GPIO 通道 2 的 `send_done`、`last_accepted` 對調：兩條只差幾拍就一起變 1，PS 讀不出差別，只影響逾時時「卡在哪一段」的判讀。block design 其他部分上板驗過 | 串通 PS-PL Part 5 接網路上板比對 |
| `net_test` 的 GPIO 通道 2 檢查沒有反向測試：要讓它 FAIL 得改 RTL 重建 bitstream | 串通 PS-PL Part 5 接網路上板比對 |
| conv 的 `idle` 拿掉「不在掃描」沒有測試抓得到：只剩掃描在忙的情況(只有 1 個 o_c 的 conv、conv2 要掃的格子比 conv1 多)目前的參數碰不到 | 串通 PS-PL Part 3 空了port |

- 整條網路層級的補測(人工參數逼出繞回、其他管線設定)：使用者決定先不補(2026-11-14)。

## 待決

| 項目 | 屬於 | 細節在哪 |
|---|---|---|
| `EvtDecoder → conv1` 轉接模組怎麼做 | 事件輸入 | 舊 TODO「待決事項 → 系統整合」 |
| 輸入停太久怎麼處理(三個方向還沒選) | 事件輸入 | 舊 TODO「待決事項 → 系統整合」 |
| PS → PL → PS 的系統檢查路徑 | 串通 PS-PL | 舊 TODO「待決事項 → 系統整合」 |
| 乘 $s_i$、argmax 的模組放 FPGA 內還是外 | 串通 PS-PL | [FC膜電位輸出.md](Concept/電路/FC膜電位輸出.md) 第 2 節 |
| 接相機：時脈、反壓、PS 還收不收事件 | 系統整合 | 舊 TODO「待決事項 → 系統整合」 |
| FIFO 深度(要等實際事件率) | 系統整合 | — |
| 實際省多少功耗 | 系統整合 | — |
| 跟 GENX320 的 `ps_host_if` 替換要不要融合 | 系統整合 | — |
| 輸出層用 per-tensor 還是 per-channel | 訓練端 | 舊 TODO「待決事項 → 系統整合」 |
| 答案腳本換到重構後的訓練端 | 訓練端 | — |
| `quant_versions.txt` 的機制要不要改 | 腳本 | `8c0ac35` 版本的 `docs/SNN/整頓決策.md` |

## 延後

| 項目 | 什麼時候處理 |
|---|---|
| `ConvSpikeSelect` 改成看「窗裡排在我前面的有沒有 pending」 | 整合後 5 ns 過不了才做 |
| 縮短讀位址路徑(FIFO → 選讀哪一筆 → `CandidateGrid` → BRAM 位址) | 整合後 5 ns 過不了才做 |
| 讀取開關每拍都開，還是推進那拍才開(要評估多耗多少電) | 之後討論 |
| `tb_salt_conv_common.svh` 的 `run_sample` 拆開重整 | 碰到要改 testbench 時 |
| 上層攤平時 BRAM 輸出暫存器為什麼併不進去 | 換 Vivado 版本時 |
| 權重記憶體改 XPM | 目前不做 |
| 衰減表 ROM 的 LUT 用量 | 吃太多再檢討 |
| `CandidateAxis` 的除法、`CandidateGrid` 的乘常數用 LUT 還是 DSP | 合成後看 utilization |
| FC 權重放 URAM | 這一版用 BRAM |
| SaltConv 加 `SPIKE_OUTPUT` 參數跟膜電位輸出埠 | 有網路要用到時 |
| SaltConv 門檻加「整層一個」參數，跟 SaltFC 對稱 | 之後討論 |
| 視覺化分析：輸入、層間、輸出的事件在時間軸上的分布 | 細節之後再討論 |
| `SaltConv`、`SaltFC` 開放 `FIFO_USE_BRAM`，網路每層往下傳，完整測試加 BRAM 版。要改的地方在串通 PS-PL Part 5 接網路上板比對 第 3 項 | 系統整合定 FIFO 深度時(待決「FIFO 深度」) |

## 參考

- [workflow.md](workflow.md)、[開發守則.md](開發守則.md)。
