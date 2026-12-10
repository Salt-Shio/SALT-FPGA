# TODO

- 現在做什麼、沒測到的、待決、延後。流程照 [workflow.md](workflow.md)。
- 「細節在哪」寫「舊 TODO」的，指 `7986c8d` 版本的舊 TODO(`docs/SNN/Todo/csnn_pl_implementation_todo.md`)。

## 現在

- 串通 PS-PL Part 2 傳輸上板：實作，spec 是 [Part2-傳輸上板.md](Plan/串通PS-PL-Spec/Part2-傳輸上板.md)。小項：
    - `create_project.tcl` 建專案跟 block design、頂層 `SaltBoardTop.sv`，通過 `validate_bd_design`，確認 B 埠的位址單位是 byte。
    - `build_bitstream.tcl` 合成、布局繞線，8 ns 餘裕 $\ge 0$，出 `.bit.bin`。
    - `salt-board.dts`、`shell.json`、`load-salt-board.sh`。
    - u-dma-buf 在 WSL 編譯，上板載入、讀得到 `phys_addr`(板子 kernel 5.15 不在它測過的版本)。
    - `gen_board_transfer_input.py` 產生 N-MNIST 第 1~9 筆、$N = 2047$ 全隨機兩組情境。
    - `transfer_test.c`：照 spec 第 9 條的順序跑、比對、`--inject` 反向測試。
    - 上板跑全部情境、三種反向測試。
    - 寫 Record。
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
| 播放器接實際的 Block Memory Generator：模擬用陣列代替，讀取延遲到上板才驗證 | 串通 PS-PL Part 1 播放器 |

- 整條網路層級的補測(人工參數逼出繞回、其他管線設定)：使用者決定先不補(2026-11-14)。

## 待決

| 項目 | 屬於 | 細節在哪 |
|---|---|---|
| `EvtDecoder → conv1` 轉接模組怎麼做 | 事件輸入 | 舊 TODO「待決事項 → 系統整合」 |
| 輸入停太久怎麼處理(三個方向還沒選) | 事件輸入 | 舊 TODO「待決事項 → 系統整合」 |
| PS → PL → PS 的系統檢查路徑 | 串通 PS-PL | 舊 TODO「待決事項 → 系統整合」 |
| 乘 $s_i$、argmax 的模組放 FPGA 內還是外 | 串通 PS-PL | [FC膜電位輸出.md](Concept/電路/FC膜電位輸出.md) 第 2 節 |
| 膜電位送 PS 的轉接：字寬、打包 | 串通 PS-PL | [FC膜電位輸出.md](Concept/電路/FC膜電位輸出.md) 第 3 節 |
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

## 參考

- [workflow.md](workflow.md)、[開發守則.md](開發守則.md)。
