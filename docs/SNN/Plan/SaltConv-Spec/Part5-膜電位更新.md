# SaltConv Part 5 膜電位更新

狀態：部分規則被後面的 Part 改過

## 範圍

- 一顆神經元收到一筆事件，從 $q$、$\hat V$、$t_{last}$、$\hat v_{th}$、$t$ 算出 $\hat V_{new}$ 跟有沒有 fire。
- 門檻、衰減表兩份資料怎麼存、檔案格式。
- 不含哪一拍算、拆幾級(SaltConv Part 8.3 計算切點草稿量測、Part 8.x oc 重疊與時序改善)。

## 決策與理由

- 一個模組只算 1 顆，上層 generate $M\times M$ 份：$M\times M$ 顆之間沒有互相影響，也沒有共用的東西。
- 不收 valid：不合法的候選照算，寫不寫回、送不送出由上層決定。
- $t_{last,new}=t$ 只是接線，由上層直接接神經元記憶體的寫埠，不從模組輸出。
- 捨入 `ROUND`、溢位 `SATURATE` 四種組合都要能合成(SaltConv Part 0 介面)。
- $\Delta t$ 用 `TIME_WIDTH` 位元無號減法：$t<t_{last}$ 只有時間戳記繞回才會發生，這裡不替繞回做決定(繞回由時間處理 T3 conv 掃描、T4 FC 過期標記 處理，這個減法不用改)。
- $\Delta t=0$ 時衰減碼給 1.0($2^{f_a}$，衰減碼多 1 位)，照常乘、捨回剛好是 $\hat V$，乘法後面不用選擇器(SaltConv Part 8.x oc 重疊與時序改善 改，原本是跳過乘法、選 $D=\hat V$)。乘法用 DSP 時，計算拆兩級的切點暫存器因此併進 DSP 的輸出暫存器(PREG)。
- 衰減查表(①)跟其餘(②③④)拆成兩個 lib 模組 `DecayLookup`、`NeuronUpdate`(SaltFC Part 6 膜電位更新拆模組 改)：
    - FC 整層共用 $t_{last}$，一列只要 1 份 ①。
    - 理由見那份 spec。
- `NeuronUpdate` 加 `SPIKE_OUTPUT` 開關，關掉時不判斷 fire、寫回 $\hat V'$(SaltFC Part 6 膜電位更新拆模組 加)。
    - SaltConv 例化時傳 1。
- 乘法一律用 DSP(`use_dsp = "yes"`，不做成參數)(SaltConv Part 9 兩層串接 改，原本由 Vivado 依位寬選，$w=9$ 選 LUT)。
    - 理由見那份 spec。
- 門檻 $\hat v_{th}[o_c]$ 逐 output channel 一份(per-channel 權重量化下每個 channel 不同)，載入後是編譯期常數，合成成以 $o_c$ 選的 mux，不用 BRAM，沒有讀取延遲。
    - 一拍的 $M\times M$ 個候選共用同一個門檻。
- 衰減表用 LUT 做的 ROM(`rom_style = "distributed"`)，每份 `DecayLookup` 各帶一張：每個候選的 $t_{last}$ 不同，同一拍要 $M\times M$ 個位址各查各的。

## 實作規則

- 檔案：
    - `lib/DecayLookup.sv`、`lib/NeuronUpdate.sv`(在 `SaltNET/SaltNET.srcs/sources_1/new/`)。
    - SaltConv 每個 bank 的 generate 區塊例化 `decay_lookup` 再接 `neuron_update`。
- ① 時間間隔、衰減碼(`DecayLookup`)：
    $$
    \Delta t=t-t_{last}
    \qquad
    A=\begin{cases}2^{f_a} & \Delta t=0\\ A[\Delta t] & 1\le\Delta t\le\Delta t_{\max}\\ 0 & \Delta t>\Delta t_{\max}\end{cases}
    $$
    - parameter `TIME_WIDTH`、`DECAY_FRAC_WIDTH`、`DECAY_TABLE_DEPTH`、`DECAY_FILE`。
        - 輸入 `event_time`、`last_time`，輸出 `decay_code`($f_a+1$ 位元)。
- ② 衰減乘法再捨回：
    $$
    D=r(A\cdot\hat V)
    \qquad
    r_{\text{round}}(x)=(x+2^{f_a-1})\gg f_a
    \qquad
    r_{\text{truncate}}(x)=x\gg f_a
    $$
    - $\gg$ 是有號算術右移，負數往更負的方向捨。
    - 乘積 $f_a+w$ 位元有號放得下，round 加半格之後也放得下。
        - $D$ 一定落在 0 跟 $\hat V$ 之間，放得進 $w$ 位元。
