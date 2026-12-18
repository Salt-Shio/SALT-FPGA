# 串通 PS-PL Part 2 傳輸上板

狀態：部分規則被後面的 Part 改過

## 範圍

- 起因：串通 PS-PL Part 1 播放器 只在模擬跑過，輸入 BRAM 是 testbench 的陣列。PS 寫事件進 PL、PL 把結果送回 DDR 的路還沒在板子上走過。
- 要解決的：在 KV260 上跑一筆樣本的傳輸。
    - PS 把 $N$ 個事件寫進輸入 BRAM，經 GPIO 叫播放器開始。
    - 播放器照時間送出，AXI DMA 把送出的事件寫進 DDR。
    - PS 確認收回來的跟寫進去的相同。
- 不接網路：上板出錯時分得出是傳輸還是網路的問題。
- 不含：
    - `SaltConv`、`SaltFC`、`ConvToFCAdapter` 的「空了」port：串通 PS-PL Part 3 空了port。
    - 結果打包成 32 byte、FIFO、丟筆計數、結尾那一筆：串通 PS-PL Part 4 結果送出。
    - µs 換 ms、網路：串通 PS-PL Part 5 接網路上板比對。
    - 時脈拉到 200 MHz：功能確認之後再做。

## 決策與理由

### 1 播放器怎麼跟 block design 接起來

- 自己寫一個頂層 `.sv`，裡面例化兩個東西：
    - block design：裡面只有 Xilinx 的 IP(PS、GPIO、BRAM、DMA)，要接播放器的線設成對外的 port。
    - 串接模組 `BoardChain`(播放器 → µs 換 ms → 網路 → `ResultSender`)。(串通 PS-PL Part 5 接網路上板比對 改)
- 理由：
    - 改 RTL 直接重新合成就好。接網路時 RTL 會改很多次。
    - 接線好寫：GPIO 出來的 32 位元，在 `.sv` 裡一個欄位一行就切開。在 block design 裡每個欄位要放一個 Slice IP。
    - 之後接網路主要改頂層，block design 大致不動，出錯時比較好找。
- 比過的做法：播放器放進 block design 裡面。
    - `.sv` 不能直接當 block design 裡的方塊(UG994 Limitations of the Module Reference Feature)，要打包成 IP，或外面套一層 `.v`。
    - 打包成 IP 的話，每次改 RTL 都要重新打包。漏了這一步，上板跑的是舊的電路。
- 代價：
    - block design 的圖上看不到播放器。
    - 對外的 port 要一條一條設，約十幾條，只做一次。

### 2 上板專案放哪、叫什麼、怎麼建

- 專案叫 `SaltBoard`，放 `SALT-FPGA/SaltBoard/`，跟 `SaltNET` 同一層：

| 資料夾 | 放什麼 |
|---|---|
| `rtl/` | 頂層 `.sv` |
| `scripts/` | 建專案、產生 bitstream 的 Tcl 腳本 |
| `software/` | PS 的 C 程式 |
| `app_bundle/` | 載入 PL 要的檔 |
| `project/` | Vivado 專案，不進 git |

- 另開專案、不放進 `SaltNET`：`SaltNET` 專心跑模擬、合成量測，block design 不混進去。RTL 引用 `SaltNET` 的檔案，不複製。
- 專案跟 block design 用 Tcl 腳本建。
- 理由：
    - 接網路、除錯時會重建好幾次，一個指令就跑完。
    - 每個 IP 設成什麼都寫在腳本裡，出錯時查得到，改了什麼看 diff 就知道。
- 比過的做法：在 GUI 裡拉，專案檔跟 block design 檔進 git。block design 檔的 diff 很難讀。
- 代價：在 GUI 裡改的東西要寫回腳本，不然重建就沒了。

### 3 PS 跟 PL 之間用哪些 AXI 埠

