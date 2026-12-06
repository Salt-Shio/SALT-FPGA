# conv 候選與 bank 位址

- 一筆事件 $(x,y,c)$ 在一個 $o_c$ 上碰到哪些神經元，各在哪個 bank、bank 內哪個位址、用哪個 kernel tap，權重寬字怎麼選出這個 tap 的權重碼。
- 候選範圍公式的由來見 [模型運作/整數.md](../模型運作/整數.md) 第 4 節。這份講電路怎麼把候選分到 bank、算位址。

## 1. 為什麼開 $M\times M$ 個 bank

- 單軸候選範圍($i$ 代表 $y$ 或 $x$，$O_{max}$ 是這一軸的輸出長度，$i=y$ 時是 $H_{out}$，$i=x$ 時是 $W_{out}$)：
    $$
    o_{min} = \left\lceil \dfrac{i+P-K+1}{S} \right\rceil
    \qquad
    o_{max} = \left\lfloor \dfrac{i+P}{S} \right\rfloor
    $$
    - 合法 $o$ 落在 $[\max(o_{min},0),\ \min(o_{max},\,O_{max}-1)]$
    - 最多 $M=\lceil K/S\rceil$ 個連續整數，跟 $i$ 的實際數值無關
- 一拍只處理一個 $o_c$：
    - 同一筆事件最少花 $OC$ 拍。
    - 一拍最多處理 $M\times M$ 顆神經元。
- 一拍要讀寫完這 $M\times M$ 顆，就要 $M\times M$ 個 bank，每顆落在不同 bank。
- bank 編號 $(o_y \bmod M,\ o_x \bmod M)$：
    - 單軸合法候選是最多 $M$ 個連續整數。
    - 對 $M$ 取模後一定落在不同 bank，同一筆事件的候選之間不會有兩個落在同一個 bank。

## 2. 每個 bank 的候選怎麼算

- 單軸計算，兩軸各自套用，最後兩兩配對成 $M\times M$ 個候選。

- **目標**：bank $m$($0\le m<M$)要的是候選範圍 $[o_{min},\ o_{max}]$ 裡、$o\bmod M=m$ 的那個座標
    - 範圍長度最多 $M$，bank 編號每 $M$ 個座標循環一次，所以每個 bank 在範圍裡最多只有一個座標
    - 如果照 $o_{min}$ 往上列舉，第幾個候選屬於哪個 bank 會隨事件改變，要逐個取模、再搬到對應的 bank
    - 改成每個 bank 直接找自己的座標，就不用逐個取模，也不用搬

- **找法**：從右端 $o_{max}$ 往左走，遇到的第一個 bank $m$ 的座標就是它
    - 選右端是因為比較好算：$i+P\ge0$，直接向下取整就得到 $o_{max}$
    - 左端 $o_{min}$ 的被除數在影像邊緣附近是負數，又要向上取整，要額外處理
    - 例子：$K=3$、$S=1$、$P=1$($M=3$)、$i=5$，候選範圍是 $4\sim6$

| 座標 $o$ | 3 | **4** | **5** | **6** | 7 |
|---|---|---|---|---|---|
| bank $o\bmod 3$ | 0 | **1** | **2** | **0** | 1 |

- 從 6 往左走：bank 0 找到 6，bank 1 找到 4，bank 2 找到 5

- **整筆事件算一次**：
    $$
    o_{max}=\left\lfloor\frac{i+P}{S}\right\rfloor
    \qquad
    m_{max}=o_{max}\bmod M
    \qquad
    g_{max}=\left\lfloor\frac{o_{max}}{M}\right\rfloor
    $$
    - $o_{max}$ 在 bank $m_{max}$ 的第 $g_{max}$ 格
    - 除以 $S$、除以 $M$ 各一次，單軸計算只有這裡有除法

- **每個 bank $m$ 走幾步**：往左每走一步，bank 編號減 1，減到 0 之後再走一步繞回 $M-1$
    - $m\le m_{max}$：不用繞，走 $n_m=m_{max}-m$ 步，還在 $o_{max}$ 那一輪，第 $g_{max}$ 格
    - $m>m_{max}$：要繞過 bank 0，走 $n_m=m_{max}-m+M$ 步，跨進前一輪，第 $g_{max}-1$ 格

- **每個 bank 的座標、第幾格、kernel tap**：
    $$
    o_m=o_{max}-n_m
    \qquad
    g_m=
    \begin{cases}
    g_{max} & m\le m_{max}\\
    g_{max}-1 & m>m_{max}
    \end{cases}
    \qquad
    k_m=i-S\,o_m+P
    $$
    - $g_m$ 就是 bank 內部位址用的 $\lfloor o_m/M\rfloor$，不用再除一次
    - $k_m$ 拿去選權重寬字裡的 tap(第 4 節)
    - 例子 $i=5$：$o_{max}=6$、$m_{max}=0$、$g_{max}=2$