- ③ 加權重碼：$U=D+(q\ll f_V)$，寬 $\max(w,\ b+f_V)+1$ 位元，這一步不能先溢位。
- ④ 放回 $w$ 位元再判斷 fire：
    $$
    \hat V'=\operatorname{fit}_w(U)
    \qquad
    s=\mathbb{1}[\hat V'\ge\hat v_{th}]
    \qquad
    \hat V_{new}=s\ ?\ 0:\hat V'
    $$
    - 繞回：取 $U$ 的低 $w$ 位元。
    - 飽和：$\min(\max(U,-2^{w-1}),\ 2^{w-1}-1)$。
    - 判斷用溢位處理之後的 $\hat V'$。
        - 不管有沒有 fire，$t_{last}$ 都更新成 $t$。
    - `SPIKE_OUTPUT = 0`：$s=0$、$\hat V_{new}=\hat V'$，`threshold` 接 0，比較器跟寫 0 的選擇器合成時修剪。
- `NeuronUpdate`：
    - parameter `WEIGHT_WIDTH`、`MEMBRANE_INT_WIDTH`、`MEMBRANE_FRAC_WIDTH`、`DECAY_FRAC_WIDTH`、`ROUND`、`SATURATE`、`SPIKE_OUTPUT`、`COMPUTE_LATENCY`。
    - 輸入 `decay_code`、`weight_code`、`membrane`、`threshold`，輸出 `spike`、`new_membrane`。實例名 `neuron_update`、乘積訊號 `rounded_product` 是約束檔 `salt_conv_impl.xdc` 找 DSP 用的名字，不能改。
- 門檻檔格式：
    - 一行一個 $o_c$，依 $o_c=0,1,\dots,OC-1$ 排，不寫 `@位址`。
    - 每行是 $w$ 位元二補數寫成的 hex 數，固定 $\lceil w/4\rceil$ 個字元，最左邊補 0。
- 衰減表檔格式：
    - 第 $\Delta t-1$ 行(從 0 數)是 $A[\Delta t]$，共 $\Delta t_{\max}$ 行，不寫 `@位址`。
    - 每行是 $f_a$ 位元無號數，固定 $\lceil f_a/4\rceil$ 個 hex 字元，最左邊補 0。
- 訓練端兩版(繞回、飽和)共用同一張衰減表：深度 $\Delta t_{\max}=75$，$f_a=6$，值 $60,56,53,\dots,1$。
- 匯出時檢查(`scripts/fpga_export.py`)：門檻超出 $w$ 位元、衰減表超出 $f_a$ 位元，都 raise。訓練端量化模型檔存衰減表 `decay_table`、門檻 `v_th`(每個 $o_c$ 一個值，不會有同一個 $o_c$ 不同的情況)(遷移到新訓練端 改)。

## 驗證

- testbench `sim_1/new/lib/tb_neuron_update.sv`，答案 `scripts/lib/gen_neuron_update_ref.py`，腳本 `scripts/lib/run_tb_neuron_update.tcl`(SaltFC Part 6 膜電位更新拆模組 搬到 lib，串 `DecayLookup` → `NeuronUpdate`)。
- 答案用 `scripts/reference_model.py` 的 `decay_lookup` + `neuron_update`(照整數.md 第 3 節，支援 truncate、飽和、$f_V>0$，手算測試在 `scripts/tests/`)，逐筆比 $s$、$\hat V_{new}$(遷移到新訓練端 改)。
    - 答案檔每行多一欄 $\hat V'$(不給門檻算的)，`SPIKE_OUTPUT = 0` 時比 $s=0$、$\hat V_{new}=\hat V'$。
- 參數組：8 組位寬 × `ROUND` × `SATURATE`(`SPIKE_OUTPUT = 1`)，加 8 組 × `SATURATE`(`SPIKE_OUTPUT = 0`、`ROUND = 1`)，共 48 組。
    - 訓練端 4 組：
        - $w=12$、14、9、11。
        - 衰減表用 `sources_1/mem/` 匯出的檔，腳本確認跟量化模型檔相同。
        - 門檻除了隨機值，也用這層實際的逐 channel 門檻。
    - 人工 4 組：
        - $b=3,w=4,f_a=3,\Delta t_{\max}=2$、`TIME_WIDTH = 2` 全部窮舉。
        - $b=2,w=2,f_a=1,\Delta t_{\max}=1$ 位寬下限，全部窮舉。
        - $f_V=2$、$b+f_V$ 比 $w$ 寬，$\hat V$、$q$、$\Delta t$ 窮舉。
        - $w=21,f_a=12$(乘積 33 位元)邊界值組合加 2 萬筆隨機。
    - 人工衰減表的最後一格不能是 0，不然跟「超過表深度 $A=0$」分不出來。
- 必測邊界：
    - $\Delta t=0$、1、$\Delta t_{\max}$、$\Delta t_{\max}+1$。
    - 負的 $\hat V$ 在 round 時往更負的方向捨。
    - 加完 $q$ 往上、往下溢位，繞回、飽和各一次。
    - $\hat V'=\hat v_{th}$ 要 fire。
    - $q$ 的最大、最小值。
- 反向測試要抓到：
    - $\Delta t=0$ 沒給 1.0。
    - round 不加半格(只有 `ROUND = 1` 的組 FAIL)。
    - 飽和時正溢位改成繞回(只有 `SATURATE = 1` 的組 FAIL)。
    - fire 判斷 `>=` 改成 `>`。
    - 超過表深度的判斷 `>` 改成 `>=`。
    - `SPIKE_OUTPUT = 0` 的寫回改成「到門檻寫 0」。
    - 答案檔改一個值。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 2、3 節：從浮點換成整數的推導，四步的位元數、邊界情況、數字例子。
