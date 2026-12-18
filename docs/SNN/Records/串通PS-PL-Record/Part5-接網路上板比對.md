# 串通 PS-PL Part 5 接網路上板比對

## 上板 125 MHz 的時序、資源，繞回、飽和兩版(2026-12-18)

### 條件

- 要回答什麼：整個上板電路(block design 加串接模組 `BoardChain`)兩版在 125 MHz 的 setup、hold 餘裕、最長路徑，資源依模組分開，跟各自單獨合成的數字對照(spec 第 9 項)。
- 電路：頂層 `SaltBoardTop`，block design `salt_board`(DMA stream、寫 DDR 那一端 128 位元，GPIO 通道 2 3 位元)，`BoardChain` 的播放器 `ADDR_WIDTH = 11`、`READ_LATENCY = 1`，µs 換 ms `PRODUCT_STAGES = 3`，`ResultSender` FIFO 用 BRAM、深度 512。
- 網路參數：`scripts/net/salt_conv_fc_net_params.tcl` 的目標設定($R=2$、$C=2$ 重疊，FC 一列 4 顆，FIFO 深度 16，`STALE_CLEAR = 0`，`TIME_WIDTH = 16`)，量化模型照 `quant_versions.txt`(繞回 `quant_b7_g1_outpt`、飽和 `quant_b7_sat_w9-11-11`)。
- 時脈：`pl_clk0` 要求 125 MHz，Vivado 算出 124.998749 MHz，時序約束由 PS 的 IP 產生。
- 版本：Vivado 2025.2，part `xck26-sfvc784-2LV-c`，board `kv260_som` 1.4。
- 跑法：`SaltBoard/scripts/create_project.tcl` 建專案，`build_bitstream.tcl wrap`、`build_bitstream.tcl saturate` 各跑一次(project mode，預設指令)。資源是布局繞線後的 `util_hier.rpt`。

### 結果

| 項目 | 繞回 | 飽和 |
|---|---|---|
| setup 餘裕 | +2.759 ns | +2.588 ns |
| hold 餘裕 | +0.010 ns | +0.011 ns |
| 最長路徑 | FC 內：`pipe_last_time` → 乘法 DSP，10 級，4.974 ns | conv1 內：`pipe_time` → 乘法 DSP，11 級，5.229 ns |
| hold 最緊的路徑 | DMA 的位址計數 → SmartConnect | 同左 |

| 模組 | 繞回 LUT | 繞回 FF | 飽和 LUT | 飽和 FF | RAMB36 | RAMB18 | DSP |
|---|---|---|---|---|---|---|---|
| 全部 | 6,552 | 7,437 | 6,562 | 7,395 | 19 | 6 | 16 |
| block design | 4,776 | 6,303 | 4,783 | 6,303 | 6 | 1 | 0 |
| `BoardChain` | 1,740 | 1,134 | 1,743 | 1,092 | 13 | 5 | 16 |
| 　播放器 `EventPlayer` | 122 | 139 | 123 | 139 | 0 | 0 | 0 |
| 　µs 換 ms | 9 | 19 | 9 | 19 | 0 | 0 | 4 |
| 　網路 `SaltConvFCNet` | 1,458 | 889 | 1,464 | 847 | 10 | 5 | 12 |
| 　`ResultSender` | 151 | 87 | 147 | 87 | 3 | 0 | 0 |

- µs 換 ms 被合成攤平進 `BoardChain`，報告沒有它自己一列：表上是 `BoardChain` 減掉另外三個模組。
- block design 裡(繞回)：AXI Interconnect 2,534 LUT、2,952 FF，DMA 1,474 LUT、2,352 FF，SmartConnect 373 LUT、473 FF，BRAM Controller 288 LUT、314 FF，GPIO 83 LUT、179 FF。

單獨合成的數字對照：

| 模組 | 單獨量的 | 出處 | 這次(繞回) |
|---|---|---|---|
| 播放器 | LUT 119、FF 156 | 串通 PS-PL Part 2 傳輸上板 Record(上板電路裡) | LUT 122、FF 139 |
| µs 換 ms | LUT 16、FF 50、DSP 4(payload 23 位元) | 時間處理 T1 µs 換 ms Record | LUT 9、FF 19、DSP 4(payload 14 位元) |
| 網路 | LUT 1,470、FF 859、BRAM 12.5、DSP 12(合成後) | 時間處理 T5 開STALE_CLEAR量測(`STALE_CLEAR = 0`) | LUT 1,458、FF 889、BRAM 12.5、DSP 12(布局繞線後) |
| `ResultSender` | LUT 148、FF 87、BRAM36 3(布局繞線後) | 串通 PS-PL Part 4 結果送出 Record | LUT 151、FF 87、BRAM36 3 |

### 說明