| bank $m$ | $n_m$ | $o_m$ | $g_m$ | $k_m$ |
|---|---|---|---|---|
| 0 | $0$ | 6 | 2 | 0 |
| 1 | $0-1+3=2$ | 4 | 1 | 2 |
| 2 | $0-2+3=1$ | 5 | 1 | 1 |

- **合法條件**：三個同時成立才是合法候選
    - **$o_m\ge0$**：沒超出影像左邊或上邊
        - 只有 $g_{max}=0$ 而且 $m>m_{max}$ 時 $o_m$ 才會是負數，直接判斷這個條件，不用有號數比較
        - 例子 $i=0$：$o_{max}=1$、$m_{max}=1$、$g_{max}=0$，bank 2 走到 $-1$，不合法
    - **$o_m<O_{max}$**：沒超出影像右邊或下邊
    - **$k_m<K$**：kernel 蓋得到這個輸出
        - $S>1$ 時候選可能少於 $M$ 個，往左可能走出 $o_{min}$，走出去就是 $k_m\ge K$
        - 例子 $K=3$、$S=2$、$P=0$($M=2$)、$i=7$：候選只有 3，bank 0 走到 2，$k_0=7-4=3\ge K$，不合法
        - $S=1$ 時範圍剛好 $M$ 個，這條不會失敗
        - $k_m\ge0$ 一定成立，因為 $o_m\le o_{max}$
    - 不合法的 bank，$o_m$、$g_m$、$k_m$ 是公式算出的無效值，後面的步驟一律先看合法才用

- **窗最小座標的 bank**：
    - 從 $o_{max}$ 往左連續 $M$ 格叫做窗，窗的最小座標是 $o_{max}-(M-1)$，它的 bank 是 $(m_{max}+1)\bmod M$
    - 從這個 bank 往後循環，bank 的順序就是座標由小到大。挑 fire 要照座標由小到大送，靠的就是這個順序。
    - 例子 $i=5$：窗是 $4\sim6$，最小座標 4 在 bank $(0+1)\bmod3=1$，循環順序 bank 1、2、0 對到座標 4、5、6
    - 不是 $o_{min}$ 的 bank：$o_{min}$ 在邊界、$S>1$ 時可能比窗的最小座標大

- **運算量**：
    - 除法只在整筆事件做兩次：除以 $S$、除以 $M$，是 2 的次方時只是移位
    - 每個 bank 只有比較、加減，加上 $k_m$ 裡乘常數 $S$

## 3. bank 內部位址

- 位址是 $(o_c,\ g_y,\ g_x)$ 攤平後的索引，$g_y$、$g_x$ 是第 2 節兩軸各自的 $g_m$
- 攤平用乘常數，緊密排列，不補到 2 的次方：
    $$
    \text{addr}=(o_c\cdot G_y+g_y)\cdot G_x+g_x
    \qquad
    G_y=\left\lceil\frac{H_{out}}{M}\right\rceil
    \qquad
    G_x=\left\lceil\frac{W_{out}}{M}\right\rceil
    $$
    - $G_y$、$G_x$ 合成時就固定，乘常數用 LUT 做，不用 DSP
    - 每一維補到 2 的次方、直接接 bit 雖然不用運算，但深度會變大
        - 例子：$OC=16$、$G_y=G_x=22$ 時從 7744 變 16384，BRAM 用量約兩倍
- **每個 bank 容量**：$OC\times G_y\times G_x$ 筆
    - 邊界不整除時，每個 bank 實際用到的格數不一樣，但一律開這麼多
        - 例子：$H_{out}=64$、$M=3$，y 軸上 bank 0 有 22 格($o_y=0,3,\dots,63$)，bank 1、2 只有 21 格
    - 統一容量，位址公式的 $G_y$、$G_x$ 才只有一個值，不用每個 bank 各算一套，代價是有些 bank 空幾格

## 4. 從權重寬字選出這個候選的權重碼

- 權重記憶體一個位址存一整個 kernel：$K\times K$ 個權重碼打包成一個寬字，寬 $K\times K\times b$ 位元
    - 位址是 $(o_c,c)$ 攤平：$\text{addr}(o_c,c)=o_c\times C+c$，深度 $OC\times C$
    - 同一拍的 $M\times M$ 個候選 $o_c$、$c$ 都相同，讀一次寬字就夠所有候選用
- 寬字內的排列：tap 位置 $k_y\times K+k_x$ 的權重碼放在第 $(k_y\times K+k_x)\,b$ 到 $(k_y\times K+k_x+1)\,b-1$ 位元，tap 0 在最低位
- 每個候選用第 2 節兩軸算好的 $k_m$ 當 select，從寬字取出自己的權重碼：
    $$
    q[o_c,c,k_y,k_x] = q[o_c,c][\,k_y\times K+k_x\,]
    $$
    - 這是讀出之後的組合邏輯多工($K\times K$ 選 1)，不是另一次定址
    - 例子：$K=3$、候選的 $k_y=1$、$k_x=2$，tap 位置 $1\times3+2=5$，取寬字第 $5b$ 到 $6b-1$ 位元
