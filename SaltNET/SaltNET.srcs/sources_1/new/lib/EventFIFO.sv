`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: EventFIFO
// Description:
//   通用參數化寬度的同步 FIFO,valid/ready 交握,FWFT(first-word-fall-through)輸出。
//   只認 DATA_WIDTH 位寬的資料進出,不管裡面裝的是什麼欄位組合,pack/unpack 是呼叫端的事。
//   full/empty 是根據 push/pop 行為驅動的狀態記憶,不是單看 w,r 當前值的組合邏輯,
//   所以不用預留一格,可以用滿整個 DEPTH。
//   陣列用 LUT(USE_BRAM = 0,預設)或 BRAM(USE_BRAM = 1)(串通 PS-PL Part 4 結果送出 加)。
//   rd_valid:出口有資料可以拿。empty:裡面一筆都沒有。要判斷 FIFO 空了看 empty,不看 rd_valid:
//     LUT 版寫進去的下一拍出口就有,rd_valid = !empty;
//     BRAM 版讀出晚 1 拍,頭那筆是上一拍才寫進去的,這拍 empty = 0 但 rd_valid = 0。
//////////////////////////////////////////////////////////////////////////////////

module EventFIFO #(
	parameter integer DATA_WIDTH = 32,   // 佔位預設值,實際寬度由例化端決定
	parameter integer DEPTH      = 16,   // 佔位預設值,實際深度由例化端決定
	parameter bit     USE_BRAM   = 0     // 0:LUT(distributed RAM),1:BRAM
)(
	input  logic clk,
	input  logic rst_n,          // active-low,非同步觸發、同步釋放

	// 寫入端(push,接上游)
	input  logic                  wr_valid,
	output logic                  wr_ready,
	input  logic [DATA_WIDTH-1:0] wr_data,

	// 讀出端(pop,接下游)
	output logic                  rd_valid,
	input  logic                  rd_ready,
	output logic [DATA_WIDTH-1:0] rd_data,

	output logic                  empty    // 裡面一筆都沒有
);

	localparam integer PTR_WIDTH = $clog2(DEPTH);

	logic [PTR_WIDTH-1:0] w, r;
	logic full;

	logic push, pop;
	logic [PTR_WIDTH-1:0] w_next, r_next;

	assign wr_ready = !full;

	assign push = wr_valid && wr_ready;
	assign pop  = rd_valid && rd_ready;

	assign w_next = (w == DEPTH-1) ? '0 : w + 1'b1;
	assign r_next = (r == DEPTH-1) ? '0 : r + 1'b1;

	if (!USE_BRAM) begin : lut_array
		// 一律用 distributed RAM(LUT 當記憶體),不交給 Vivado 依大小判斷:深度小,讀取要組合邏輯(FWFT)
		(* ram_style = "distributed" *) logic [DATA_WIDTH-1:0] mem [0:DEPTH-1];

		assign rd_valid = !empty;
		assign rd_data  = mem[r]; // FWFT:直接組合邏輯讀,rd_valid=1 那拍資料就穩定

		// 資料陣列不放進有非同步 reset 的 always_ff:放在一起時 Vivado 報 Synth 8-7137(Set、reset 同優先),
		// 推不出 distributed RAM,整個陣列變成暫存器。reset 期間就算寫進來,w、r、empty 都被 reset,讀不到。
		always_ff @(posedge clk) begin
			if (push) begin
				mem[w] <= wr_data;
			end
		end
	end else begin : bram_array
		// BRAM 讀出晚 1 拍:每拍送這拍過後的讀指標 r_after,下一拍讀出的就是那時的頭 mem[r]。
		// 例外是這拍寫進去的那筆就是下一拍的頭(空的時候寫,或剩 1 筆時同時寫、讀):同一拍讀寫同一個位址,
		// 讀出的值不保證,下一拍 rd_valid = 0,再讀一次同一個位址,再下一拍才拿得到。
		// head_read 不 reset:reset 後 empty = 1,rd_valid 一定是 0;reset 後第一次寫一定寫進空的 FIFO,把它重新設好。
		// 頭沒變時 r_after = r,重讀同一個位址,值不變:頭的位址只在滿或空時跟 w 相同,滿了寫不進來,空的時候沒有頭
		logic [PTR_WIDTH-1:0]  r_after;      // 這拍過後的 r
		logic                  head_read;    // 這拍 array_word 是頭那筆
		logic [DATA_WIDTH-1:0] array_word;   // 上一拍送的 r_after 讀出來的字(BRAM 的讀出暫存器)

		assign r_after = pop ? r_next : r;

		// 一律用 BRAM,不交給 Vivado 依大小判斷。陣列、讀出暫存器不 reset:reset 後 empty = 1,讀不到
		(* ram_style = "block" *) logic [DATA_WIDTH-1:0] mem [0:DEPTH-1];

		always_ff @(posedge clk) begin
			if (push) begin
				mem[w] <= wr_data;
			end
		end

		// 每拍都讀
		always_ff @(posedge clk) begin
			array_word <= mem[r_after];
		end

		always_ff @(posedge clk) begin
			head_read <= !(push && (w == r_after));
		end

		assign rd_valid = !empty && head_read;
		assign rd_data  = array_word;
	end

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			w     <= '0;
			r     <= '0;
			full  <= 1'b0;
			empty <= 1'b1;
		end else begin
			if (push) begin
				w <= w_next;
			end
			if (pop) begin
				r <= r_next;
			end

			case ({push, pop})
				2'b00:   full <= full;             // 都沒有
				2'b01:   full <= 1'b0;             // 只有 pop
				2'b10:   full <= (w_next == r);    // 只有 push
				2'b11:   full <= full;             // 都有
			endcase

			case ({push, pop})
				2'b00:   empty <= empty;           // 都沒有
				2'b01:   empty <= (r_next == w);   // 只有 pop
				2'b10:   empty <= 1'b0;            // 只有 push
				2'b11:   empty <= empty;           // 都有
			endcase
		end
	end

endmodule
