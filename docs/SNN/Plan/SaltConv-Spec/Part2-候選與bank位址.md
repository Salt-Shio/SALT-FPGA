# SaltConv Part 2 候選與 bank 位址

狀態：部分規則被後面的 Part 改過

## 範圍

- 一筆事件 $(x,y,c)$ 在一個 $o_c$ 上會碰到哪些輸出神經元 $(o_c,o_y,o_x)$，每顆在哪個 bank、bank 內哪個位址、用哪個 kernel tap。
- 純組合邏輯，只算到位址。
    - 記憶體在 SaltConv Part 3 權重讀取與 tap 選擇、Part 4 神經元記憶體與清除。

## 決策與理由

- 一拍處理一個 $o_c$，開 $M\times M$ 個 bank：一個 $o_c$ 的候選最多 $M\times M$ 顆，每顆落在不同 bank，同一拍一起讀寫。
- bank 編號 $(o_y\bmod M,\ o_x\bmod M)$：單軸合法候選是最多 $M$ 個連續整數，取模後一定落在不同 bank。
- 每個 bank 直接找自己的座標：照 $o_{min}$ 往上列舉的話，第幾個候選屬於哪個 bank 會隨事件改變，要逐個取模再搬到對應的 bank。
- 從右端 $o_{max}$ 往左找：
    - $i+P\ge0$，直接向下取整就得到 $o_{max}$。
    - 左端 $o_{min}$ 的被除數在影像邊緣是負數，又要向上取整。
- 拆成單軸模組 `CandidateAxis`(y、x 各例化一次)加兩軸配對的 `CandidateGrid`：
    - 候選條件兩軸獨立，只有位址攤平要兩軸合併。
    - 單軸可以窮舉驗證。
    - 非正方形 kernel 只要兩個實例傳不同參數。
- 輸出 port 每個欄位各自一個 unpacked array，不用 struct：struct 要多一個共用巨集 `.svh`，上層兩軸位寬不同還要各開 generate 區塊。
- bank 內位址用乘常數緊密排列，不把每一維補到 2 的次方：補的話 $OC=16$、$G_y=G_x=22$ 時深度從 7744 變 16384，BRAM 用量約兩倍。
- 每個 bank 容量一律 $OC\times G_y\times G_x$：
    - 位址公式的 $G_y$、$G_x$ 只有一個值，不用每個 bank 各算一套。
    - 代價是邊界不整除時有些 bank 空幾格。