| 方向 | 埠 | 寬度 | 接到 PL 的什麼 |
|---|---|---|---|
| PS 主動讀寫 PL | `M_AXI_HPM0_FPD` | 32 位元 | GPIO、輸入 BRAM、DMA 的暫存器，用 Vivado 自動接線放的 interconnect 分出去 |
| PL 主動寫 DDR | `S_AXI_HPC0_FPD` | 128 位元 | DMA |

- 理由：GENX320 用這兩個埠、這兩個寬度在板子上跑過。
    - 埠的寬度 PS 跟 PL 兩邊要相同，PS 那邊靠載入時的 `.dtbo` 設定。用一樣的就能照抄那段。
- 寬度不是為了速度選的，頻寬遠超過需要：
    - 一筆樣本 2000 × 8 = 16,000 byte，最短 124 ms 送完，約每秒 0.13 MB。
    - 128 位元在 125 MHz 的上限是每秒 2,000 MB，32 位元是每秒 500 MB。
- 不用 HPC 的 cache 一致功能。

### 4 輸入 BRAM 怎麼讓 PS 寫、播放器讀

- 接法(串通 PS-PL Part 1 播放器 定的)：A 埠接 AXI BRAM Controller 給 PS 寫，B 埠給播放器讀。
- 大小：一格 64 位元，共 2048 格，16 KB。
    - 理由：一格剛好放一筆事件，播放器的位址 11 位元，最多指 2048 格。
- 位址：PS 跟 BRAM 的兩個埠都用 byte 算，播放器用「第幾格」算。頂層把播放器的位址後面補 3 個 0(乘 8)再接到 B 埠，播放器不用改。
    - 例：第 5 筆事件，播放器送出 5，B 埠要的是 40。
- 讀出延遲：1 拍，播放器的 `READ_LATENCY = 1`。
    - 理由：BRAM Controller 模式的 Block Memory Generator 預設就是 1 拍。`READ_LATENCY = 1` 在 8 ns 的餘裕是 +4.744(串通 PS-PL Part 1 播放器 的 Record)。

### 5 GPIO 的位元怎麼排、reset 怎麼接

- AXI GPIO 一個 IP、兩個通道：欄位少，兩個通道裝得下，不用多寫一個要驗證的 AXI-Lite 模組。
- 位元排法(通道 1 是 PS 寫給 PL，通道 2 是 PL 給 PS 讀)：

| 通道 | 位元 | 放什麼 |
|---|---|---|
| 1 | 0 | `rst_n`，0 是 reset，1 是正常跑 |
| 1 | 1 | `start` |
| 1 | 15~8 | $k$ |
| 1 | 26~16 | $N$ |
| 2 | 0 | `send_done` |
| 2 | 1 | `last_accepted`：帶 last 的那筆被網路收下(串通 PS-PL Part 5 接網路上板比對 加) |
| 2 | 2 | `idle`：網路空了(串通 PS-PL Part 5 接網路上板比對 加) |

- 例：$N = 2000$(`0x7D0`)、$k = 125$(`0x7D`)：

| PS 寫的值 | 意思 |
|---|---|
| `0x07D0_7D00` | reset，同時放好 $N$、$k$ |
| `0x07D0_7D01` | 放開 reset |
| `0x07D0_7D03` | `start` 0 → 1，開始播放 |

- reset 分兩個：
    - 系統的 reset(PS 的 `pl_resetn0`)：reset Xilinx 的 IP，載入 PL 時一次。
    - GPIO 位元 0：直接接播放器的 `rst_n`，每筆樣本開始前一次。
- 理由：每筆樣本都要 reset 播放器，但 GPIO、DMA 不能跟著 reset，不然 PS 寫在 GPIO 的值會被清掉。
- 系統的 reset 會把 GPIO 清成 0，位元 0 跟著是 0，所以剛載入時播放器停在 reset。
- $N$、$k$ 不會被 GPIO 的 reset 清掉：播放器直接用 GPIO 送來的值，自己沒有存。

### 6 DMA 怎麼設定、PS 怎麼知道收完了

