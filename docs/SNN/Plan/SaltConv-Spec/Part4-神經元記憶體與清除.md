# SaltConv Part 4 神經元記憶體與清除

狀態：部分規則被後面的 Part 改過

## 範圍

- 每顆神經元的 $(\hat V,t_{last})$ 存在哪、怎麼讀寫，換樣本、實驗重來時怎麼清回 0。
- 不含運算(SaltConv Part 5 膜電位更新)、哪一拍讀寫(SaltConv Part 7 pipeline 無腦版 起)。

## 決策與理由

- BRAM，每個 bank 一顆，$M\times M$ 個 bank。
    - bank 跟 bank 內位址照 SaltConv Part 2 候選與 bank 位址。
- 一格存 $\{t_{last},\hat V\}$，$\hat V$ 在低位，讀一次拿到兩個值。
- $t_{last}$ 存完整的 `TIME_WIDTH` 位元：當時時間戳記繞回還沒討論，少存位元等於先替它做決定(繞回後來由時間處理 T3 conv 掃描 處理，不用加寬)。
- 一個讀埠、一個寫埠(simple dual port)，位址各自獨立：
    - 管線化要同一拍讀 $o_c+1$、寫 $o_c$。
    - 一開始就做雙埠，到管線化不用改介面。
    - 同一拍讀、寫同一個位址時讀出的值不保證，由上層避開(SaltConv Part 8.x oc 重疊與時序改善 的讀寫衝突規則)。
- 初始值 $\hat V=0$、$t_{last}=0$。
    - $t_{last}$ 的基準是樣本開始，不是第一筆事件的時間。
- 清除不另開 port，由 `rst_n` 兼用：`rst_n` 釋放後逐位址把每個 bank 寫 0，清除期間 `in_ready=0`。
    - `rst_n` 本身清不到 BRAM 內容，跑過一輪要重來就靠這個清除。
        - 剛開機時 BRAM 由 bitstream 初始化成 0。
    - 只用在剛開機跟實驗重來。
        - 實際應用是連續事件流，沒有樣本邊界。
    - `rst_n` 會丟掉 FIFO、管線裡還沒處理完的事件：實驗時要等上一個樣本處理完才 reset，怎麼知道處理完是驅動實驗那一端的事。
- 一個 bank 一個模組，上層 generate $M\times M$ 份。
    - 清除計數器拆成獨立的 `NeuronMemoryClear`，一層一份接進每個 bank(SaltConv Part 7 pipeline 無腦版 改，原本一個模組包 $M\times M$ 個 bank 跟清除)：
    - 一個 bank 的讀 → 算 → 寫回寫在同一個 generate 區塊。
    - 所有 bank 同一拍清同一個位址，計數器只要一份。
        - 每個 bank 各一份的話，$M\times M$ 個 `clearing` 還要挑一個接 `in_ready`。
    - 不直接寫在 SaltConv 裡：`tb_neuron_memory` 沒有 SaltConv，測不到「剛好清 `BANK_DEPTH` 拍」。
- 搬到 lib、寬字進出，$\{t_{last},\hat V\}$ 的打包、拆開寫在 SaltConv 每個 bank 的 generate 區塊(SaltFC Part 5 神經元與門檻記憶體 改)：
    - FC 用同一個模組存一列 $n_{col}$ 顆的 $\hat V$。
    - 理由見那份 spec。
- 陣列跟讀出暫存器另外放在保留階層的 `NeuronMemoryArray`(SaltConv Part 8.2 讀取延遲 R 加)：
    - $R=2$ 的第二級才併得進 BRAM 輸出暫存器。
    - 理由見那份 spec。

## 實作規則

