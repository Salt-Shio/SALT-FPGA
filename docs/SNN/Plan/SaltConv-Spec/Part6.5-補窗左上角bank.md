# SaltConv Part 6.5 補窗左上角 bank

狀態：現行

## 範圍

- SaltConv Part 6 fire 挑選與送出 的旋轉法要窗左上角的 bank(`top_row_bank`、`left_col_bank`)，原本沒有模組輸出，由 SaltConv Part 2 候選與 bank 位址 的兩個模組補上。
- 規則已經併進 SaltConv Part 2 候選與 bank 位址 的 spec，這份只記這次的決定。

## 決策與理由

- 每一軸的值是 $(m_{max}+1)\bmod M$：
    - `CandidateAxis` 已經算出 $m_{max}$，只多一個 +1 mod $M$。
    - 只看事件座標，跟有沒有合法候選無關，一律有值。
- port 名稱：
    - `CandidateAxis` 用 `min_bank`，跟內部的 `max_bank` 成對。
    - `CandidateGrid` 用 `top_row_bank`、`left_col_bank`，跟選擇器同名。
    - `min_bank` 是窗最小座標 $o_{max}-(M-1)$ 的 bank，不是 $o_{min}$ 的 bank，註解要寫明：$K$ 不是 $S$ 的倍數時，有些座標只被 $M-1$ 個輸出蓋到，$o_{min}$ 比窗最小大 1(例：conv1 $i=4$，窗是 $o=1、2$，$o_{min}=2$)。
    - 不叫 `valid_min_bank`：窗最小那格常常不合法(例如上面的 $o=1$、靠上緣的負座標)，名字會說反。
- `CandidateGrid` 的兩個值各一個，不是每個 bank 一份。
- 答案由 Python 產生：訓練端沒有「窗」的概念，沒有現成函式可以算。用公式 $(\lfloor(i+P)/S\rfloor+1)\bmod M$ 算，同時拿訓練端 `_axis_candidates` 的合法候選檢查「從這個 bank 往後循環的順序就是座標由小到大」，一致才寫答案。
- 這個公式只寫在 `gen_candidate_axis_ref.py`(`axis_min_bank`、`check_min_bank_order`)，其他答案腳本 import，不複製。
- `tb_spike_select` 改成例化 RTL 的 `CandidateGrid`，一起測到兩個模組的編號規則接得起來。
    - 答案檔的值留著，跟 `CandidateGrid` 算出來的互相比。

## 實作規則

- `CandidateAxis` 多輸出 `min_bank`，位寬 $\lceil\log_2 M\rceil$(至少 1)。
    - `BANK_INDEX_WIDTH` 移到參數區，port 才用得到。
- `CandidateGrid` 多輸出 `top_row_bank`(y 軸的 `min_bank`)、`left_col_bank`(x 軸的 `min_bank`)。
- 不用這兩個值的地方(`tb_neuron_memory`)port 留著不接。

## 驗證

- `tb_candidate_axis` 每行多 `min_bank`、`tb_candidate_grid` 每行多兩個值，全部參數組重跑。
    - `tb_neuron_memory` 重跑確認沒受影響。
- 反向測試要抓到：
    - `min_bank` 少加 1(直接等於 `max_bank`)，axis、grid、spike_select 三支都要 FAIL。
    - 只有 $M=1$ 的組分不出來(`min_bank`、`max_bank` 都是 0)。

## 概念

- [電路/conv候選與bank位址.md](../../Concept/電路/conv候選與bank位址.md) 第 2 節「窗最小座標的 bank」：為什麼從這個 bank 往後循環就是座標由小到大。
- [電路/convfire挑選.md](../../Concept/電路/convfire挑選.md) 第 3 節「窗左上角的 bank 從哪裡來」：為什麼是 $m_{max}$ 往後 1 個。