- 用簡單模式(Direct Register Mode)：C 程式寫 DMA 的暫存器，一次收一筆樣本，不用 driver。
    - 理由：一筆樣本收一次，比完才跑下一筆，中間停下來沒關係。
    - 比過的做法：Scatter/Gather。一次準備好幾個接收的緩衝區，收滿自動換下一個，給相機那種不會停的資料用。GENX320 用這種，要在 DDR 排清單，這裡用不到。
    - 不用 GENX320 的 V4L2 driver：它照 `EvtDecoder` 寫的，要改。自己寫暫存器，u-dma-buf 只負責給記憶體，其他都在自己的程式裡，好查。
- 長度填緩衝區的大小，不填 $N \times 8$，緩衝區要比 $N \times 8$ 大。
    - 長度是上限，什麼時候結束由 TLAST 決定。PG021 規定長度不能比實際收到的小，不然結果不保證。
    - 收完後 DMA 把長度暫存器改成實際收到幾 byte，PS 讀回來要等於 $N \times 8$，看得出少收、多收。
- 長度暫存器 26 位元：預設 14 位元最多 16,383 byte，Part 4 一筆樣本約 63,000 byte 裝不下。
- PS 怎麼知道收完：一直讀 DMA 的狀態暫存器，第 12 個位元(IOC_Irq)變 1 就是收完。
    - 不用中斷：要多寫 driver，PS 等的時候也沒有別的事要做。
    - 不看 `send_done`：它只代表 DMA 拿走了最後一筆，資料可能還沒寫進 DDR。

### 7 載入 PL 要哪些檔、`.dtbo` 寫什麼

- 照 GENX320 的做法，`xmutil loadapp` 載入，三個檔放板子的 `/lib/firmware/xilinx/salt-board/`：

| 檔 | 是什麼 | 從哪來 |
|---|---|---|
| `salt-board.bit.bin` | 電路 | Vivado 產生。繞回、飽和各一個 `salt-board-<版本>.bit.bin`，`load-salt-board.sh <版本>` 以這個名字放進去(串通 PS-PL Part 5 接網路上板比對 改) |
| `salt-board.dtbo` | 載入時要 Linux 做的設定 | `.dts` 用 `dtc` 編譯 |
| `shell.json` | 固定內容 | 照抄 GENX320 |

- `.dtbo` 寫三段，照 GENX320 的 `csnn-fpga-evtdec.dts` 抄，只改檔名：

| 段 | 節點 | 做什麼 |
|---|---|---|
| PL 本身 | `firmware-name`、`resets` | 載哪個檔、載入時 reset PL |
| 埠的寬度 | `afi0`(`xlnx,afi-fpga`) | PS 那邊的 AXI 埠設成跟 PL 一樣寬 |
| 時脈 | `clocking0`(`xlnx,fclk`) | `pl_clk0` 要求 124,998,749 Hz(Vivado 算的)。上板讀回 124,999,999 Hz，見 Record |

- 埠的寬度、時脈是 PS 裡的暫存器，載入 bitstream 不會改到，要靠這兩段叫 driver 去寫。
    - 漏了寬度：讀寫到的資料會錯。
    - 漏了時脈：頻率不對，事件送的時間跟著錯。比 125 MHz 快的話電路可能來不及算。
- 第 3 條的埠、寬度跟 GENX320 相同，`config-afi` 整行照抄。
- 時脈是 PS 用除法分出來的，除不出剛好 125 MHz。$k = 125$ 只讓送出的時間差一點，不影響結果。
- 為什麼用 125 MHz：
    - PL 裡全部同一個時脈，不用跨時脈。
    - 網路的 4.8 ns 是單獨合成、埠延遲 0 量的，接進 block design 過不過不知道。先確認功能，再拉到 200 MHz。
    - 配合 `EvtDecoder` 現在跑的 `pl_clk0`(約 125 MHz)。
