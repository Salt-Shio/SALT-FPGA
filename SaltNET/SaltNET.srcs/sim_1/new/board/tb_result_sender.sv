`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// tb_result_sender.sv
// ResultSender 單獨測(串通 PS-PL Part 4 結果送出 spec 的驗證段)。
// testbench 自己造 update_done、隨機的 V̂、t、sample_done,DMA 那側(out_ready)照情境擋。
// 參考模型:
//   - 每次 update_done 照 spec 的格子排法拼出這筆該長什麼樣(編號 = 這筆樣本第幾次 update_done)。
//   - 哪幾筆該丟照規則算:寫之前 FIFO 裡已經有 FIFO_DEPTH 筆就丟;一筆的最後一個字被收下,FIFO 少 1 筆。
//     沒丟的排進 expected_q,收到的每一筆跟 expected_q 最前面那筆逐位元比。
//   - 結尾:更新次數 = 數到的 update_done 次數,丟筆數 = 算出來該丟的筆數,收到結尾時 expected_q 要是空的。
// 每拍都查:out_valid 拉起來後被收下之前不能掉、out_data/out_last 不能變;只有結尾最後一個字 out_last = 1;
// 結尾送完之後 out_valid 不能再拉起來。
// 情境(每個都從 reset 開始):
//   1 更新稀疏,DMA 一直收            5 sample_done 一直是 1(結尾只送一次)
//   2 每拍都有 update_done             6 一次更新都沒有
//   3 DMA 擋很久,塞滿再多 4 筆         7 送到一半 reset
//   4 sample_done 時 FIFO 還有東西(含一筆更新的下一拍就 sample_done)
//////////////////////////////////////////////////////////////////////////////////

module tb_result_sender;

	parameter integer OUT_NEURONS    = 10;
	parameter integer MEMBRANE_WIDTH = 14;
	parameter integer TIME_WIDTH     = 16;
	parameter integer FIFO_DEPTH     = 512;
	parameter bit     FIFO_USE_BRAM  = 1;

	// 照 spec 自己算,不引用 DUT 的 localparam
	localparam integer SLOT_WIDTH   = 16;
	localparam integer WORD_WIDTH   = 128;
	localparam integer RECORD_SLOTS = 3 + OUT_NEURONS;
	localparam integer RECORD_WORDS = (RECORD_SLOTS * SLOT_WIDTH + WORD_WIDTH - 1) / WORD_WIDTH;
	localparam integer RECORD_WIDTH = RECORD_WORDS * WORD_WIDTH;
	localparam integer TIMEOUT      = 4 * FIFO_DEPTH * RECORD_WORDS + 1000;   // 等結尾最多幾拍

	typedef logic [RECORD_WIDTH-1:0] record_t;

	logic clk = 0;
	logic rst_n = 0;

	logic                                  update_done = 0;
	logic [OUT_NEURONS*MEMBRANE_WIDTH-1:0] membranes   = '0;
	logic [TIME_WIDTH-1:0]                 update_time = '0;
	logic                                  sample_done = 0;

	logic                  out_valid;
	logic                  out_ready = 0;
	logic [WORD_WIDTH-1:0] out_data;
	logic                  out_last;

	ResultSender #(
		.OUT_NEURONS   (OUT_NEURONS),
		.MEMBRANE_WIDTH(MEMBRANE_WIDTH),
		.TIME_WIDTH    (TIME_WIDTH),
		.FIFO_DEPTH    (FIFO_DEPTH),
		.FIFO_USE_BRAM (FIFO_USE_BRAM)
	) dut (.*);

	always #5 clk = ~clk;

	// ------------------------------------------------------------------
	// 參考模型與統計
	// ------------------------------------------------------------------
	record_t expected_q[$];         // 沒丟、還沒收到的更新,照順序
	int      fifo_count     = 0;    // 照規則算的 FIFO 裡有幾筆
	int      update_total   = 0;    // 這筆樣本 update_done 幾次
	int      drop_total     = 0;    // 照規則算的丟筆數
	int      received_total = 0;    // 收到幾筆更新
	int      trailer_count  = 0;    // 收到幾次結尾

	logic [WORD_WIDTH-1:0] received_words [0:RECORD_WORDS-1];
	int                    received_word_count = 0;   // 這一筆收到第幾個字

	// 上一拍 out_valid = 1 沒被收下:這一拍要維持同一個字
	logic                  held_valid = 0;
	logic [WORD_WIDTH-1:0] held_data;
	logic                  held_last;

	int cycle       = 0;
	int check_count = 0;
	int error_count = 0;

	task automatic report_error(input string message);
		error_count++;
		$error("[cycle %0d] %s", cycle, message);
	endtask

	// 一般更新該長什麼樣:第 0 格 t 補 0,第 1~2 格編號,第 3+i 格 V̂ 逐位元補符號位元,其他 0
	function automatic record_t pack_update(
		input int unsigned                         index,
		input logic [TIME_WIDTH-1:0]               t,
		input logic [OUT_NEURONS*MEMBRANE_WIDTH-1:0] values
	);
		record_t record;
		logic [MEMBRANE_WIDTH-1:0] value;
		record = '0;
		for (int b = 0; b < TIME_WIDTH; b++) begin
			record[b] = t[b];
		end
		for (int b = 0; b < 32; b++) begin
			record[SLOT_WIDTH + b] = index[b];
		end
		for (int neuron = 0; neuron < OUT_NEURONS; neuron++) begin
			value = values[neuron*MEMBRANE_WIDTH +: MEMBRANE_WIDTH];
			for (int b = 0; b < SLOT_WIDTH; b++) begin
				record[(3 + neuron)*SLOT_WIDTH + b] = (b < MEMBRANE_WIDTH) ? value[b] : value[MEMBRANE_WIDTH-1];
			end
		end
		return record;
	endfunction

	// 結尾該長什麼樣:第 0~1 格更新次數,第 2~3 格丟筆數,其他 0
	function automatic record_t pack_trailer(input int unsigned updates, input int unsigned drops);
		record_t record;
		record = '0;
		for (int b = 0; b < 32; b++) begin
			record[b]                  = updates[b];
			record[2*SLOT_WIDTH + b]   = drops[b];
		end
		return record;
	endfunction

	// 隨機 V̂:每顆 1/10 最大值、1/10 最小值、1/10 是 -1,其他隨機
	function automatic logic [OUT_NEURONS*MEMBRANE_WIDTH-1:0] random_membranes();
		logic [OUT_NEURONS*MEMBRANE_WIDTH-1:0] values;
		logic [MEMBRANE_WIDTH-1:0] value;
		for (int neuron = 0; neuron < OUT_NEURONS; neuron++) begin
			case ($urandom_range(0, 9))
				0:       value = {1'b0, {(MEMBRANE_WIDTH-1){1'b1}}};   // 最大
				1:       value = {1'b1, {(MEMBRANE_WIDTH-1){1'b0}}};   // 最小
				2:       value = '1;                                   // -1
				default: value = MEMBRANE_WIDTH'($urandom);
			endcase
			values[neuron*MEMBRANE_WIDTH +: MEMBRANE_WIDTH] = value;
		end
		return values;
	endfunction

	// 收到一個字:湊滿一筆就比
	task automatic receive_word(input logic [WORD_WIDTH-1:0] data, input logic last);
		record_t record;
		record_t expected;

		if (trailer_count > 0) begin
			report_error("結尾送完之後還收到字");
		end
		received_words[received_word_count] = data;
		received_word_count++;

		if (received_word_count < RECORD_WORDS) begin
			check_count++;
			if (last) report_error($sformatf("out_last 出現在一筆的第 %0d 個字(一筆 %0d 個字)", received_word_count - 1, RECORD_WORDS));
			return;
		end

		for (int word = 0; word < RECORD_WORDS; word++) begin
			record[word*WORD_WIDTH +: WORD_WIDTH] = received_words[word];
		end
		received_word_count = 0;

		check_count++;
		if (last) begin
			// 結尾
			trailer_count++;
			expected = pack_trailer(update_total, drop_total);
			if (record !== expected) begin
				report_error($sformatf("結尾不符:更新次數 expect=%0d actual=%0d,丟筆數 expect=%0d actual=%0d\n  expect=%h\n  actual=%h",
				                       update_total, record[31:0], drop_total, record[2*SLOT_WIDTH +: 32], expected, record));
			end
			check_count++;
			if (expected_q.size() != 0) begin
				report_error($sformatf("結尾送出時還有 %0d 筆更新沒收到(最前面那筆編號 %0d)",
				                       expected_q.size(), expected_q[0][SLOT_WIDTH +: 32]));
			end
		end else begin
			// 一般更新:FIFO 送掉一筆
			received_total++;
			fifo_count--;
			if (expected_q.size() == 0) begin
				report_error($sformatf("收到多出來的更新(編號 %0d)", record[SLOT_WIDTH +: 32]));
			end else begin
				expected = expected_q.pop_front();
				if (record !== expected) begin
					report_error($sformatf("更新不符:編號 expect=%0d actual=%0d\n  expect=%h\n  actual=%h",
					                       expected[SLOT_WIDTH +: 32], record[SLOT_WIDTH +: 32], expected, record));
				end
			end
		end
	endtask

	// ------------------------------------------------------------------
	// 一拍:negedge 給輸入,posedge 前取樣握手,posedge 之後 #1 進下一拍
	// ------------------------------------------------------------------
	task automatic step(input logic i_update_done, input logic i_sample_done, input logic i_out_ready);
		logic pre_valid;
		logic [WORD_WIDTH-1:0] pre_data;
		logic pre_last;

		@(negedge clk);
		update_done = i_update_done;
		if (i_update_done) begin
			membranes   = random_membranes();
			update_time = TIME_WIDTH'($urandom);
		end
		sample_done = i_sample_done;
		out_ready   = i_out_ready;
		#1;   // out_valid 隨 sample_done 組合邏輯變,等它穩定再取樣
		pre_valid = out_valid;
		pre_data  = out_data;
		pre_last  = out_last;

		// AXI:上一拍沒被收下,這一拍要維持
		if (held_valid) begin
			check_count++;
			if (!pre_valid) begin
				report_error("out_valid 還沒被收下就掉了");
			end else if (pre_data !== held_data || pre_last !== held_last) begin
				report_error($sformatf("還沒被收下 out_data/out_last 就變了:%h/%0d → %h/%0d", held_data, held_last, pre_data, pre_last));
			end
		end
		if (trailer_count > 0) begin
			check_count++;
			if (pre_valid) report_error("結尾送完之後 out_valid 又拉起來");
		end

		// 這拍的 update_done:寫之前 FIFO 已經滿了就丟
		if (i_update_done) begin
			if (fifo_count == FIFO_DEPTH) begin
				drop_total++;
			end else begin
				expected_q.push_back(pack_update(update_total, update_time, membranes));
				fifo_count++;
			end
			update_total++;
		end

		if (pre_valid && i_out_ready) begin
			receive_word(pre_data, pre_last);
		end

		held_valid = pre_valid && !i_out_ready;
		held_data  = pre_data;
		held_last  = pre_last;

		@(posedge clk);
		#1;
		cycle++;
	endtask

	task automatic do_reset();
		@(negedge clk);
		rst_n       = 0;
		update_done = 0;
		sample_done = 0;
		out_ready   = 0;
		repeat (2) begin
			@(negedge clk);
			check_count++;
			if (out_valid !== 1'b0) report_error("reset 期間 out_valid 不是 0");
		end
		rst_n = 1;
		expected_q.delete();
		fifo_count          = 0;
		update_total        = 0;
		drop_total          = 0;
		received_total      = 0;
		trailer_count       = 0;
		received_word_count = 0;
		held_valid          = 0;
		@(posedge clk);
		#1;
	endtask

	function automatic logic random_ready(input int percent);
		return ($urandom_range(0, 99) < percent);
	endfunction

	// sample_done 拉起來,等結尾收到,再維持 extra_cycles 拍確認不再送
	task automatic finish_sample(input string scenario, input int ready_percent, input int extra_cycles);
		int cycles;
		cycles = 0;
		while (trailer_count == 0 && cycles < TIMEOUT) begin
			step(1'b0, 1'b1, random_ready(ready_percent));
			cycles++;
		end
		check_count++;
		if (trailer_count == 0) begin
			report_error($sformatf("%s:%0d 拍還沒收到結尾", scenario, TIMEOUT));
		end
		repeat (extra_cycles) begin
			step(1'b0, 1'b1, 1'b1);
		end
		check_count++;
		if (trailer_count != 1) report_error($sformatf("%s:結尾收到 %0d 次", scenario, trailer_count));
		check_count++;
		if (received_total + drop_total != update_total) begin
			report_error($sformatf("%s:收到 %0d + 丟 %0d != 更新 %0d 次", scenario, received_total, drop_total, update_total));
		end
		$display("%s:更新 %0d 次,收到 %0d 筆,丟 %0d 筆", scenario, update_total, received_total, drop_total);
	endtask

	// ------------------------------------------------------------------
	// 測試主體
	// ------------------------------------------------------------------
	initial begin
		$timeformat(-9, 0, " ns", 10);

		// 情境 1:更新稀疏,DMA 一直收
		$display("=== 情境 1:更新稀疏,DMA 一直收 ===");
		do_reset();
		for (int i = 0; i < 30; i++) begin
			step(1'b1, 1'b0, 1'b1);
			repeat ($urandom_range(2, 10)) step(1'b0, 1'b0, 1'b1);
		end
		finish_sample("情境 1", 100, 5);
		check_count++;
		if (drop_total != 0) report_error($sformatf("情境 1:丟了 %0d 筆", drop_total));

		// 情境 2:每拍都有 update_done,DMA 一直收
		$display("=== 情境 2:每拍都有 update_done ===");
		do_reset();
		for (int i = 0; i < 200; i++) begin
			step(1'b1, 1'b0, 1'b1);
		end
		finish_sample("情境 2", 100, 5);

		// 情境 3:DMA 擋很久,塞滿 FIFO_DEPTH 筆再多 4 筆,丟的是最後 4 筆
		$display("=== 情境 3:DMA 擋很久 ===");
		do_reset();
		for (int i = 0; i < FIFO_DEPTH + 4; i++) begin
			step(1'b1, 1'b0, 1'b0);
		end
		repeat (20) step(1'b0, 1'b0, 1'b0);
		check_count++;
		if (drop_total != 4) report_error($sformatf("情境 3:照規則該丟 4 筆,算出 %0d", drop_total));
		while (fifo_count > 0) begin
			step(1'b0, 1'b0, 1'b1);
		end
		step(1'b1, 1'b0, 1'b1);   // 跳號:編號 FIFO_DEPTH + 4
		finish_sample("情境 3", 100, 5);

		// 情境 4:sample_done 時 FIFO 還有東西
		$display("=== 情境 4:sample_done 時 FIFO 還有東西 ===");
		// 4a:DMA 先擋住,連 3 筆,下一拍就 sample_done,DMA 隨機收
		do_reset();
		repeat (3) step(1'b1, 1'b0, 1'b0);
		finish_sample("情境 4a", 70, 5);
		// 4b:一筆更新的下一拍就 sample_done,DMA 一直收(BRAM 版這拍出口還拿不到那筆)
		do_reset();
		step(1'b1, 1'b0, 1'b1);
		finish_sample("情境 4b", 100, 5);
		// 4c:DMA 隨機擋,更新隨機來,sample_done 緊接最後一筆
		do_reset();
		for (int i = 0; i < 100; i++) begin
			step(random_ready(50), 1'b0, random_ready(60));
		end
		step(1'b1, 1'b0, random_ready(60));
		finish_sample("情境 4c", 60, 5);

		// 情境 5:sample_done 一直是 1,結尾只送一次
		$display("=== 情境 5:sample_done 一直是 1 ===");
		do_reset();
		repeat (2) begin
			step(1'b1, 1'b0, 1'b1);
			repeat (3) step(1'b0, 1'b0, 1'b1);
		end
		finish_sample("情境 5", 100, 50);

		// 情境 6:一次更新都沒有
		$display("=== 情境 6:一次更新都沒有 ===");
		do_reset();
		finish_sample("情境 6", 100, 5);
		check_count++;
		if (update_total != 0) report_error("情境 6:更新次數不是 0");

		// 情境 7:送到一半 reset,之後重新開始、不吐舊的
		$display("=== 情境 7:送到一半 reset ===");
		do_reset();
		repeat (5) step(1'b1, 1'b0, 1'b0);
		step(1'b0, 1'b0, 1'b0);
		step(1'b0, 1'b0, 1'b1);   // 第一筆的第 0 個字被收下
		do_reset();
		for (int i = 0; i < 3; i++) begin
			step(1'b1, 1'b0, 1'b1);
			repeat (4) step(1'b0, 1'b0, 1'b1);
		end
		finish_sample("情境 7", 100, 5);
		check_count++;
		if (received_total != 3) report_error($sformatf("情境 7:reset 後收到 %0d 筆,該是 3", received_total));

		// 總結行:參數 NAME=value 開頭,ALL PASS / FAIL 結尾(run_tb_result_sender.tcl 照這個格式找)
		$display("OUT_NEURONS=%0d FIFO_USE_BRAM=%0d FIFO_DEPTH=%0d: check_count=%0d error_count=%0d %s",
		         OUT_NEURONS, FIFO_USE_BRAM, FIFO_DEPTH, check_count, error_count, (error_count == 0) ? "ALL PASS" : "FAIL");

		$finish;
	end

endmodule
