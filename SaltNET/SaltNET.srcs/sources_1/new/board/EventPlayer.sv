`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: EventPlayer
// Description:
//   上板測試用:從輸入 BRAM 讀出一筆樣本的 N 個事件,照事件帶的 µs 時間送出,代替 EvtDecoder
//   (串通 PS-PL Part 1 播放器 spec)。
//   事件字 64 位元,照 EvtDecoder 的排法,時間 t 在位元 33~0(µs);整個字原樣送出,不拆欄位。
//   start 從 0 變 1 的那拍(第 s 拍)開始。第 i 筆在 u >= t_i - t_0 時送出:u 是開始後經過的 µs,
//   拍數計數器每 k 拍讓 u 加 1,所以第 i 筆最早在第 s + (t_i - t_0)*k 拍送,不用乘法。
//   讀一筆、送一筆:第 i-1 筆被收下的下一拍才讀第 i 筆,所以第 i 筆最早在
//     max(p_(i-1) + READ_LATENCY + 2, s + (t_i - t_0)*k) 拍拉 out_valid(p_(i-1) 是第 i-1 筆被收下那拍,p_(-1) = s)。
//   上層保證 N >= 1、k >= 1,播放中不改。
//
//   檔案照一筆事件的流程由上往下排:
//     0 共用控制:現在在哪一步、這拍換不換下一筆(第 5 段才算出來,前面就要用)
//     1 開始:start 0 → 1
//     2 時間:拍數計數器、u
//     3 讀 BRAM:第幾筆、讀取開關、等讀出
//     4 輸出暫存器、送出:存讀出的字跟 t_0,到時間就拉 out_valid
//     5 控制:收下之後換下一筆或結束、send_done
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   例外只有第 0 段的控制訊號:要等第 5 段算完才知道,第 1 段起就要用。
//////////////////////////////////////////////////////////////////////////////////

module EventPlayer #(
	parameter integer ADDR_WIDTH   = 11,   // 輸入 BRAM 位址位寬;N 也是這個位寬,最多 2^ADDR_WIDTH - 1
	parameter integer READ_LATENCY = 2,    // BRAM 從送位址到字出來的拍數,照 Block Memory Generator 的設定給,1 或 2

	localparam integer EVENT_WIDTH         = 64,   // 事件字,EvtDecoder 的 M_AXIS_TDATA
	localparam integer TIME_WIDTH          = 34,   // 事件字位元 33~0,µs
	localparam integer CYCLES_PER_US_WIDTH = 8     // k,最多 255
)(
	input  logic clk,
	input  logic rst_n,   // active-low,非同步觸發、同步釋放

	// 控制(PS 經 AXI GPIO 給)
	input  logic                           start,           // 0 → 1 那拍開始
	input  logic [ADDR_WIDTH-1:0]          event_count,     // N
	input  logic [CYCLES_PER_US_WIDTH-1:0] cycles_per_us,   // k
	output logic                           send_done,       // 第 N 筆被收下之後是 1,維持到下一次開始或 reset

	// 輸入 BRAM 的讀埠(Block Memory Generator 的 B 埠)
	output logic                   bram_enable,
	output logic [ADDR_WIDTH-1:0]  bram_addr,    // 第幾格,以字為單位
	input  logic [EVENT_WIDTH-1:0] bram_word,    // bram_enable 那拍的 READ_LATENCY 拍後有效

	// 送出的事件(valid/ready 握手)
	output logic                   out_valid,
	input  logic                   out_ready,
	output logic [EVENT_WIDTH-1:0] out_event,    // BRAM 讀出來的字
	output logic                   out_last      // 這一筆是第 N 筆
);

	initial begin
		if (ADDR_WIDTH < 1) begin
			$fatal(1, "EventPlayer: ADDR_WIDTH=%0d, at least 1", ADDR_WIDTH);
		end
		if (READ_LATENCY < 1 || READ_LATENCY > 2) begin
			$fatal(1, "EventPlayer: READ_LATENCY=%0d not in 1..2", READ_LATENCY);
		end
	end

	// ===============================================================
	// 0 共用控制:第 5 段算,第 1 段起就要用
	// ===============================================================
	// 一筆事件的步驟:讀(送位址)→ 等讀出 → 送出(拿著字等時間到、等下游收)
	typedef enum logic [1:0] {
		STEP_IDLE,   // 沒在播放:還沒開始,或 N 筆都送完了
		STEP_READ,   // 這拍送位址
		STEP_WAIT,   // 等 READ_LATENCY 拍字出來
		STEP_SEND    // 輸出暫存器有字,到時間就拉 out_valid
	} step_t;

	step_t play_step;
	logic  next_event;   // 這拍第 i 筆被收下,而且不是第 N 筆:換第 i+1 筆

	// ===============================================================
	// 1 開始
	// ===============================================================
	// 上一拍的 start。reset 成 1:reset 放開時 start 已經是 1(上一筆跑完沒寫回 0)也不算 0 → 1,
	// 不會送出 BRAM 裡還沒換掉的資料
	logic start_previous;
	logic start_rise;   // 這拍開始:start 0 → 1,而且沒在播放

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			start_previous <= 1'b1;
		end else begin
			start_previous <= start;
		end
	end

	assign start_rise = start && !start_previous && (play_step == STEP_IDLE);

	// ===============================================================
	// 2 時間
	// ===============================================================
	// 開始後第 c 拍(c >= 1):cycle_in_us = c mod k、elapsed_us = floor(c / k)。
	// 開始那拍從 (0, 0) 加一拍,之後每拍加一拍;cycle_in_us 數到 k-1 的下一拍歸 0、elapsed_us 加 1。
	// 沒在播放時照樣數,沒有影響
	logic [CYCLES_PER_US_WIDTH-1:0] cycle_in_us;
	logic [TIME_WIDTH-1:0]          elapsed_us;    // u
	logic [CYCLES_PER_US_WIDTH-1:0] cycle_in_us_from;
	logic [TIME_WIDTH-1:0]          elapsed_us_from;
	logic                           us_boundary;   // 加完這拍 u 加 1

	assign cycle_in_us_from = start_rise ? '0 : cycle_in_us;
	assign elapsed_us_from  = start_rise ? '0 : elapsed_us;
	assign us_boundary      = (cycle_in_us_from == cycles_per_us - 1'b1);

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			cycle_in_us <= '0;
			elapsed_us  <= '0;
		end else if (us_boundary) begin
			cycle_in_us <= '0;
			elapsed_us  <= elapsed_us_from + 1'b1;
		end else begin
			cycle_in_us <= cycle_in_us_from + 1'b1;
			elapsed_us  <= elapsed_us_from;
		end
	end

	// ===============================================================
	// 3 讀 BRAM
	// ===============================================================
	logic [ADDR_WIDTH-1:0] event_index;   // i

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			event_index <= '0;
		end else if (start_rise) begin
			event_index <= '0;
		end else if (next_event) begin
			event_index <= event_index + 1'b1;
		end
	end

	assign bram_enable = (play_step == STEP_READ);
	assign bram_addr   = event_index;

	// read_pending[j]:j 拍前送了位址;read_pending[READ_LATENCY] = 1 那拍 bram_word 是要的字
	logic read_pending [1:READ_LATENCY];

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			for (int stage = 1; stage <= READ_LATENCY; stage++) begin
				read_pending[stage] <= 1'b0;
			end
		end else begin
			read_pending[1] <= bram_enable;
			for (int stage = 2; stage <= READ_LATENCY; stage++) begin
				read_pending[stage] <= read_pending[stage-1];
			end
		end
	end

	logic word_arrived;   // 這拍 bram_word 是第 i 筆

	assign word_arrived = read_pending[READ_LATENCY];

	// ===============================================================
	// 4 輸出暫存器、送出
	// ===============================================================
	// 字跟 t_0 沒有 reset:play_step 不是 STEP_SEND 時不會被送出去
	logic [TIME_WIDTH-1:0] first_time;   // t_0

	always_ff @(posedge clk) begin
		if (word_arrived) begin
			out_event <= bram_word;
		end
	end

	always_ff @(posedge clk) begin
		if (word_arrived && event_index == '0) begin
			first_time <= bram_word[TIME_WIDTH-1:0];
		end
	end

	// 第 i 筆要等的 µs:t_i - t_0(34 位元減法,第 0 筆是 0)。u 只增不減,到了之後一直成立,
	// out_valid 拉起來就維持到被收下
	logic [TIME_WIDTH-1:0] scheduled_us;
	logic                  event_due;

	assign scheduled_us = out_event[TIME_WIDTH-1:0] - first_time;
	assign event_due    = (elapsed_us >= scheduled_us);

	assign out_valid = (play_step == STEP_SEND) && event_due;
	assign out_last  = (event_index == event_count - 1'b1);

	// ===============================================================
	// 5 控制
	// ===============================================================
	logic event_sent;   // 這拍第 i 筆被收下

	assign event_sent = out_valid && out_ready;
	assign next_event = event_sent && !out_last;

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			play_step <= STEP_IDLE;
		end else begin
			case (play_step)
				STEP_IDLE: if (start_rise)                 play_step <= STEP_READ;
				STEP_READ:                                 play_step <= STEP_WAIT;
				STEP_WAIT: if (word_arrived)               play_step <= STEP_SEND;
				STEP_SEND: if (next_event)                 play_step <= STEP_READ;
				           else if (event_sent)            play_step <= STEP_IDLE;
				default:                                   play_step <= STEP_IDLE;
			endcase
		end
	end

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			send_done <= 1'b0;
		end else if (start_rise) begin
			send_done <= 1'b0;
		end else if (event_sent && out_last) begin
			send_done <= 1'b1;
		end
	end

endmodule