- 不寫 GPIO、BRAM、DMA 的節點：
    - 寫了 Linux 會叫它們的 driver 來管。C 程式要自己讀寫這些 IP，DMA 兩邊都設定會互相干擾。
    - 沒寫照樣讀寫得到：`/dev/mem` 直接寫實體位址，跟 `AXI_GPIO_LED_BIONIC` 一樣。

### 8 DMA 要寫的那塊 DDR 怎麼拿到

- 用 u-dma-buf(GitHub `ikwzm/udmabuf`)要一塊 1 MB 的 DDR 當 DMA 的接收緩衝區。
    - 理由：DMA 只認實體位址、從開頭一路往後寫，緩衝區要實體位址連續、不會被搬走。C 程式的 `malloc` 給的是虛擬位址，實際散在一頁一頁(4 KB)的 DDR 上。只有 kernel 拿得到實體連續的記憶體，u-dma-buf 替 C 程式向 kernel 要。
    - 大小：Part 2 最多 16 KB，Part 4 約 63 KB。板子的 CMA 有 256 MB(`CONFIG_CMA_SIZE_MBYTES=256`)。
- 用法：
    - 載入：`sudo insmod u-dma-buf.ko udmabuf0=1048576`。
    - 實體位址：讀 `/sys/class/u-dma-buf/udmabuf0/phys_addr`，填給 DMA。
    - 讀資料：`open` 加 `mmap` `/dev/udmabuf0`。
- `open` 加 `O_SYNC`，這塊記憶體不經過 cache。
    - 理由：DMA 直接寫 DDR，不會更新 ARM 的 cache，不關掉可能讀到上一筆樣本的舊資料。
    - 代價：讀比較慢，一筆樣本只讀 16 KB，感覺不到。
- module 在 WSL 用板子那版 kernel 的原始碼編譯(GENX320 的 driver 搭好的環境)。
- 風險：u-dma-buf 說明列出測過的 kernel 沒有 5.15(板子是 5.15.36)。上板不能用的話，備案是自己寫一個小 module 做一樣的事。

### 9 C 程式跑一筆樣本的順序

- PS 程式用 C，WSL 交叉編譯、scp 到板子跑：GENX320 的 `evt_dump` 走過這套流程，板子上有沒有 Python 不確定。
- 程式開始時做一次：
    1. `mmap` `/dev/mem` 拿到 BRAM、GPIO、DMA，要 `sudo` 執行。
    2. `open`(加 `O_SYNC`)、`mmap` `/dev/udmabuf0`，讀 `phys_addr`。
    3. reset DMA 再啟動：清掉上一次執行留下的狀態，例如上次跑到一半被中斷。
- 某個情境失敗後，也 reset DMA 再啟動。
    - 理由：失敗時 DMA 可能停在錯誤狀態(PG021：出錯會自己停下，要 reset 才會再動)，或留著收到一半的資料。不 reset 的話後面的情境跟著錯，看不出真的錯了幾個。
    - 成功的情境後面不 reset：DMA 收完停在做完的狀態，下一個情境照步驟 5 寫位址、長度就會再收。成功的情境照原本的流程跑，才確認得了這個流程。
- 每筆樣本(例：$N = 2000$、$k = 125$)：

| 步驟 | 做什麼 | 寫的值 |
|---|---|---|
| 1 | GPIO：reset 播放器，放好 $N$、$k$ | `0x07D0_7D00` |
| 2 | 把 $N$ 筆事件寫進輸入 BRAM | 每筆分兩次寫，先低 32 位元、再高 32 位元 |
| 3 | 接收緩衝區的前 $N \times 8$ byte 填成全 1 | |
| 4 | GPIO：放開 reset | `0x07D0_7D01` |
| 5 | DMA：清掉上一筆的完成位元，寫緩衝區位址、大小 | 大小 1,048,576 |
| 6 | GPIO：開始 | `0x07D0_7D03` |
| 7 | 一直讀 DMA 的狀態，等完成位元變 1 | |
| 8 | 讀 DMA 的長度暫存器，比對(驗證段) | |

