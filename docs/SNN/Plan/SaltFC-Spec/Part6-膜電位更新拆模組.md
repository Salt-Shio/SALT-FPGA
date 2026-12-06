# SaltFC Part 6 膜電位更新拆模組

狀態：現行

## 範圍

- conv 每顆神經元有自己的 $t_{last}$，① 時間間隔、查衰減碼在膜電位更新裡每份各算。
    - FC 整層共用 $t_{last}$，一列只要 1 份 ①，$n_{col}$ 顆共用。直接用原本的 `NeuronUpdate`，FC 會多 $n_{col}-1$ 份衰減表。
    - 另寫一份 ②③④ 又跟 conv 重複。
- 把膜電位更新拆成兩個 lib 模組，兩層 top 都例化「衰減查表 + 膜電位更新」，只有份數不同。
    - 加 spike 開關。
- 不含 FC 的時間暫存器(SaltFC Part 8 pipeline 整合)。

## 決策與理由

- 拆成兩個獨立的 lib 模組：

| 模組 | 內容 | conv 份數 | FC 份數 |
|---|---|---|---|
| 衰減查表 `DecayLookup` | ① $\Delta t$ → 衰減碼 $A$(含 $\Delta t=0$ 給 1.0、超過 $\Delta t_{\max}$ 給 0) | $M\times M$ | 1 |
| 膜電位更新 `NeuronUpdate` | ②③④，輸入 $A$、$\hat V$、$q$、門檻。$C=2$ 的切點留在 ② 之後。加 spike 開關 | $M\times M$ | $n_{col}$ |

    - 不選「膜電位更新加參數，選內部算 ① 或外部接 $A$」：
        - FC 那一份 ① 一定在 $n_{col}$ 份外面，衰減查表還是要獨立成模組，參數只是把它藏進 conv。
        - port 不能照參數拿掉，兩種模式的 port 永遠都在，兩種都要測。
    - 不選「FC 的 ① 寫在 SaltFC top」：① 會有兩份。
    - ① 小也包模組：有減法、比較、ROM，照「有邏輯才包模組」(SaltFC Part 5 神經元與門檻記憶體)。
- 名字：
    - 衰減查表叫 `DecayLookup`，不叫 `DecayTable`(還有 $\Delta t$ 減法跟兩種特例，不只 ROM)。
    - 膜電位更新用 `git mv` 搬到 lib，沿用 `NeuronUpdate` 跟實例名 `neuron_update`，約束檔的 `*neuron_update/rounded_product`、testbench 的階層路徑不用改。
- spike 開關 `SPIKE_OUTPUT`(跟 SaltFC 同義同名)：關掉時 $s$ 固定 0、$\hat V_{new}=\hat V'$，門檻例化時接 0，比較器跟寫 0 的選擇器合成時修剪。
    - 不選「模組只輸出 $\hat V'$，比門檻、寫 0 交給各層 top」：同一段邏輯兩份。
    - 不選「模組不動，給一個到不了的門檻」：飽和版 $\hat V'$ 最大 $2^{w-1}-1$，$w$ 位元門檻沒有比它大的值。
    - conv 理論上也可以不 fire(只累積膜電位)，所以模組不假設 conv 一定 fire。
        - SaltConv 例化時傳 1(SaltConv 要不要開這個參數列在延後事項)。
- FC 最後一列空位置的 fire 遮罩($y\cdot n_{col}+x<n_{out}$)在 SaltFC top 做，不放進模組。
- FC 的兩個時間暫存器(事件暫存器的 $t$、上一筆 $t$)跟管線位置帶的 $t$、$t_{last}$ 放 SaltFC Part 8 pipeline 整合：更新時機是最後一列推進那拍，屬於那邊的推進規則，這裡寫了也接不上、測不到。

## 實作規則

- `lib/DecayLookup.sv`：
    - ① 整段從原本的 `NeuronUpdate` 搬過來，邏輯、衰減表屬性(`rom_style = "distributed"`)不變。
    - parameter `TIME_WIDTH`、`DECAY_FRAC_WIDTH`、`DECAY_TABLE_DEPTH`、`DECAY_FILE`。
    - 輸入 `event_time`、`last_time`，輸出 `decay_code`($f_a+1$ 位元)。
- `lib/NeuronUpdate.sv`：
    - 拿掉 `TIME_WIDTH`、`DECAY_TABLE_DEPTH`、`DECAY_FILE`。
    - 留 `DECAY_FRAC_WIDTH`(乘積位寬、右移、round 加半格要用)。
    - `last_time`、`event_time` 換成 `decay_code`，跟 `DecayLookup` 的輸出同名直接接。
    - 加 `SPIKE_OUTPUT`。運算規則見 SaltConv Part 5 膜電位更新。
- SaltConv 每個 bank 的 generate 區塊例化 `decay_lookup`(接 BRAM 讀出的 $t_{last}$ 跟讀出那一級帶的 $t$)再接 `neuron_update`，`SPIKE_OUTPUT` 傳 1。
- `tb_neuron_update` 只測 lib 模組，照資料夾規則搬到 lib(`sim_1/new/lib/`、`scripts/lib/`)。

## 驗證

- `tb_neuron_update` 串 `DecayLookup` → `NeuronUpdate`、加 `SPIKE_OUTPUT` 參數組(內容見 SaltConv Part 5 膜電位更新 的驗證)。
    - 答案檔每行多一欄 $\hat V'$，重產後前 7 欄跟改動前逐行相同。
- 反向測試要抓到：`SPIKE_OUTPUT = 0` 的寫回改成「到門檻寫 0」(spike 關的組全部 FAIL)。
- conv 這邊行為不變：
    - 合成後(布局前，兩層串接)兩版跟 HEAD 比 `report_utilization` 逐行相同、每顆 BRAM 的 `DOA_REG`/`DOB_REG` 相同、約束套上 8/8 顆乘法 DSP。
    - `tb_salt_conv_ready_high` R2C2 重疊、`tb_salt_conv_net_ready_high` 重跑。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 3 節「單筆事件的更新」：四步的位元數、邊界情況、數字例子。
