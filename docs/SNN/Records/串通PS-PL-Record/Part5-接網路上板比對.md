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

## 上板比對：兩版 10 筆、繞回版反向測試(2026-12-18)

### 條件

- 要回答什麼：整條網路放上板子，DMA 收回來的每一筆更新跟訓練端的答案是否逐位元相同，兩版各 10 筆(spec 驗證「上板」)。`net_test` 的 5 個 `--inject` 會不會抓到該抓的錯。
- 電路：上一節的兩個 bitstream(`salt-board-wrap.bit.bin`、`salt-board-saturate.bit.bin`)，commit `b302f4f`。
- 輸入、答案：`SaltBoard/software/cases` 的 `net_cases_wrap.txt`、`net_cases_saturate.txt`，N-MNIST 測試集第 0~9 筆，$k = 125$(一 µs 125 拍，照實際時間播)，答案檔是 `gen_board_net_answer.py` 從整條網路的答案抽出的 `fc_update`。
- 板子：KV260，PetaLinux(SD 卡)，`pl_clk0` 讀回 124,999,999 Hz，u-dma-buf 1 MB。
- 跑法：`app_bundle`、`net_test`、`cases` 傳到板子的 `~/salt-board/`，`bash app_bundle/load-salt-board.sh <版本>`，`sudo ./net_test [--inject <項>] cases/net_cases_<版本>.txt`。
    - 板子沒有 `sftp-server`，scp 要加 `-O`(舊的 scp 協定)。
    - 用 `ssh kv260 '<指令>'` 跑時 PATH 沒有 `/sbin`，載入腳本的 `sudo insmod` 找不到，指令前面要加 `export PATH=$PATH:/sbin:/usr/sbin`。登入後在板子上直接跑不用。

### 結果

兩版各 10 筆：

| 樣本 | 繞回 收到 / 答案 | 飽和 收到 / 答案 |
|---|---|---|
| 0 | 1,450 / 1,450 | 1,465 / 1,465 |
| 1 | 1,199 / 1,199 | 1,218 / 1,218 |
| 2 | 1,972 / 1,972 | 1,976 / 1,976 |
| 3 | 1,581 / 1,581 | 1,589 / 1,589 |
| 4 | 1,533 / 1,533 | 1,551 / 1,551 |
| 5 | 1,500 / 1,500 | 1,514 / 1,514 |
| 6 | 1,227 / 1,227 | 1,227 / 1,227 |
| 7 | 1,075 / 1,075 | 1,085 / 1,085 |
| 8 | 1,608 / 1,608 | 1,616 / 1,616 |
| 9 | 1,149 / 1,149 | 1,149 / 1,149 |
| 判定 | ALL PASS | ALL PASS |

- 每一筆都是丟 0 筆、不符 0 筆，結尾的更新次數等於答案行數。
- 10 筆跑完 `real` 1.9 秒(兩版一樣)。

繞回版反向測試：

| `--inject` | 預期 | 結果 |
|---|---|---|
| `flip` | FAIL | 10 筆都 FAIL，每筆不符 1 筆(中間那筆第 0 顆 $\hat V$ 差 1)，判定 FAIL |
| `drop` | PASS，丟 1 筆 | 10 筆都收到答案行數減 1、丟 1 筆、不符 0 筆，ALL PASS |
| `lose` | FAIL | 10 筆都 FAIL：收到 + 丟筆 ≠ 結尾的更新次數 |
| `count` | FAIL | 10 筆都 FAIL：更新次數少於答案行數(例如第 0 筆 713 對 1,450) |
| `nodma` | 2 秒逾時，GPIO 通道 2 是 1 1 1 | 10 筆都逾時，`DMASR` 0，`send_done 1 last_accepted 1 idle 1`，判讀為「網路跑完，卡在 ResultSender 或 DMA」 |

### 說明

- 兩版 10 筆都跟訓練端的答案逐位元相同，丟 0 筆。DMA 一直收的時候，$k = 125$ 照實際時間播，`ResultSender` 的 FIFO 沒有滿過。
- 整串模擬沒有含的 block design 那一側，這次在板子上有驗到：
    - 128 位元寫進 DDR 的 byte 排法、TKEEP：每一筆的 t、編號、10 顆 $\hat V$ 都對得上答案，排錯會全部不符。
    - GPIO 通道 2：`nodma` 讀到三個位元都是 1，只表示三條線都讀得到 1。三個都是 1，分不出位元順序有沒有接反、有沒有卡在 1。這一節的 `net_test` 只在逾時時讀，下一節加了檢查。
