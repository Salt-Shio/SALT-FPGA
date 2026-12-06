# SaltFC Part 12 合成量測

狀態：現行

## 範圍

- 整條網路放進同一次布局，4.8 ns 還過不過、最長路徑在哪、總共吃多少資源：之前都是分段量(SaltConvNet、conv2 → 轉接模組 → SaltFC、SaltFC 單層)，分段過不代表整條過。
- 加一個極限測試：BRAM 用到約一半時，各模組搶附近的 BRAM 位置，4.8 ns 還剩多少餘裕。
- 合成共用流程抽成一支腳本。

## 決策與理由

- 實際網路 `net/SaltConvFCNet`：繞回、飽和各一次，參數同 SaltFC Part 11 整條網路比對 的前兩組(FC $n_{col}=4$、三層 FIFO 16、$R=2,C=2$ 重疊)，4.8 ns。不量 $n_{col}=1$、FIFO 2(只為模擬逼反壓)、其他管線設定、其他週期。
- 飽和版 FC 的 `.mem` 用訓練端 `tools/export_fpga.py --fc-cols 4` 匯出到 `sources_1/mem/<飽和版資料夾>/`(不選合成腳本讀 `sim_1/new/net/ref/`)：每層都從 `quant_versions.txt` 指的資料夾讀。
- 合成共用流程抽成 `scripts/synth_common.tcl`(同 `sim_common.tcl` 的分法)，兩層串接的腳本跟著改。
- 極限測試(使用者 2026-11-14 加的)：
    - 目標 BRAM 約 84 顆(假設 144 顆裡有 60 顆給別的電路，±5 顆)。不擋 BRAM 位置，讓工具從 144 顆裡挑。
        - 占掉那 60 顆的電路用到的 LUT、繞線沒有模擬，結果偏樂觀。
    - 網路：
        - conv1 → conv2 → conv3(16 通道 K3 S2 P0，輸出 4×4)→ 轉接模組 → FC1(256 → 512，fire)→ FC2(512 → 256，fire)→ FC 輸出層(256 → 10，不 fire)→ 膜電位暫存器。多一層 conv 縮小攤平寬度是使用者提的。
        - 兩層隱藏讓最大一顆權重記憶體約 29 顆 BRAM，不是一顆跨七十顆(結果沒過時分不出是互搶還是 FC 結構)。
    - 三層 FC 都 $n_{col}=4$：
        - 跟量過的輸出層同一種控制寬度，每層 FC 的時序能跟 SaltFC Part 8、9 的單層量測比。
        - 代價是每筆事件 FC1 128 拍、FC2 64 拍，不影響時序量測。
    - 權重、門檻用固定 seed 的亂數(用真的權重可能被內容修剪，例如 SaltFC Part 8 pipeline 整合 的門檻 BRAM 56 根輸出腳只接 8 根)，用訓練端的打包函式寫 `.mem`。
        - 衰減表借訓練端現有的(conv3 借 conv2、FC1/FC2/輸出層借輸出層)。
        - 新層 $i_V$ 同 conv2(繞回 14、飽和 11)。
    - 只合成、不模擬(FC 接 FC 在模擬裡沒跑過，使用者同意)。
    - 原定先只合成看 BRAM 數，不在 79~89 就調 FC1 的輸出寬度。
        - 結果行不通：Vivado 把唯讀記憶體的深度補到 2 的次方，FC1 = 512 時 BRAM 總數 73,576 時 129，中間沒有。使用者決定不強制到 84，布局 73 顆那版。
    - SaltFC Part 7 spike 挑選 留下的「`FCSpikeSelect` 的合成量測」在這裡量到：FC1、FC2 會 fire。
- 合成腳本的 `DONT_TOUCH` 檢查改成只看膜電位更新的 DSP：
    - FC 的 $n_{in}$ 不是 2 的次方、列數又多時，權重位址 $y\cdot n_{in}+\text{src}$ 會合成成 DSP(極限測試試 $n_{in}=576$ 時碰到)，那顆沒有切點暫存器可搬，不用擋。
    - 原本要求所有 DSP 都套上，碰到這種情況會停下。
- 設計大的 FC 時，權重深度(列數 × $n_{in}$)最好剛好在 2 的次方以內：$n_{col}=4$ 時 FC 權重的 BRAM 數只看深度落在哪個 2 的次方之內，補成 65536 字時兩顆串接，$R=2$ 的第二級還併不進 BRAM(量測見同號 Record)。
- 使用者決定不做(2026-11-19)：
    - 極限測試補到約 82 顆(FC2 後面多一層 FC 256 → 128，權重 8192 字剛好 2 的次方，約 +9 顆，比過 FC1、FC2 改 $n_{col}=5$ 約 87 顆但控制寬度沒量過、conv1 改 32 通道約 85 顆但神經元記憶體可能串接在 conv1 最長路徑上)。
    - 量最高時脈(照 UG949 用更緊的週期多跑幾次)：只跑 4.8 ns 一次只能說過不過、大概剩多少。

## 實作規則

- 腳本：`scripts/synth_common.tcl`(共用流程)、`scripts/net/synth_salt_conv_fc_net.tcl`(整條網路)、`scripts/net/synth_salt_stress_net.tcl` + `scripts/net/SaltStressNet.sv`(極限測試的頂層，只給合成用，不在 `sources_1/new` 底下、不加進 Vivado 專案)+ `scripts/net/gen_salt_stress_net_mem.py`(網路形狀只定義在這裡、亂數資料檔、`generics.txt`，寫到 `SaltNET.runs/stress_net_mem/`，不進版控)。怎麼跑看腳本檔頭跟開發守則。
- 合成腳本確認膜電位更新的 DSP 都套上 `DONT_TOUCH`(整條網路 12 顆、極限測試 24 顆)。

## 驗證

- 飽和版 `out_weight.mem`、`out_decay.mem` 匯出：
    - conv 6 個檔跟 HEAD 逐 byte 相同，FC 2 個檔跟 SaltFC Part 11 整條網路比對 testbench 用的相同。
    - 訓練端 `git status` 不變。
- `synth_common.tcl` 抽出(行為不變的整理)：同一份 RTL，改前(git HEAD 的腳本)、改後各跑繞回、飽和，`info.txt`、`util.rpt`、`util_hier.rpt`、`timing_summary.rpt`、`worst.rpt` 除了表頭(日期、指令)逐行相同。