- 檔案：`lib/NeuronMemory.sv`、`lib/NeuronMemoryClear.sv`、`lib/NeuronMemoryArray.sv`(在 `SaltNET/SaltNET.srcs/sources_1/new/`)。
- 每個 bank 深度 `BANK_DEPTH` $=OC\cdot G_y\cdot G_x$，字寬 `TIME_WIDTH` $+\,w$。
- `NeuronMemory`：
    - parameter `DEPTH`、`WORD_WIDTH`、`READ_LATENCY`。
    - port `clearing`、`clear_addr`、`read_enable`、`shift_enable`、`read_addr`、`read_word`、`write_enable`、`write_addr`、`write_word`。
    - 讀：
        - `read_enable` 那拍送 `read_addr`，$R$ 拍後 `read_word` 有效。
        - `read_enable=0` 時保持上一次讀出的值。
        - $R\ge2$ 時第二級起 `shift_enable=1` 才往後推。
    - 寫：`write_enable` 那拍的 posedge 寫入。
    - `clearing=1` 的每個 posedge 把 `clear_addr` 那格寫 0，外部寫入一律忽略。
- `NeuronMemoryClear`：
    - parameter `BANK_DEPTH`。
    - `rst_n` 低態有效，非同步觸發、同步釋放。
    - `rst_n=0` 期間 `clearing=1`、`clear_addr=0`。
        - 釋放後第 $n$ 個 posedge 清位址 $n-1$，寫完 `BANK_DEPTH-1` 之後 `clearing` 變 0。
    - 釋放後 `clearing=1` 剛好 `BANK_DEPTH` 拍(訓練端 conv1 648 拍、conv2 400 拍)。
- SaltConv 的接法：
    - 每個 bank 的 generate 區塊打包寫入 $\{t, \hat V_{new}\}$，讀出拆成 $\hat V$、$t_{last}$。
        - 實例名 `neuron_memory`、`memory_array`。
    - `STALE_CLEAR = 1` 時，`.clearing` 接「reset 清除中，或掃描要清這個 bank」，`.clear_addr` 接「reset 清除中用 `clear_addr`，否則用掃描位址」，讀位址前面多一個掃描位址的二選一(時間處理 T3 conv 掃描 改)。
        - `STALE_CLEAR = 0` 時照原本接。

## 驗證

- testbench `sim_1/new/conv/tb_neuron_memory.sv`，答案 `scripts/conv/gen_neuron_memory_ref.py`，腳本 `scripts/conv/run_tb_neuron_memory.tcl`。
- testbench 例化 `CandidateGrid` + `NeuronMemoryClear` + $M\times M$ 份 `NeuronMemory`，讀寫位址都由 RTL 的 `CandidateGrid` 算。
    - 上一拍的 valid、位址存起來當這一拍的寫入位址($R=1$ 的管線時序)。
    - 打包、拆開照 SaltConv 的寫法寫在 testbench 的 generate 裡。
- 五段：清除 → 全部讀一遍(全 0)→ 隨機讀改寫 → 全部讀一遍(最後寫的值)→ 再清除、全部讀一遍(全 0)。
    - 隨機讀改寫：
        - 讀出後下一拍寫回隨機值，涵蓋 $w$ 位元有號、`TIME_WIDTH` 位元的上下限。
        - 隨機插空拍，讀寫撞到同一顆神經元時也插空拍。
    - 每一拍比：有候選的 bank 比讀出值，沒有候選的 bank 比保持值，每個 bank 的 valid 也比。
    - 清除期間每個 bank 都送全 1 的外部寫入，要被忽略。
- 參數組 $(K,S,P,H_{out},W_{out},OC,w,\texttt{TIME\_WIDTH})$：
    - 訓練端 conv1 (3,2,1,17,17,8) 配 $w=12$、9，conv2 (3,2,1,9,9,16) 配 $w=14$、11，`TIME_WIDTH = 16`。
    - 人工：
        - $M=3$ (3,1,1,13,11,5,5,3)。
        - $M=4$、$w$ 最小 2、`TIME_WIDTH` 最小 1 (4,1,0,7,5,3,2,1)。
        - 字寬 38 位元 (5,2,2,10,7,3,17,21)。
        - $S>K$ 的 $M=1$ (1,2,0,4,3,2,7,5)。
        - 1×1 輸出、$OC=1$，每一步都撞到上一步的寫 (3,1,1,1,1,1,3,2)。
- 反向測試要抓到：
    - 清除期間不忽略外部寫入(讀到全 1)。
    - 讀取不看 `read_enable`(沒有候選的 bank 讀到 X)。
    - 少清一格(`clearing` 早一拍變 0)。
    - 答案檔改一個預期值。
