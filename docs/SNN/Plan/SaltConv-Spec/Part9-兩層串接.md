# SaltConv Part 9 兩層串接

狀態：現行

## 範圍

- 訓練端量化模型的 conv1、conv2 放到硬體上串起來跑，輸出、兩層最終狀態都要跟軟體逐位元相同。
- 量輸入送完之後還要等幾拍才到最終狀態。
    - 合成確認兩層之間沒有組合邏輯穿過兩層讓時序變長。
- 管線只用目標設定 R2C2 重疊：其他 7 種管線由單層測試涵蓋，串接不會讓它們的行為不同。

## 決策與理由

- 頂層 `SaltConvNet` 固定兩層，conv1 的 `out_*` 直接接 conv2 的 `in_*`：conv 接 conv 時欄位直接對應($o_c\to c$、$o_y\to y$、$o_x\to x$、$t\to t$)，不用轉接。
    - 幾何只給網路輸入大小和每層的 $K$、$S$、$P$、$OC$。
        - 各層輸出大小、層跟層之間的位寬都在模組裡推出來，上下層對不上的組合寫不出來。
    - 每層各自一份的參數(幾何、$i_V$、衰減表深度、FIFO 深度、資料檔)加 `CONV1_`、`CONV2_` 前綴。
        - 全網路共用的(時間位寬、$b$、$f_V$、$f_a$、捨入、溢位、管線設定)不加。
- 乘法一律用 DSP(`use_dsp = "yes"`，不做成參數)：
    - Vivado 自己選時 $w=9$ 用 LUT 做乘法，這一段時序一直最緊。
        - DSP 用量很少(整顆 1248 個，兩層 8 個)，各層資源類型也一致。
    - 兩層串接飽和版 4.8 ns(2026-10-21)：
        - Vivado 自己選 WNS −0.118、LUT 1607、DSP 4。
        - 強制 DSP +0.028、LUT 1276、DSP 8。
    - 決定之前的單模組量測(2026-10-11，膜電位更新不拆管線，輸入輸出各包一層暫存器)：
        - LUT 乘法每組快 0.14~0.43 ns，代價是每顆多 70~95 LUT、6~10 CARRY8。
        - DSP 慢在純組合邏輯穿過 DSP 內部每一級。拆管線、切點併進 PREG 之後這個比較不成立。
    - 只影響合成，模擬器忽略這個屬性。
- 布局時擋住乘法 DSP 的暫存器搬動，這幾顆 DSP 設 `DONT_TOUCH`：
    - `place_design` 的 Physical Synthesis In Placer(PSIP)有一項 DSP Register optimization(預設開)，在布局初期用估計的延遲，把 DSP 裡的切點暫存器搬到外面的一般暫存器。
    - 對照(飽和版 4.8 ns，同一份 RTL 跟流程，同樣輸入重跑結果完全相同，兩次可以直接比)：
        - 預設搬了 1 顆，繞線後 +0.028。
        - 擋住 +0.136。搬了之後進切點那段慢 0.116 ns、出切點那段快 0.089 ns。
        - 不准搬時本來就是進切點比較緊，搬了等於把延遲加到比較緊的一邊。
    - `place_design -psip_options`(只關單一項)xck26 不支援(`Vivado_Tcl 4-2585`)，所以用 `DONT_TOUCH`。
    - 只擋乘法 DSP。
        - BRAM 輸出暫存器的搬動照常讓工具決定。
    - 單次布局的結果，只能說這一次搬了比沒搬差，不保證每次都差。
- 約束只在實作用：寫進 RTL 的 `dont_touch` 會在合成時就生效，可能連「切點暫存器併進 DSP」都擋掉(沒實測)。
- 合成量測流程進 repo(原本每次在暫存目錄重寫)：
    - 頂層直接用 `SaltConvNet`、參數用 `-generic` 帶。
    - 怎麼跑看腳本檔頭跟開發守則。

## 實作規則

- 檔案：`SaltNET/SaltNET.srcs/sources_1/new/net/SaltConvNet.sv`(SaltFC Part 0 專案結構 改路徑)。
- 約束檔 `SaltNET.srcs/constrs_1/new/salt_conv_impl.xdc`：
    - 乘法 DSP(`*neuron_update/rounded_product`)設 `DONT_TOUCH`，合成之後才讀。
    - 正式專案加這個檔時要設 `USED_IN_SYNTHESIS false`。
- 合成腳本確認膜電位更新的 DSP 都套上 `DONT_TOUCH`(兩層 8 顆)，沒套上就報錯停止。

## 驗證

- 答案：
    - `gen_salt_conv_ref.py` 同一次計算另外寫 `sim_1/new/net/ref/salt_conv_net_SAT<0|1>.txt`(網路輸入、conv1 輸出、conv2 輸出、兩層最終 $(\hat V,t_{last})$)。
    - 寫之前確認 conv2 的輸入事件逐筆等於 conv1 的輸出。
- testbench `tb_salt_conv_net_common.svh` + 三支，腳本 `scripts/net/run_tb_salt_conv_net.tcl`：
    - `tb_salt_conv_net_ready_high`(一直收，量延遲用)、`_ready_random`(每拍隨機)、`_ready_burst`(長時間擋、長時間收交替)。
    - 單層的 `ready_alternate` 沒做串接版：它針對單層某些停住位置，串接時 random、burst 已經讓層跟層之間的 ready 一直變。
    - 比：網路輸出逐筆、conv1 → conv2 交握成功的每一筆、兩層最終狀態。
    - 協定：
        - 網路輸出和層跟層之間兩個介面都查「送不出去時 valid 不掉、內容不變」。
        - conv1 清除期間 `in_ready=0`、conv2 清除期間 conv1 的輸出不被收。
    - 單層查過的(讀出值、單層拍數、停住位置的涵蓋)不重複。
- 參數組：繞回、飽和兩版，test 前 10 筆，R2C2 重疊。
- 「多支 testbench 各開一個子 Vivado 依序跑」收成 `sim_common.tcl` 的 `run_testbenches_in_children`，單層、串接共用。

## 概念

- [模型運作/整數.md](../../Concept/模型運作/整數.md) 第 5 節「spike 往下一層送」：conv 接 conv 時欄位怎麼對應。
- [電路/SaltConv管線.md](../../Concept/電路/SaltConv管線.md) 第 2 節「下游收不了」：反壓怎麼一路往前傳。