- 步驟 3：不填的話緩衝區留著上一筆樣本的資料，DMA 漏寫的那幾格可能剛好看起來是對的。用迴圈寫，不用 `memset`(u-dma-buf 說明提到 `O_SYNC` 時 `memset` 可能出錯，只看到摘要，沒看到原文)。
- 步驟 5 在步驟 6 前面：Part 2 反過來不會錯(DMA 沒準備好時播放器會等)，但 Part 5 網路的輸出不能等。
- 步驟 7 等 2 秒還沒完成就算失敗(一筆樣本最長 307 ms 送完)。失敗時印 DMA 的狀態暫存器跟 `send_done`，分得出是播放器沒送完還是 DMA 沒收完。DMA 狀態的錯誤位元也一起檢查。

## 實作規則

### 檔案

| 檔案 | 是什麼 |
|---|---|
| `SaltBoard/scripts/create_project.tcl` | 建 Vivado 專案到 `SaltBoard/project/`、建 block design、產生 wrapper、加頂層跟 `SaltNET` 的 `lib`、`conv`、`fc`、`net`、`board` 全部的 `.sv`(串通 PS-PL Part 5 接網路上板比對 改) |
| `SaltBoard/scripts/build_bitstream.tcl` | 合成、布局繞線、出 `.bit.bin`，寫時序、資源報告 |
| `SaltBoard/rtl/SaltBoardTop.sv` | 頂層 |
| `SaltBoard/software/transfer_test.c`、`Makefile` | PS 的 C 程式，WSL 用 `aarch64-linux-gnu-gcc` 交叉編譯。`transfer_test.c` 從目前版本拿掉，換成 `net_test.c`(串通 PS-PL Part 5 接網路上板比對 改) |
| `SaltBoard/app_bundle/salt-board.dts`、`shell.json` | 載入 PL 要的檔的原始碼 |
| `SaltBoard/app_bundle/load-salt-board.sh` | 板子上跑：`insmod` u-dma-buf、複製三個檔到 `/lib/firmware/xilinx/salt-board/`、`xmutil unloadapp`、`xmutil loadapp` |
| `SaltNET/scripts/board/gen_board_transfer_input.py` | 產生驗證段新加的兩組情境 |

- Tcl 只用 ASCII(Vivado 用系統編碼讀 Tcl)。
- 不進 git：`SaltBoard/project/`、`salt-board.dtbo`、`salt-board-<版本>.bit.bin`、`net_test` 執行檔(串通 PS-PL Part 5 接網路上板比對 改)、`u-dma-buf.ko`、`SaltBoard/software/cases/`，`.gitignore` 各寫一行註明怎麼產生。
    - `cases/` 是 `gen_board_transfer_input.py` 的輸出：新加的兩組情境，加上複製過來的 Part 1 情境檔，整個資料夾 scp 到板子。
- u-dma-buf 的原始碼 clone 在 WSL，不進 repo。用哪個 commit 寫在 `load-salt-board.sh` 檔頭。
- RTL 引用 `SaltNET` 的檔，不複製。

### block design(`salt_board`)