- 記憶體宣告成一維陣列，位址自己算好送進去，不靠綜合工具攤平多維陣列。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/conv/CandidateAxis.sv`、`CandidateGrid.sv`。
- 每軸 bank 數 $M=\lceil K/S\rceil$，也是單軸候選數的上限。
- 單軸(`CandidateAxis`，$i$ 是 $y$ 或 $x$，$O_{max}$ 是那一軸的輸出長度)：
    - 整筆事件算一次：
    $$
    o_{max}=\left\lfloor\frac{i+P}{S}\right\rfloor
    \qquad
    m_{max}=o_{max}\bmod M
    \qquad
    g_{max}=\left\lfloor\frac{o_{max}}{M}\right\rfloor
    $$
    - bank $m$ 從 $o_{max}$ 往左走的步數、座標、第幾格、tap：
    $$
    n_m=\begin{cases}m_{max}-m & m\le m_{max}\\ m_{max}-m+M & m>m_{max}\end{cases}
    \qquad
    o_m=o_{max}-n_m
    \qquad
    g_m=\begin{cases}g_{max} & m\le m_{max}\\ g_{max}-1 & m>m_{max}\end{cases}
    \qquad
    k_m=i-S\,o_m+P
    $$
    - 合法條件，三個都成立：
        - $o_m\ge0$：只有 $g_{max}=0$ 而且 $m>m_{max}$ 時不成立，直接判斷這個條件，不用有號數比較。
        - $o_m<O_{max}$。
        - $k_m<K$：
            - $S>1$ 時往左可能走出 $o_{min}$。
            - $k_m\ge0$ 一定成立。
    - 不合法的 bank，其他輸出是無效值，後面一律先看合法才用。
    - 窗最小座標的 bank：
        - 窗是從 $o_{max}$ 往左連續 $M$ 格，最小座標 $o_{max}-(M-1)$，`min_bank` $=(m_{max}+1)\bmod M$。
        - 不是 $o_{min}$ 的 bank(SaltConv Part 6.5 補窗左上角 bank 加，給 `ConvSpikeSelect` 用)。
    - parameter `KERNEL_SIZE`、`STRIDE`、`PADDING`、`OUT_SIZE`($O_{max}$)、`IN_COORD_WIDTH`。
        - port `in_coord`，輸出 `valid`、`out_coord`($o_m$)、`bank_offset`($g_m$)、`tap`($k_m$)各長 $M$，加 `min_bank`。
- 兩軸配對(`CandidateGrid`)：
    - 輸入 `in_y`、`in_x`、`out_channel`($o_c$)。
        - 輸出 $M\times M$ 的 `valid`(兩軸的 valid 相乘)、`bank_addr`，各長 $M$ 的 `out_y`、`out_x`、`tap_y`、`tap_x`，加窗左上角的 bank `top_row_bank`、`left_col_bank`(就是兩軸的 `min_bank`，SaltConv Part 6.5 補窗左上角 bank 加)。
    - bank 內位址：
    $$
    \text{addr}=(o_c\cdot G_y+g_y)\cdot G_x+g_x
    \qquad
    G_y=\left\lceil\frac{H_{out}}{M}\right\rceil
    \qquad
    G_x=\left\lceil\frac{W_{out}}{M}\right\rceil
    $$
    - 每個 bank 深度 $OC\cdot G_y\cdot G_x$(`BANK_DEPTH`)。
- 位寬一律「數量大於 1 取 $\lceil\log_2(\text{數量})\rceil$，否則 1」。
    - SaltConv 用同一套公式算 localparam，port 才接得上。

## 驗證

- 答案用 `scripts/reference_model.py` 的 `axis_candidates`(單軸候選的字面定義)算，再照上面的 banking 放進 bank(遷移到新訓練端 改)。
    - 腳本 `scripts/conv/gen_candidate_axis_ref.py`、`gen_candidate_grid_ref.py`。
    - `min_bank` 訓練端沒有對應的概念：用 `check_min_bank_order` 拿訓練端的合法候選確認「從 `min_bank` 往後循環的 bank 順序就是座標由小到大」。
    - `gen_candidate_grid_ref.py` 產答案前先窮舉每一顆神經元，確認 (bank，位址) 一對一、位址小於 bank 深度。
- `tb_candidate_axis`：每組參數窮舉全部輸入座標，比每個 bank 的 `valid`、座標、第幾格、tap(`valid=0` 的欄位不比)跟 `min_bank`。
    - 參數組 $(K,S,P,O_{max})$：(3,1,1,64)、(3,2,1,32)、(5,2,2,20)、(4,1,0,7)、(7,3,3,15)、(1,2,0,16)、(2,3,0,10)、(3,1,1,1)。
- `tb_candidate_grid`：每組參數窮舉 $(o_c,y,x)$，比每個 bank 的 valid、$(o_y,o_x)$、$(k_y,k_x)$、位址跟窗左上角的 bank。
    - 參數組 $(K,S,P,H_{out},W_{out},OC)$：
        - 訓練端 conv1 (3,2,1,17,17,8)、conv2 (3,2,1,9,9,16)。
        - $M=3$ 長寬不同、不是 $M$ 的倍數、$OC$ 不是 2 的次方 (3,1,1,13,11,5)。
        - $M=4$ (4,1,0,7,5,3)。
        - (5,2,2,10,7,3)。
        - $M=1$ (1,2,0,4,3,2)。
        - 1×1 輸出 (3,1,1,1,1,1)。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 4 節「conv 層」：候選神經元的範圍公式、每軸最多 $M$ 個。
- [電路/conv候選與bank位址.md](../../Concept/電路/conv候選與bank位址.md) 第 2、3 節：每個 bank 往左走的步數、合法條件、位址攤平的例子。
