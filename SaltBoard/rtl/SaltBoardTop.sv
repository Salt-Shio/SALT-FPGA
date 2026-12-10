`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: SaltBoardTop
// Description:
//   上板專案 SaltBoard 的頂層(串通 PS-PL Part 2 傳輸上板 spec):例化 block design salt_board
//   (PS、GPIO、輸入 BRAM、DMA)跟播放器 EventPlayer,把兩邊接起來。
//   PS 經 GPIO 給 reset、開始、N、k,播放器從輸入 BRAM 的 B 埠讀事件、照時間送出,
//   送出的事件直接進 DMA 的 S_AXIS_S2MM 寫回 DDR。
//
//   檔案照一筆事件的流程由上往下排:
//     0 倒著接的線:播放器的輸出接回 block design(第 3 段才設定,第 1 段就要用)
//     1 block design:時脈、GPIO、BRAM B 埠、DMA 的 stream
//     2 GPIO 的欄位(spec 第 5 條的位元排法)
//     3 播放器
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   例外只有第 0 段:block design 跟播放器的輸出互為對方的輸入,播放器送給 block design 的線
//   只把宣告放最前面,設定留在第 3 段。
//////////////////////////////////////////////////////////////////////////////////

module SaltBoardTop;

	localparam integer ADDR_WIDTH   = 11;   // 輸入 BRAM 2048 格
	localparam integer READ_LATENCY = 1;    // Block Memory Generator 輸出不加暫存器
	localparam integer EVENT_WIDTH  = 64;
	localparam integer WORD_BYTES_LOG2 = 3; // 一格 8 byte,B 埠位址以 byte 算

	// ===============================================================
	// 0 倒著接的線:第 3 段設定
	// ===============================================================
	logic [31:0]             player_bram_addr;   // 第幾格 × 8
	logic                    player_bram_en;
	logic [EVENT_WIDTH-1:0]  player_axis_tdata;
	logic                    player_axis_tvalid;
	logic                    player_axis_tlast;
	logic [0:0]              gpio_in;            // GPIO 通道 2,PL 給 PS 讀

	// ===============================================================
	// 1 block design
	// ===============================================================
	logic                    clk;              // pl_clk0
	logic [31:0]             gpio_out;         // GPIO 通道 1,PS 寫給 PL
	logic [EVENT_WIDTH-1:0]  player_bram_dout;
	logic                    player_axis_tready;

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
		// 每筆 8 byte 都有效
		.player_axis_tdata (player_axis_tdata),
		.player_axis_tkeep ('1),
		.player_axis_tlast (player_axis_tlast),
		.player_axis_tvalid(player_axis_tvalid),
		.player_axis_tready(player_axis_tready)
	);

	// ===============================================================
	// 2 GPIO 的欄位
	// ===============================================================
	logic                  player_rst_n;    // 位元 0:0 是 reset
	logic                  player_start;    // 位元 1
	logic [7:0]            cycles_per_us;   // 位元 15~8:k
	logic [ADDR_WIDTH-1:0] event_count;     // 位元 26~16:N

	assign player_rst_n  = gpio_out[0];
	assign player_start  = gpio_out[1];
	assign cycles_per_us = gpio_out[15:8];
	assign event_count   = gpio_out[26:16];

	// ===============================================================
	// 3 播放器
	// ===============================================================
	logic                  send_done;
	logic [ADDR_WIDTH-1:0] bram_word_index;   // 第幾格

	EventPlayer #(
		.ADDR_WIDTH  (ADDR_WIDTH),
		.READ_LATENCY(READ_LATENCY)
	) player (
		.clk          (clk),
		.rst_n        (player_rst_n),
		.start        (player_start),
		.event_count  (event_count),
		.cycles_per_us(cycles_per_us),
		.send_done    (send_done),
		.bram_enable  (player_bram_en),
		.bram_addr    (bram_word_index),
		.bram_word    (player_bram_dout),
		.out_valid    (player_axis_tvalid),
		.out_ready    (player_axis_tready),
		.out_event    (player_axis_tdata),
		.out_last     (player_axis_tlast)
	);

	// 第幾格 × 8 = byte 位址
	assign player_bram_addr = {{(32 - ADDR_WIDTH - WORD_BYTES_LOG2){1'b0}}, bram_word_index, {WORD_BYTES_LOG2{1'b0}}};
	assign gpio_in[0]       = send_done;

endmodule