- `count` 的寫法是寫進 $\lfloor N/2\rfloor$(spec 第 8 項)：播放器只播一半的事件，網路照樣跑完、送結尾，靠結尾的更新次數跟答案行數不同抓到。
- 反向測試 FAIL 時 `net_test` 在板子的 `~/salt-board/` 存了 `received_*.bin`，下一節跑完後刪掉了。

## 上板比對 2：GPIO 通道 2 的檢查、k = 1、重複跑(2026-12-18)

### 條件

- 要回答什麼：
    - GPIO 通道 2 三條線的順序有沒有接對、有沒有卡住(上一節分不出來)。
    - 網路收多快就播多快($k = 1$)時，在板子上是不是也逐位元相同。
    - 重複跑很多輪，會不會偶爾出錯。
- `net_test` 加了兩樣(spec 第 8 項、實作規則 `net_test`，標上板時加)：
    - GPIO 通道 2 的檢查：放開 reset 後 10 ms 內要讀到 `0 0 1`，整筆樣本至少讀過一次 `idle` 0(步驟 4、7 輪詢時順便讀)，DMA 完成後要是 `1 1 1`。
    - `--k <1..255>`：每筆樣本都用這個 $k$ 播，不用輸入檔裡的。
- 電路、輸入、答案、板子、跑法跟上一節相同。改過的 `net_test` 用 WSL 交叉編譯，`-Wall -Wextra` 沒有警告。
- 重複跑：板子上用 shell 迴圈跑 `sudo ./net_test --k <k> cases/net_cases_<版本>.txt`，FAIL 的那一輪把輸出存到 `/tmp`。

### 結果

| 跑法 | 繞回 | 飽和 |
|---|---|---|
| $k = 125$，10 筆 | ALL PASS | ALL PASS |
| $k = 1$，10 筆 | ALL PASS，跑完 0.18 秒 | ALL PASS，跑完 0.18 秒 |
| $k = 125$ 重複 | 50 輪，50 輪 ALL PASS | 中途停掉，見下面 |
| $k = 1$ 重複 | 500 輪，500 輪 ALL PASS | 中途停掉，見下面 |
| 5 個 `--inject` | 跟上一節相同 | 沒跑(spec 只要求繞回版) |

- 每一筆都是丟 0 筆、不符 0 筆。$k = 1$ 跟 $k = 125$ 收到的筆數相同。
- GPIO 通道 2 的新檢查兩版、兩種 $k$ 都通過。
- 飽和版的重複跑：使用者要停，迴圈跟著 ssh 斷線停了。迴圈最後才印輪數，所以不知道跑了幾輪、停在哪一種 $k$。`/tmp` 沒有 FAIL 的輸出，最後一輪的輸出是 ALL PASS：跑完的每一輪都 PASS。
- `--k 0`、`--k 256`、`--k` 給兩次，印用法、回傳 2。

### 說明

- 結論：整條網路放上板子，兩版跟訓練端的答案逐位元相同，照實際時間播、網路收多快就播多快都一樣。繞回版重複 550 輪沒有出過錯。
- $k = 1$ 也沒有丟筆：DMA 一直收的時候，`ResultSender` 的 FIFO 在最快的播法下也沒有滿。
- GPIO 通道 2：
    - 抓得到：任一條卡在 0 或 1，`idle` 跟另外兩條其中一條對調。`send_done`、`last_accepted` 在 `0 0 1` 讀到 0、在 `1 1 1` 讀到 1。`idle` 在 `0 0 1`、`1 1 1` 讀到 1，在清記憶體、計算時讀到 0。
    - 抓不到：`send_done` 跟 `last_accepted` 對調。兩條只差 µs 換 ms 的幾拍就一起變 1，PS 讀一次 GPIO 比這慢。對調只會讓逾時時「卡在哪一段」講錯，不影響比對。
    - 新檢查沒有反向測試：要讓它 FAIL 得改 RTL 把線接錯、重建 bitstream。只驗到該 PASS 時 PASS。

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
    - 上板測試中有一次 ssh 報 `Could not resolve hostname`，接著 `ping` 主機名稱就解析到了，再 ssh 也通。原因沒查，再發生時先 `ping` 一次主機名稱，還是不行就用 `ip addr` 看到的 IPv4 連。