| IP | 設定 |
|---|---|
| `zynq_ultra_ps_e` | board preset `kv260_som`。開 `M_AXI_HPM0_FPD` 32 位元、`S_AXI_HPC0_FPD` 128 位元，其他 AXI 埠關掉。`pl_clk0` 125 MHz，開 `pl_resetn0`，不開中斷 |
| `proc_sys_reset` | 從 `pl_resetn0` 產生 Xilinx IP 用的 reset |
| AXI Interconnect | `M_AXI_HPM0_FPD` 分到 BRAM Controller、GPIO、DMA 的 `S_AXI_LITE`，裡面自動做 32、64 位元的寬度轉換 |
| SmartConnect | DMA 的 `M_AXI_S2MM` 接 `S_AXI_HPC0_FPD` |
| `axi_bram_ctrl` | AXI4，資料 64 位元，單埠，接 Block Memory Generator 的 A 埠 |
| `blk_mem_gen` | BRAM Controller 模式，雙埠 RAM，64 位元 × 2048，32 位元位址，輸出不加暫存器(讀出 1 拍)。B 埠設成對外的 port |
| `axi_gpio` | 雙通道。通道 1 全輸出 32 位元，通道 2 全輸入 3 位元(串通 PS-PL Part 5 接網路上板比對 改)，預設輸出 0 |
| `axi_dma` | 不開 Scatter/Gather，只開 S2MM，stream 128 位元、寫 DDR 那一端 128 位元(串通 PS-PL Part 5 接網路上板比對 改)，長度暫存器 26 位元，位址 32 位元。`M_AXI_S2MM` 接 `S_AXI_HPC0_FPD` |

- 位址：

| IP | 位址 | 大小 |
|---|---|---|
| 輸入 BRAM | `0xA000_0000` | 16 KB |
| GPIO | `0xA001_0000` | 64 KB |
| DMA | `0xA002_0000` | 64 KB |

- AXI Interconnect、SmartConnect、`proc_sys_reset` 由 Vivado 自動接線(`apply_bd_automation`)放，腳本不指定用哪一種。
    - 原本寫兩邊都用 SmartConnect。實作時自動接線在 `M_AXI_HPM0_FPD` 那邊放了 AXI Interconnect，功能一樣，8 ns 時序過，照自動接線的。
- 對外的 port：`pl_clk0`、GPIO 通道 1 的輸出、通道 2 的輸入、Block Memory Generator 的 B 埠、DMA 的 `S_AXIS_S2MM`。
- B 埠對外的 port 要指定 64 位元、16 KB(`MEM_WIDTH`、`MEM_SIZE`)。
    - 原本沒指定。第一次建出來 B 埠是 Vivado 預設的 32 位元、8 KB：A 埠從 BRAM Controller 知道要 64 位元，B 埠接到外面，Vivado 不知道會接什麼。這樣播放器只讀得到每筆事件的低 32 位元。
    - `create_project.tcl` 建完把兩埠的設定寫到 `project/bram_portb.txt`，確認兩埠都是 64 位元、16 KB、讀出 1 拍。
- B 埠的位址單位是 byte(IP 回報 `BYTE_ADDRESS`)，頂層把播放器的位址補 3 個 0(第 4 條)。
- 時脈約束由 PS 的 IP 產生，不另寫 XDC。

### 頂層 `SaltBoardTop` 的接線

- 這一節整個換成 block design 接串接模組 `BoardChain`，見串通 PS-PL Part 5 接網路上板比對 實作規則的 `SaltBoardTop`。TKEEP 改成 16 個 1，DMA 的 stream 對外 port 改名 `result_axis`。下面是這個 Part 的接法。(串通 PS-PL Part 5 接網路上板比對 改)
- `EventPlayer`：`ADDR_WIDTH = 11`、`READ_LATENCY = 1`，`clk` 接 `pl_clk0`。

| `EventPlayer` 的 port | 接到 |
|---|---|
| `rst_n` | GPIO 通道 1 位元 0 |
| `start` | GPIO 通道 1 位元 1 |
| `cycles_per_us` | GPIO 通道 1 位元 15~8 |
| `event_count` | GPIO 通道 1 位元 26~16 |
| `send_done` | GPIO 通道 2 位元 0 |
| `bram_enable` | B 埠 enable |
| `bram_addr` | B 埠位址：`{21'b0, bram_addr, 3'b000}` |
| `bram_word` | B 埠讀出的資料 |
| `out_valid` | `S_AXIS_S2MM` 的 TVALID |
| `out_ready` | `S_AXIS_S2MM` 的 TREADY |
| `out_event` | `S_AXIS_S2MM` 的 TDATA |
| `out_last` | `S_AXIS_S2MM` 的 TLAST |

