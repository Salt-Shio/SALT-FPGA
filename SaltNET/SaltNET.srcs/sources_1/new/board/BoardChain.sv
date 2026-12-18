`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: BoardChain
// Description:
//   上板測試用的串接模組(串通 PS-PL Part 5 接網路上板比對 spec 第 4-1 項):
//   播放器 EventPlayer → µs 換 ms MicrosecondToMillisecond → 網路 SaltConvFCNet → 結果送出 ResultSender。
//   SaltBoardTop 只接 block design 跟這個模組,整串模擬直接測這個模組,模擬跟上板是同一份接線。
//   事件字照 EvtDecoder 的排法:位元 56~46 x、45~35 y、34 極性、33~0 t(µs);x、y 接網路輸入的低位元(spec 第 1 項),
//   極性就是 channel。last 放進 µs 換 ms 的 payload,跟著那筆事件往後推。
//   判斷跑完(spec 第 2 項):網路收下帶 last 的那筆時 last_accepted 設 1,sample_done = last_accepted && 網路 idle。
//   rst_n 是每筆樣本的 reset,播放器、µs 換 ms、網路、ResultSender、last_accepted 共用。
//   網路的 parameter 原樣往下傳,預設跟 SaltConvFCNet 相同。
//
//   檔案照一筆事件的流程由上往下排:
//     0 倒著接的線:下游的 ready 接回上游(後面的段才設定,前面的段就要用)
//     1 播放器
//     2 事件字拆欄位、µs 換 ms
//     3 網路
//     4 判斷跑完
//     5 結果送出
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   例外只有第 0 段:上游的 out_ready 是下游的 in_ready,只把宣告放最前面,設定留在例化下游的那段。
//////////////////////////////////////////////////////////////////////////////////

module BoardChain #(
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
	parameter integer READ_LATENCY        = 2,    // 網路的 R
	parameter integer COMPUTE_LATENCY     = 2,
	parameter bit     OVERLAP             = 1,
	parameter bit     STALE_CLEAR         = 0,
	parameter integer SCAN_CELLS_PER_TICK = 1,

	// 播放器、µs 換 ms、結果送出
	parameter integer ADDR_WIDTH           = 11,    // 輸入 BRAM 的位址位寬;N 最多 2^ADDR_WIDTH - 1
	parameter integer PLAYER_READ_LATENCY  = 1,     // 輸入 BRAM 讀出幾拍,給播放器的 READ_LATENCY
	parameter integer PRODUCT_STAGES       = 3,     // µs 換 ms 乘法後幾級
	parameter integer RESULT_FIFO_DEPTH    = 512,
	parameter bit     RESULT_FIFO_USE_BRAM = 1,

	localparam integer EVENT_WIDTH         = 64,    // 事件字,EvtDecoder 的 M_AXIS_TDATA
	localparam integer RESULT_WORD_WIDTH   = 128,   // ResultSender 的字
	// 網路輸入的位寬:跟 SaltConvFCNet 同一套公式
	localparam integer IN_X_WIDTH          = (IN_COLS > 1) ? $clog2(IN_COLS) : 1,
	localparam integer IN_Y_WIDTH          = (IN_ROWS > 1) ? $clog2(IN_ROWS) : 1,
	localparam integer IN_CHANNEL_WIDTH    = (IN_CHANNELS > 1) ? $clog2(IN_CHANNELS) : 1,
	localparam integer FC_MEMBRANE_WIDTH   = FC_MEMBRANE_INT_WIDTH + MEMBRANE_FRAC_WIDTH
)(
	input  logic clk,
	input  logic rst_n,   // active-low,非同步觸發、同步釋放;每筆樣本的 reset

	// 播放器的控制(PS 經 GPIO 給)
	input  logic                        start,           // 0 → 1 那拍開始
	input  logic [ADDR_WIDTH-1:0]       event_count,     // N
	input  logic [7:0]                  cycles_per_us,   // k

	// 輸入 BRAM 的讀埠
	output logic                        bram_enable,
	output logic [ADDR_WIDTH-1:0]       bram_addr,       // 第幾格,以字為單位
	input  logic [EVENT_WIDTH-1:0]      bram_word,       // bram_enable 那拍的 PLAYER_READ_LATENCY 拍後有效

	// 送給 DMA 的 S_AXIS_S2MM
	output logic                        out_valid,
	input  logic                        out_ready,
	output logic [RESULT_WORD_WIDTH-1:0] out_data,
	output logic                        out_last,

	// 狀態(GPIO 通道 2,spec 第 5 項)
	output logic                        send_done,       // 播放器送完 N 筆
	output logic                        last_accepted,   // 帶 last 的那筆被網路收下了
	output logic                        idle             // 網路空了
);

	// 事件字的欄位(EvtDecoder 的排法)
	localparam integer X_LSB          = 46;
	localparam integer Y_LSB          = 35;
	localparam integer POLARITY_BIT   = 34;
	localparam integer COORD_WIDTH    = 11;
	localparam integer TIME_US_WIDTH  = 34;
	// µs 換 ms 的 payload:{last, 極性, y, x}
	localparam integer PAYLOAD_WIDTH  = 1 + IN_CHANNEL_WIDTH + IN_Y_WIDTH + IN_X_WIDTH;

	initial begin
		if (IN_CHANNELS != 2) begin
			$fatal(1, "BoardChain: IN_CHANNELS=%0d, the event word has a 1-bit polarity (2 channels)", IN_CHANNELS);
		end
		if (IN_X_WIDTH > COORD_WIDTH || IN_Y_WIDTH > COORD_WIDTH) begin
			$fatal(1, "BoardChain: IN_COLS=%0d IN_ROWS=%0d, the event word has %0d-bit coordinates",
			       IN_COLS, IN_ROWS, COORD_WIDTH);
		end
	end

	// ===============================================================
	// 0 倒著接的線:第 2、3 段設定
	// ===============================================================
	logic converter_in_ready;   // µs 換 ms 收得下:播放器的 out_ready
	logic net_in_ready;         // 網路收得下:µs 換 ms 的 out_ready

	// ===============================================================
	// 1 播放器
	// ===============================================================
	logic                   player_out_valid;
	logic [EVENT_WIDTH-1:0] player_out_event;
	logic                   player_out_last;   // 這一筆是第 N 筆

	EventPlayer #(
		.ADDR_WIDTH  (ADDR_WIDTH),
		.READ_LATENCY(PLAYER_READ_LATENCY)
	) player (
		.clk          (clk),
		.rst_n        (rst_n),
		.start        (start),
		.event_count  (event_count),
		.cycles_per_us(cycles_per_us),
		.send_done    (send_done),
		.bram_enable  (bram_enable),
		.bram_addr    (bram_addr),
		.bram_word    (bram_word),
		.out_valid    (player_out_valid),
		.out_ready    (converter_in_ready),
		.out_event    (player_out_event),
		.out_last     (player_out_last)
	);

	// ===============================================================
	// 2 事件字拆欄位、µs 換 ms
	// ===============================================================
	// x、y 只接網路輸入的低位元:上層保證座標在網路的輸入範圍內(spec 第 1 項)
	logic [PAYLOAD_WIDTH-1:0] converter_in_payload;
	logic [TIME_US_WIDTH-1:0] converter_in_time_us;

	assign converter_in_payload = {player_out_last,
	                               IN_CHANNEL_WIDTH'(player_out_event[POLARITY_BIT]),
	                               player_out_event[Y_LSB +: IN_Y_WIDTH],
	                               player_out_event[X_LSB +: IN_X_WIDTH]};
	assign converter_in_time_us = player_out_event[TIME_US_WIDTH-1:0];

	logic                     net_in_valid;
	logic [TIME_WIDTH-1:0]    net_in_time;
	logic [PAYLOAD_WIDTH-1:0] converter_out_payload;

	MicrosecondToMillisecond #(
		.TIME_WIDTH    (TIME_WIDTH),
		.PAYLOAD_WIDTH (PAYLOAD_WIDTH),
		.PRODUCT_STAGES(PRODUCT_STAGES)
	) converter (
		.clk        (clk),
		.rst_n      (rst_n),
		.in_valid   (player_out_valid),
		.in_ready   (converter_in_ready),
		.in_time_us (converter_in_time_us),
		.in_payload (converter_in_payload),
		.out_valid  (net_in_valid),
		.out_ready  (net_in_ready),
		.out_time   (net_in_time),
		.out_payload(converter_out_payload)
	);

	// 網路的輸入,testbench 的比對 1 照這幾個名字讀
	logic [IN_X_WIDTH-1:0]       net_in_x;
	logic [IN_Y_WIDTH-1:0]       net_in_y;
	logic [IN_CHANNEL_WIDTH-1:0] net_in_channel;
	logic                        net_in_last;

	assign {net_in_last, net_in_channel, net_in_y, net_in_x} = converter_out_payload;

	// ===============================================================
	// 3 網路
	// ===============================================================
	logic [FC_OUT_NEURONS*FC_MEMBRANE_WIDTH-1:0] net_membranes;
	logic                                        net_update_done;
	logic [TIME_WIDTH-1:0]                       net_update_time;
	logic                                        net_idle;

	SaltConvFCNet #(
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
		.SCAN_CELLS_PER_TICK     (SCAN_CELLS_PER_TICK)
	) net (
		.clk        (clk),
		.rst_n      (rst_n),
		.in_valid   (net_in_valid),
		.in_ready   (net_in_ready),
		.in_x       (net_in_x),
		.in_y       (net_in_y),
		.in_channel (net_in_channel),
		.in_time    (net_in_time),
		.membranes  (net_membranes),
		.update_done(net_update_done),
		.update_time(net_update_time),
		.idle       (net_idle)
	);

	assign idle = net_idle;

	// ===============================================================
	// 4 判斷跑完
	// ===============================================================
	// 帶 last 的那筆被網路收下之後一直是 1,到下一次 reset。不用播放器的 send_done:
	// 那時最後一筆還在 µs 換 ms 裡,網路是空的(spec 第 2 項)
	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			last_accepted <= 1'b0;
		end else if (net_in_valid && net_in_ready && net_in_last) begin
			last_accepted <= 1'b1;
		end
	end

	// 最後一筆進了網路,而且網路空了:不會再有更新
	logic sample_done;

	assign sample_done = last_accepted && net_idle;

	// ===============================================================
	// 5 結果送出
	// ===============================================================
	ResultSender #(
		.OUT_NEURONS   (FC_OUT_NEURONS),
		.MEMBRANE_WIDTH(FC_MEMBRANE_WIDTH),
		.TIME_WIDTH    (TIME_WIDTH),
		.FIFO_DEPTH    (RESULT_FIFO_DEPTH),
		.FIFO_USE_BRAM (RESULT_FIFO_USE_BRAM)
	) sender (
		.clk        (clk),
		.rst_n      (rst_n),
		.update_done(net_update_done),
		.membranes  (net_membranes),
		.update_time(net_update_time),
		.sample_done(sample_done),
		.out_valid  (out_valid),
		.out_ready  (out_ready),
		.out_data   (out_data),
		.out_last   (out_last)
	);

endmodule