- 兩版 setup、hold 都 $\ge 0$，照 spec 第 9 項可以上板。
- 最長路徑都在網路裡的乘法 DSP，不經過 `idle`、判斷跑完、GPIO：`idle` 接出來(串通 PS-PL Part 3 空了port 的組合邏輯)沒有變成最長路徑，最差 10 條都沒有它。
- hold 最緊的還是 block design 裡 DMA → SmartConnect，跟串通 PS-PL Part 2 傳輸上板 的 +0.011 同一段，不是這個 Part 加的電路。
- 每個模組放進上板電路後跟單獨量的差不多。差最多的是 µs 換 ms：payload 從 23 位元變 14 位元(spec 第 1 項在前面拆、只帶 6 位元的座標)，SRL、FF 跟著少。網路的 FF 多 30 顆、LUT 少 12 顆，一邊是合成後、一邊是布局繞線後的數字，BRAM 輸出暫存器布局時會搬(開發守則「布局後的 FF 不拿來比」)。
- block design 比串通 PS-PL Part 2 傳輸上板 多 369 顆 LUT、564 顆 FF。LUT 幾乎都在 DMA(+367)。FF 是 DMA 多 677、SmartConnect 少 160：DMA 的 stream、寫 DDR 那一端從 64 改成 128 位元，寫 DDR 那一端跟 HPC0 同寬，SmartConnect 不用再做寬度轉換。
- 網路兩版 LUT 差 6 顆、FF 差 42 顆：飽和版膜電位暫存器比較窄(FC 11 位元對 14 位元，`membrane_register` 127 對 157 顆 FF)。

## 上板前碰到的板子問題：開不了機、連不到網路(2026-12-18)

### 條件

- 要回答什麼：上板前板子開不了機、PC 連不到板子的原因，怎麼解掉的。
- 板子：KV260，SD 卡是 Prophesee 官方 PetaLinux image(主機名稱 `xilinx-kv260-starterkit-20222`)，QSPI 的開機程式是 2023.2(FSBL)、U-Boot 2023.01。
- 網路：PC 跟板子接同一台 switch，路由器 `192.168.168.1`，PC 是 `192.168.168.222`。
- 看法：J4(micro-USB，UART/JTAG 共用)接 PC，板子的 console 是 COM5(115200、8N1)，另一個 COM8 是 HDMI/DP 轉換晶片的訊息。腳本沒進 repo。

### 結果

開機：

| 次 | 怎麼開 | U-Boot 對 SD 卡 | 結果 |
|---|---|---|---|
| 1 | 插電，自動開機 | `Card did not respond to voltage select! : -110` | 讀不到 SD 卡，改試 USB、網路開機(PXE)，卡在網路開機 |
| 2 | SD 卡重插，插電，自動開機 | 同上 | 同上 |
| 3 | SD 卡插 PC 讀過再插回，插電，倒數時停住自動開機，手動 `mmc rescan`、`mmc info` | 有回應：SD High Speed 50 MHz、29.5 GiB、4-bit | 接著 `boot`，從 SD 卡開進 Linux |

- SD 卡插 PC(唯讀看)：MBR，第 1 分割區 FAT32 2 GB 標籤 `boot`(`Image`、`boot.scr`、`ramdisk.cpio.gz.u-boot`、`system.dtb` 都在，Windows 標「可能有問題」，像是上次沒正常卸載)，第 2 分割區 Linux 4 GB。

網路：

| 誰 | IPv4 | 怎麼來的 |
|---|---|---|
| U-Boot | `192.168.168.116` | U-Boot 自己發 DHCP |
| Linux(改之前) | `192.168.1.108` | `/etc/systemd/network/10-eth0.network` 寫死的固定 IP |
| Linux(改之後) | `192.168.168.116`(`dynamic`) | DHCP |

- 改法：`10-eth0.network` 改名成 `10-eth0.network.bak`，`sudo systemctl restart systemd-networkd`，`eth0` 回到系統預設的 `/lib/systemd/network/80-wired.network`(`DHCP=yes`)。要改回固定 IP 就把 `.bak` 改回來。
- 主機名稱 `xilinx-kv260-starterkit-20222` 在 PC 上解析得到(Windows 的 LLMNR)，解析到 IPv6 link-local `fe80::20a:35ff:fe28:d8be`，ping、ssh 都通，主機金鑰跟以前 `192.168.1.108` 那把相同。`.local`(mDNS)解析不到。
- `~/.ssh/config` 的 `kv260` 改成 `HostName xilinx-kv260-starterkit-20222`。

### 說明

- 開不了機：
    - `Card did not respond to voltage select` 是 U-Boot 跟 SD 卡協商電壓那一步卡沒回應，還沒讀到任何檔案，跟卡裡的檔案、上次沒正常卸載都無關：那個標記到第 3 次還在，照樣開機成功。
    - 第 3 次成功前改了兩件事：卡又拔插一次，開機時多了一次手動 `mmc rescan`(多一點時間、多一次初始化)。分不出是哪一件讓它變好，原因沒找到。
    - 再發生時：接 J4 看 COM5，倒數時停住自動開機，`mmc rescan`、`mmc info` 有回應就 `boot`。要確定原因，重開幾次都不停住，看是不是時好時壞。時好時壞就換一張 microSD 卡試。
- 連不到網路：
    - 原因是 Linux 用固定 IP `192.168.1.108`，PC 在 `192.168.168.x`。同一台 switch 也連不到：兩邊不在同一個網段，封包都丟給預設閘道。
    - 看到 U-Boot 拿到 `192.168.168.116`，不代表 Linux 也是那個 IP：兩個各自設定。
    - 改成 DHCP 之後 IPv4 會變，所以用主機名稱連。主機名稱解析到的 IPv6 link-local 位址從 MAC 算出來，不跟 IPv4 變。前提是 PC 跟板子在同一個網段。
