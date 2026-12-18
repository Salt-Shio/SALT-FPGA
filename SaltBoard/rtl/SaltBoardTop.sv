`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: SaltBoardTop
// Description:
//   上板專案 SaltBoard 的頂層(串通 PS-PL Part 5 接網路上板比對 spec):例化 block design salt_board
//   (PS、GPIO、輸入 BRAM、DMA)跟串接模組 BoardChain(播放器 → µs 換 ms → 網路 → ResultSender),把兩邊接起來。
//   PS 經 GPIO 給 reset、開始、N、k,播放器從輸入 BRAM 的 B 埠讀事件,網路的結果經 ResultSender 進 DMA 的
//   S_AXIS_S2MM 寫進 DDR;播放器送完、最後一筆進網路、網路空了這三個狀態接 GPIO 通道 2 給 PS 讀。
//   網路的 parameter 由建置腳本用 generic 帶入(SaltBoard/scripts/build_bitstream.tcl,繞回、飽和兩版),
//   原樣傳給 BoardChain;預設跟 SaltConvFCNet 相同。
//
//   檔案照一筆事件的流程由上往下排:
//     0 倒著接的線:BoardChain 的輸出接回 block design(第 3 段才設定,第 1 段就要用)
//     1 block design:時脈、GPIO、BRAM B 埠、DMA 的 stream
//     2 GPIO 的欄位(串通 PS-PL Part 2 傳輸上板 spec 第 5 條的位元排法)
//     3 BoardChain
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   例外只有第 0 段:block design 跟 BoardChain 的輸出互為對方的輸入,BoardChain 送給 block design 的線
//   只把宣告放最前面,設定留在第 3 段。
//////////////////////////////////////////////////////////////////////////////////

module SaltBoardTop #(
	// SaltConvFCNet 的 parameter,意思見 SaltConvFCNet
	parameter integer IN_CHANNELS = 2,
	parameter integer IN_ROWS     = 34,
	parameter integer IN_COLS     = 34,

	parameter integer CONV1_OUT_CHANNELS       = 8,
	parameter integer CONV1_KERNEL_SIZE        = 3,
	parameter integer CONV1_STRIDE             = 2,
	parameter integer CONV1_PADDING            = 1,
	parameter integer CONV1_MEMBRANE_INT_WIDTH = 9,
	parameter integer CONV1_DECAY_TABLE_DEPTH  = 75,
	parameter integer CONV1_FIFO_DEPTH         = 16,
	parameter CONV1_WEIGHT_FILE    = "conv1_weight.mem",
	parameter CONV1_THRESHOLD_FILE = "conv1_threshold.mem",
	parameter CONV1_DECAY_FILE     = "conv1_decay.mem",

	parameter integer CONV2_OUT_CHANNELS       = 16,
	parameter integer CONV2_KERNEL_SIZE        = 3,
	parameter integer CONV2_STRIDE             = 2,
	parameter integer CONV2_PADDING            = 1,
	parameter integer CONV2_MEMBRANE_INT_WIDTH = 11,
	parameter integer CONV2_DECAY_TABLE_DEPTH  = 75,
	parameter integer CONV2_FIFO_DEPTH         = 16,
	parameter CONV2_WEIGHT_FILE    = "conv2_weight.mem",
	parameter CONV2_THRESHOLD_FILE = "conv2_threshold.mem",
	parameter CONV2_DECAY_FILE     = "conv2_decay.mem",

	parameter integer FC_OUT_NEURONS        = 10,
	parameter integer FC_NEURONS_PER_ROW    = 4,
	parameter integer FC_MEMBRANE_INT_WIDTH = 11,
	parameter integer FC_DECAY_TABLE_DEPTH  = 75,
	parameter integer FC_FIFO_DEPTH         = 16,
	parameter FC_WEIGHT_FILE = "out_weight.mem",
	parameter FC_DECAY_FILE  = "out_decay.mem",

	parameter integer TIME_WIDTH          = 16,
	parameter integer WEIGHT_WIDTH        = 7,
	parameter integer MEMBRANE_FRAC_WIDTH = 0,
	parameter integer DECAY_FRAC_WIDTH    = 6,
	parameter bit     ROUND               = 1,
	parameter bit     SATURATE            = 1,
	parameter integer READ_LATENCY        = 2,
	parameter integer COMPUTE_LATENCY     = 2,
	parameter bit     OVERLAP             = 1,
	parameter bit     STALE_CLEAR         = 0,
	parameter integer SCAN_CELLS_PER_TICK = 1
);

	localparam integer ADDR_WIDTH          = 11;    // 輸入 BRAM 2048 格
	localparam integer PLAYER_READ_LATENCY = 1;     // Block Memory Generator 輸出不加暫存器
	localparam integer EVENT_WIDTH         = 64;
	localparam integer WORD_BYTES_LOG2     = 3;     // 一格 8 byte,B 埠位址以 byte 算
	localparam integer RESULT_WORD_WIDTH   = 128;   // ResultSender 的字,DMA 的 stream
	localparam integer GPIO_IN_WIDTH       = 3;     // GPIO 通道 2:send_done、last_accepted、idle

	// ===============================================================
	// 0 倒著接的線:第 3 段設定
	// ===============================================================
	logic [31:0]                  player_bram_addr;   // 第幾格 × 8
	logic                         player_bram_en;
	logic [RESULT_WORD_WIDTH-1:0] result_axis_tdata;
	logic                         result_axis_tvalid;
	logic                         result_axis_tlast;
	logic [GPIO_IN_WIDTH-1:0]     gpio_in;            // GPIO 通道 2,PL 給 PS 讀

	// ===============================================================
	// 1 block design
	// ===============================================================
	logic                   clk;              // pl_clk0
	logic [31:0]            gpio_out;         // GPIO 通道 1,PS 寫給 PL
	logic [EVENT_WIDTH-1:0] player_bram_dout;
	logic                   result_axis_tready;

	salt_board_wrapper block_design (
		.clk               (clk),
		.gpio_out          (gpio_out),
		.gpio_in           (gpio_in),
		// B 埠只讀:寫入關掉
		.player_bram_clk   (clk),
		.player_bram_rst   (1'b0),
		.player_bram_en    (player_bram_en),
		.player_bram_we    ('0),
		.player_bram_addr  (player_bram_addr),
		.player_bram_din   ('0),
		.player_bram_dout  (player_bram_dout),
		// 每個字 16 byte 都有效
		.result_axis_tdata (result_axis_tdata),
		.result_axis_tkeep ('1),
		.result_axis_tlast (result_axis_tlast),
		.result_axis_tvalid(result_axis_tvalid),
		.result_axis_tready(result_axis_tready)
	);

	// ===============================================================
	// 2 GPIO 的欄位
	// ===============================================================
	logic                  sample_rst_n;    // 位元 0:0 是 reset,每筆樣本一次
	logic                  player_start;    // 位元 1
	logic [7:0]            cycles_per_us;   // 位元 15~8:k
	logic [ADDR_WIDTH-1:0] event_count;     // 位元 26~16:N

	assign sample_rst_n  = gpio_out[0];
	assign player_start  = gpio_out[1];
	assign cycles_per_us = gpio_out[15:8];
	assign event_count   = gpio_out[26:16];

	// ===============================================================
	// 3 BoardChain
	// ===============================================================
	logic                  send_done;
	logic                  last_accepted;
	logic                  net_idle;
	logic [ADDR_WIDTH-1:0] bram_word_index;   // 第幾格

	BoardChain #(
		.IN_CHANNELS             (IN_CHANNELS),
		.IN_ROWS                 (IN_ROWS),
		.IN_COLS                 (IN_COLS),
		.CONV1_OUT_CHANNELS      (CONV1_OUT_CHANNELS),
		.CONV1_KERNEL_SIZE       (CONV1_KERNEL_SIZE),
		.CONV1_STRIDE            (CONV1_STRIDE),
		.CONV1_PADDING           (CONV1_PADDING),
		.CONV1_MEMBRANE_INT_WIDTH(CONV1_MEMBRANE_INT_WIDTH),
		.CONV1_DECAY_TABLE_DEPTH (CONV1_DECAY_TABLE_DEPTH),
		.CONV1_FIFO_DEPTH        (CONV1_FIFO_DEPTH),
		.CONV1_WEIGHT_FILE       (CONV1_WEIGHT_FILE),
		.CONV1_THRESHOLD_FILE    (CONV1_THRESHOLD_FILE),
		.CONV1_DECAY_FILE        (CONV1_DECAY_FILE),
		.CONV2_OUT_CHANNELS      (CONV2_OUT_CHANNELS),
		.CONV2_KERNEL_SIZE       (CONV2_KERNEL_SIZE),
		.CONV2_STRIDE            (CONV2_STRIDE),
		.CONV2_PADDING           (CONV2_PADDING),
		.CONV2_MEMBRANE_INT_WIDTH(CONV2_MEMBRANE_INT_WIDTH),
		.CONV2_DECAY_TABLE_DEPTH (CONV2_DECAY_TABLE_DEPTH),
		.CONV2_FIFO_DEPTH        (CONV2_FIFO_DEPTH),
		.CONV2_WEIGHT_FILE       (CONV2_WEIGHT_FILE),
		.CONV2_THRESHOLD_FILE    (CONV2_THRESHOLD_FILE),
		.CONV2_DECAY_FILE        (CONV2_DECAY_FILE),
		.FC_OUT_NEURONS          (FC_OUT_NEURONS),
		.FC_NEURONS_PER_ROW      (FC_NEURONS_PER_ROW),
		.FC_MEMBRANE_INT_WIDTH   (FC_MEMBRANE_INT_WIDTH),
		.FC_DECAY_TABLE_DEPTH    (FC_DECAY_TABLE_DEPTH),
		.FC_FIFO_DEPTH           (FC_FIFO_DEPTH),
		.FC_WEIGHT_FILE          (FC_WEIGHT_FILE),
		.FC_DECAY_FILE           (FC_DECAY_FILE),
		.TIME_WIDTH              (TIME_WIDTH),
		.WEIGHT_WIDTH            (WEIGHT_WIDTH),
		.MEMBRANE_FRAC_WIDTH     (MEMBRANE_FRAC_WIDTH),
		.DECAY_FRAC_WIDTH        (DECAY_FRAC_WIDTH),
		.ROUND                   (ROUND),
		.SATURATE                (SATURATE),
		.READ_LATENCY            (READ_LATENCY),
		.COMPUTE_LATENCY         (COMPUTE_LATENCY),
		.OVERLAP                 (OVERLAP),
		.STALE_CLEAR             (STALE_CLEAR),
		.SCAN_CELLS_PER_TICK     (SCAN_CELLS_PER_TICK),
		.ADDR_WIDTH              (ADDR_WIDTH),
		.PLAYER_READ_LATENCY     (PLAYER_READ_LATENCY)
	) chain (
		.clk          (clk),
		.rst_n        (sample_rst_n),
		.start        (player_start),
		.event_count  (event_count),
		.cycles_per_us(cycles_per_us),
		.bram_enable  (player_bram_en),
		.bram_addr    (bram_word_index),
		.bram_word    (player_bram_dout),
		.out_valid    (result_axis_tvalid),
		.out_ready    (result_axis_tready),
		.out_data     (result_axis_tdata),
		.out_last     (result_axis_tlast),
		.send_done    (send_done),
		.last_accepted(last_accepted),
		.idle         (net_idle)
	);

	// 第幾格 × 8 = byte 位址
	assign player_bram_addr = {{(32 - ADDR_WIDTH - WORD_BYTES_LOG2){1'b0}}, bram_word_index, {WORD_BYTES_LOG2{1'b0}}};
	assign gpio_in          = {net_idle, last_accepted, send_done};

endmodule