- B 埠寫入關掉：write enable、寫入資料、reset 接 0。B 埠時脈接 `pl_clk0`。
- `S_AXIS_S2MM` 的 TKEEP 接 8 個 1：每一筆 8 byte 都有效。
- GPIO 通道 1 沒用到的位元(7~2、31~27)不接。

### C 程式 `transfer_test`

- `transfer_test` 從目前版本拿掉，換成 `net_test`(串通 PS-PL Part 5 接網路上板比對 第 8 項)。位址、暫存器、跑一筆樣本的步驟照下面，`net_test` 只改步驟 3、8。下面是這個 Part 的程式。(串通 PS-PL Part 5 接網路上板比對 改)
- 用法：`sudo ./transfer_test [--inject <方式>] <情境清單檔>`。情境清單一行一個情境檔，跟 C 程式放同一個資料夾。
- 暫存器(相對各 IP 的位址)：

| IP | 位置 | 暫存器 | 用到的位元 |
|---|---|---|---|
| GPIO | `0x00` | 通道 1 資料 | 第 5 條的排法 |
| GPIO | `0x08` | 通道 2 資料 | 位元 0 `send_done` |
| DMA | `0x30` | `S2MM_DMACR` | 位元 0 RS(1 是跑)、位元 2 Reset |
| DMA | `0x34` | `S2MM_DMASR` | 位元 0 Halted、位元 4~6 錯誤、位元 12 IOC_Irq(寫 1 清掉) |
| DMA | `0x48` | `S2MM_DA` | 緩衝區的實體位址 |
| DMA | `0x58` | `S2MM_LENGTH` | 寫：緩衝區大小。收完讀：實際收到幾 byte |

- 出處：GPIO 是 PG144，DMA 是 PG021 的 Direct Register Mode。
- 順序照第 9 條。
- 每個情境印一行，開頭是情境檔名，接 `PASS` 或 `FAIL`。最後印 `ALL PASS` 或 `FAIL`，有 FAIL 時程式回傳非 0。
- `--inject` 的方式見驗證段的反向測試。

## 驗證

### 上板前

- block design 通過 `validate_bd_design`。
- 布局繞線後 8 ns 的餘裕 $\ge 0$。餘裕、資源寫 Record。

### 測試資料

- 收回來的應該跟寫進去的相同，輸入本身就是答案，不另外產生答案檔。
- 情境：

| 情境 | 來源 | 在防什麼 |
|---|---|---|
| `example_k2`、`same_time_k3`、`gaps_k255` | 串通 PS-PL Part 1 播放器 | 同一 µs 好幾筆、間隔很長 |
| `single_k255` | 同上 | $N = 1$，第一筆就帶 TLAST，DMA 只收 8 byte |
| `large_time_k1` | 同上 | 時間的高位元有值 |
| `nmnist_k125`、`nmnist_k1` | 同上 | 第 0 筆真實樣本。$k = 1$ 時一筆接一筆送，DMA 最忙 |
| N-MNIST 第 1~9 筆，$k = 125$ | 新加 | 湊滿 10 筆，串通 PS-PL Part 5 接網路上板比對 用同一批 |
| $N = 2047$，64 位元全隨機，$k = 1$ | 新加 | 見下面 |

- $N = 2047$ 那組：
    - 輸入 BRAM 用到最後一格。
    - GPIO 裡 $N$ 的 11 個位元全是 1。$N = 2000$(`0x7D0`)有 5 個位元是 0，那幾條線接錯看不出來。
    - 64 位元每一位都有 0 有 1。Part 1 的手寫情境只有位元 63~57 隨機，N-MNIST 的 $x$、$y$ 只到 33，很多位元一直是 0。
    - 怎麼取：位元 63~34 隨機。時間取 $[2^{33} - 3000,\ 2^{33} + 3000)$ 裡的隨機值排序。跨過 $2^{33}$，時間的 34 個位元都有 0 有 1，整段只有 6000 µs($k = 1$ 時 6000 拍)。時間全隨機的話一筆樣本要播 $2^{34}$ µs。
