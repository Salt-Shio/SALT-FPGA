`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: ResultSender
// Description:
//   上板測試用:SaltConvFCNet 每次 update_done 那一拍把 t、編號、n_out 顆 V̂ 整筆抄進 FIFO,
//   排隊切成 128 位元的字經 AXI-Stream 送給 DMA(串通 PS-PL Part 4 結果送出 spec)。
//   一筆切成 16 位元的格子:第 0 格 t,第 1~2 格編號(低 16 位元在第 1 格),第 3+i 格第 i 顆的 V̂
//   (補成 16 位元有號數),其他格 0。第 k 個字是這筆的第 128k~128k+127 位元。
//   編號是這筆樣本第幾次 update_done(從 0 開始),FIFO 滿了丟新來的那筆,丟筆數加 1,編號照樣佔一個。
//   sample_done = 1 之後等 FIFO 送空(empty),送一筆一樣大的結尾:第 0~1 格更新次數、第 2~3 格丟筆數,
//   最後一個字 out_last = 1;結尾只送一次。
//   輸入這一側每拍都收,沒有忙的狀態。上層保證 sample_done 之後沒有 update_done,不符合時行為不保證。
//
//   檔案照一筆更新的流程由上往下排:
//     0 共用控制:送到第幾個字、結尾送過沒、FIFO 拿不拿(第 5 段才算出來,前面就要用)
//     1 收:更新次數、編號,拼成 FIFO 的一筆
//     2 FIFO:寫進去,滿了丟、數丟筆
//     3 拼字:FIFO 出口那筆、結尾,各拼成整數個字
//     4 送出:選這拍送哪一筆的哪一個字
//     5 控制:字被收下之後換下一個字、換下一筆、記結尾送過了
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   例外只有第 0 段的控制訊號:要等第 5 段算完才知道,第 2 段起就要用。
//////////////////////////////////////////////////////////////////////////////////

module ResultSender #(
	parameter integer OUT_NEURONS    = 10,    // n_out
	parameter integer MEMBRANE_WIDTH = 14,    // V̂ 的位寬 w,最多 16
	parameter integer TIME_WIDTH     = 16,    // t 的位寬,最多 16
	parameter integer FIFO_DEPTH     = 512,
	parameter bit     FIFO_USE_BRAM  = 1,     // 傳給 EventFIFO 的 USE_BRAM

	localparam integer SLOT_WIDTH    = 16,
	localparam integer WORD_WIDTH    = 128,                                             // out_data,跟 HPC0 同寬
	localparam integer COUNT_WIDTH   = 32,                                              // 編號、更新次數、丟筆數
	localparam integer RECORD_SLOTS  = 3 + OUT_NEURONS,                                 // t 1 格、編號 2 格、V̂ n_out 格
	localparam integer RECORD_WORDS  = (RECORD_SLOTS * SLOT_WIDTH + WORD_WIDTH - 1) / WORD_WIDTH,
	localparam integer RECORD_WIDTH  = RECORD_WORDS * WORD_WIDTH,                       // 補 0 到整數個字
	localparam integer ENTRY_WIDTH   = TIME_WIDTH + COUNT_WIDTH + OUT_NEURONS * MEMBRANE_WIDTH,   // FIFO 一筆
	localparam integer WORD_INDEX_WIDTH = (RECORD_WORDS > 1) ? $clog2(RECORD_WORDS) : 1
)(
	input  logic clk,
	input  logic rst_n,   // active-low,非同步觸發、同步釋放;跟播放器、網路同一條(每筆樣本的 reset)

	// SaltConvFCNet 的同名輸出
	input  logic                                  update_done,   // 這一拍 membranes 全是同一筆事件更新完的值
	input  logic [OUT_NEURONS*MEMBRANE_WIDTH-1:0] membranes,     // 第 i 顆的 V̂ 在第 i*w 到 (i+1)*w-1 位元
	input  logic [TIME_WIDTH-1:0]                 update_time,   // 那筆事件的 t

	input  logic                                  sample_done,   // 這筆樣本跑完了,不會再有更新;之後一直是 1

	// 送給 DMA 的 S_AXIS_S2MM
	output logic                                  out_valid,
	input  logic                                  out_ready,
	output logic [WORD_WIDTH-1:0]                 out_data,
	output logic                                  out_last       // 結尾的最後一個字是 1
);

	initial begin
		if (OUT_NEURONS < 1) begin
			$fatal(1, "ResultSender: OUT_NEURONS=%0d, at least 1", OUT_NEURONS);
		end
		if (MEMBRANE_WIDTH < 1 || MEMBRANE_WIDTH > SLOT_WIDTH) begin
			$fatal(1, "ResultSender: MEMBRANE_WIDTH=%0d not in 1..%0d", MEMBRANE_WIDTH, SLOT_WIDTH);
		end
		if (TIME_WIDTH < 1 || TIME_WIDTH > SLOT_WIDTH) begin
			$fatal(1, "ResultSender: TIME_WIDTH=%0d not in 1..%0d", TIME_WIDTH, SLOT_WIDTH);
		end
	end

	// ===============================================================
	// 0 共用控制:第 5 段算,第 2 段起就要用
	// ===============================================================
	logic [WORD_INDEX_WIDTH-1:0] word_index;     // 正在送這一筆的第幾個字
	logic                        trailer_sent;   // 結尾的最後一個字被收下過了
	logic                        fifo_pop;       // 出口那筆的最後一個字被收下:FIFO 換下一筆

	// ===============================================================
	// 1 收
	// ===============================================================
	// 這筆樣本 update_done 的次數。每次都加 1,放不放得進 FIFO 都一樣;一筆樣本到 2^32 次才繞回,不處理
	logic [COUNT_WIDTH-1:0] update_count;

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			update_count <= '0;
		end else if (update_done) begin
			update_count <= update_count + 1'b1;
		end
	end

	// FIFO 一筆:{V̂, 編號, t},編號是加 1 之前的 update_count
	logic [ENTRY_WIDTH-1:0] entry_in;

	assign entry_in = {membranes, update_count, update_time};

	// ===============================================================
	// 2 FIFO
	// ===============================================================
	logic                   fifo_write_ready;
	logic                   fifo_read_valid;
	logic [ENTRY_WIDTH-1:0] fifo_read_data;
	logic                   fifo_empty;   // FIFO 裡的更新都送完了

	EventFIFO #(
		.DATA_WIDTH(ENTRY_WIDTH),
		.DEPTH     (FIFO_DEPTH),
		.USE_BRAM  (FIFO_USE_BRAM)
	) result_fifo (
		.clk     (clk),
		.rst_n   (rst_n),
		.wr_valid(update_done),
		.wr_ready(fifo_write_ready),
		.wr_data (entry_in),
		.rd_valid(fifo_read_valid),
		.rd_ready(fifo_pop),
		.rd_data (fifo_read_data),
		.empty   (fifo_empty)
	);

	// FIFO 滿了丟新來的那筆:這拍寫不進去的就是它
	logic [COUNT_WIDTH-1:0] drop_count;

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			drop_count <= '0;
		end else if (update_done && !fifo_write_ready) begin
			drop_count <= drop_count + 1'b1;
		end
	end

	// ===============================================================
	// 3 拼字
	// ===============================================================
	// FIFO 出口那筆
	logic [MEMBRANE_WIDTH-1:0] head_membrane [0:OUT_NEURONS-1];
	logic [COUNT_WIDTH-1:0]    head_index;
	logic [TIME_WIDTH-1:0]     head_time;

	assign head_time  = fifo_read_data[TIME_WIDTH-1:0];
	assign head_index = fifo_read_data[TIME_WIDTH +: COUNT_WIDTH];
	for (genvar neuron = 0; neuron < OUT_NEURONS; neuron++) begin : head_membranes
		assign head_membrane[neuron] = fifo_read_data[TIME_WIDTH + COUNT_WIDTH + neuron*MEMBRANE_WIDTH +: MEMBRANE_WIDTH];
	end

	// 一般更新:第 0 格 t 前面補 0,第 1~2 格編號,第 3+i 格 V̂ 高位補符號位元,其他格 0
	logic [RECORD_WIDTH-1:0] update_record;

	always_comb begin
		update_record = '0;
		update_record[0*SLOT_WIDTH +: SLOT_WIDTH] = SLOT_WIDTH'(head_time);
		update_record[1*SLOT_WIDTH +: 2*SLOT_WIDTH] = head_index;
		for (int neuron = 0; neuron < OUT_NEURONS; neuron++) begin
			update_record[(3 + neuron)*SLOT_WIDTH +: SLOT_WIDTH] = SLOT_WIDTH'(signed'(head_membrane[neuron]));
		end
	end

	// 結尾:第 0~1 格更新次數,第 2~3 格丟筆數,其他格 0
	logic [RECORD_WIDTH-1:0] trailer_record;

	always_comb begin
		trailer_record = '0;
		trailer_record[0*SLOT_WIDTH +: 2*SLOT_WIDTH] = update_count;
		trailer_record[2*SLOT_WIDTH +: 2*SLOT_WIDTH] = drop_count;
	end

	// ===============================================================
	// 4 送出
	// ===============================================================
	// FIFO 出口有一筆就送它;FIFO 空了、樣本跑完、結尾還沒送過才送結尾。
	// 空了看 fifo_empty 不看 !fifo_read_valid:BRAM 版剛寫進去的那筆,下一拍出口還拿不到,但還在 FIFO 裡。
	// 兩種都一直維持到最後一個字被收下:FIFO 出口 pop 之前不變,sample_done 之後沒有新的更新
	logic sending_trailer;

	assign sending_trailer = sample_done && fifo_empty && !trailer_sent;

	logic last_word;   // 這拍送的是這一筆的最後一個字

	assign last_word = (word_index == RECORD_WORDS - 1);

	assign out_valid = fifo_read_valid || sending_trailer;
	assign out_data  = fifo_read_valid ? update_record[word_index*WORD_WIDTH +: WORD_WIDTH]
	                                   : trailer_record[word_index*WORD_WIDTH +: WORD_WIDTH];
	assign out_last  = sending_trailer && last_word;

	// ===============================================================
	// 5 控制
	// ===============================================================
	logic word_sent;   // 這拍的字被 DMA 收下

	assign word_sent = out_valid && out_ready;
	assign fifo_pop  = word_sent && fifo_read_valid && last_word;

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			word_index <= '0;
		end else if (word_sent) begin
			word_index <= last_word ? '0 : word_index + 1'b1;
		end
	end

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			trailer_sent <= 1'b0;
		end else if (word_sent && sending_trailer && last_word) begin
			trailer_sent <= 1'b1;
		end
	end

endmodule