- 檔案格式照 Part 1(`cycles_per_us`、`count`、`event` 一行一個)，C 程式用 `fscanf` 讀。Part 1 的 7 個檔直接用，上板跟模擬讀同一份。
- 新加的兩組由 `gen_board_transfer_input.py` 產生：
    - 重用 Part 1 的 `gen_event_player_mem.py` 組事件字、讀 N-MNIST 原始檔的函式。讀 N-MNIST 的函式改成可以取第 $i$ 筆，預設第 0 筆，Part 1 的結果不變。
    - 第 1~9 筆寫檔前照 Part 1 的做法，確認換成 ms 後跟訓練端 `load_split` 讀出來的相同。
- 理由：訓練端讀 N-MNIST 原始檔時直接換成 ms，沒有存出 µs 的事件檔，所以要經 Python 轉一次。
    - 比過的做法：C 程式直接讀 N-MNIST 原始檔。挑哪個檔要照訓練端 numpy 的亂數，C 算不出一樣的順序，也沒辦法跟訓練端讀到的比對，手寫情境沒有原始檔。

### 判斷通過

- 一個情境要全部成立才算通過：

| 檢查 | 錯了代表什麼 |
|---|---|
| 2 秒內 DMA 完成，沒有錯誤位元 | 播放器沒送完，或 DMA 沒收完 |
| DMA 讀回的長度 $= N \times 8$ | 少收或多收，例如 TLAST 位置錯、$N$ 的 GPIO 線接錯 |
| 收到的第 $i$ 筆 $=$ 寫進去的第 $i$ 筆，$i = 0 \sim N-1$ | 資料線、位址接錯，或 BRAM 讀出延遲對不上 |
| `send_done` 是 1 | 播放器自己覺得沒送完 |

- 全部情境都通過才算整體通過。
- 第三列順便驗證 Part 1 留下的「播放器接實際的 Block Memory Generator」：讀出延遲設錯的話，收到的會是錯位的資料。
- 不通過時：
    - 印從第幾筆開始不同、那一筆的預期值跟實際值，不只印錯幾筆。
    - 那一筆也從 A 埠把輸入 BRAM 那一格讀回來印：跟預期不同，是 PS 寫進 BRAM 就錯了。跟預期相同，是錯在播放器讀出之後(讀 B 埠、送出、DMA 寫 DDR)。
    - 收到的整塊存成檔，需要時 scp 回 PC。

### 反向測試

- 確認 C 程式真的抓得到錯。用 `--inject` 選項，不改程式碼：

| `--inject` | 改壞什麼 | 預期 |
|---|---|---|
| `flip` | 比對前把預期值的某一筆改掉一個位元 | 那一筆 FAIL，印出位置 |
| `count` | GPIO 的 $N$ 寫成 $N - 1$ | $N \ge 2$ 的情境長度 FAIL。$N = 1$ 的照常跑、PASS：$N - 1 = 0$ 不合播放器的前提 $N \ge 1$，行為沒有定義 |
| `nodma` | 不給 DMA 緩衝區(跳過第 9 條步驟 5 的寫位址、大小) | 2 秒逾時 FAIL。`send_done` 印出來參考，不一定是 0：DMA 沒給長度時會先收下幾筆暫存在自己裡面，上板看到 $N = 1$、$N = 3$ 的情境 `send_done` 是 1 |

### 不另外寫 testbench

- 這個 Part 自己寫的 RTL 只有頂層的接線，播放器在 Part 1 驗過，其他都是 Xilinx 的 IP。
- 要模擬 PS、DMA 寫 DDR，得另外搭 Xilinx 的模擬模型，工很大，換來的只是檢查接線。
- 接線錯了，上面的情境會抓到，尤其是 $N = 2047$ 全隨機那組。
