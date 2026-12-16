`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_salt_fc_stale_clear
// Description:
//   整層 SaltFC,情況:過期標記打開(STALE_CLEAR = 1),一條不 reset 的輸入,FC 兩筆輸入之間刻意隔很久,
//   時間戳記真的繞回(docs/SNN/Todo「時間處理 → T4」)。不 fire(訓練端 out 層),上游送法見下面。
//   答案由 scripts/fc/gen_salt_fc_stale_clear_ref.py 產生:訓練端用完整時間算,答案檔的時間是 mod 2^TIME_WIDTH,
//   in 行多一欄完整時間;隔法、哪幾筆沒有標記會算錯見那支腳本的 GAP_CASES。
//   「現在」(current_time)由這裡給,模擬網路裡 conv1 一直收到不會傳到 FC 的事件:
//     一筆事件被收下時,「現在」= 它的完整時間(mod 2^TIME_WIDTH 接到 current_time);
//     下一筆跟「現在」隔超過 TIME_STEP 時,先等 SaltFC 整個空下來,再每 STEP_CYCLES 拍讓「現在」往前 TIME_STEP,
//     到隔不超過 TIME_STEP 才送。隔不超過 TIME_STEP 的直接送(隔很久那筆後面緊接的事件馬上進 FIFO,
//     列多時前一筆的最後幾列還在管線裡,下一筆就拿進來了)。
//   比對:
//     膜電位輸出(每寫回一列一筆)逐筆照「事件、列」的順序比,見 tb_salt_fc_membrane_check.svh;
//     輸入結束時 n_out 顆神經元的 V̂ 直接從 NeuronMemory 的記憶體內容讀出來比;時間暫存器 event_time 等於最後一筆的 t。
//   每一拍檢查:
//     in_ready、out_valid 不是 X;out_valid 一直是 0;清除期間 in_ready=0,FIFO 也沒有收進任何事件。
//     讀出的資料出來那一拍(位置 R 剛到),V̂ 寬字、權重寬字等於記憶體裡的內容(同 tb_salt_fc_no_spike.sv)。
//     標記的前提(對送法的要求,不是電路的檢查,SaltFC 檔頭):「現在」每次往前不到 2^(TIME_WIDTH-1);
//     「現在」減掉還沒處理的最舊事件時間要小於 2^(TIME_WIDTH-1) - Δt_max。不成立時答案不保證,報「前提不成立」。
//     idle(串通 PS-PL Part 3 空了port)的每拍比對、行為檢查,見 tb_salt_fc_idle_check.svh。
//   輸入結束:全部輸入送完、DUT 的 idle=1。
//   涵蓋項目(要求的項目 0 次就 FAIL):
//     marked_event        新事件拿進來時帶著標記(印出來,包含隔超過門檻、不到一圈的,不比次數)
//     marked_in_table     帶著標記、繞回後算出的 Δt 在表內(沒有標記會算錯的情況),次數要等於答案裡這種事件的筆數
//     mark_overtaken      位置 R 那一列帶的標記跟「正在讀的這筆事件的標記」不同:時間暫存器已經換成下一筆事件,
//                         前一筆的列還沒算 A。只在 R >= 2、n_row > L 時碰得到(n_row <= L 時下一筆的第 0 列要等
//                         上一筆的第 0 列寫回;R = 1 時拿進下一筆那一拍,最後一列就在位置 1 算 A),其他設定不要求
//   每支 testbench 一條輸入(答案檔一筆 sample),開始前用 rst_n 重來。
//   只用一個 initial 流程:negedge 驅動輸入、#1 等組合邏輯穩定後取樣,posedge 後 #1 依取樣結果判斷。
//   參數用 xelab -generic_top 帶入,答案檔目錄用 xsim -testplusarg REF_DIR=<目錄> 帶入,
//   檔名照參數組出來,規則跟 gen_salt_fc_stale_clear_ref.py 的 StaleClearParamSet.stem 相同。
//   反向測試:標記一律當 0(拿掉 A = 0 的選擇)要 FAIL;位置 R 改用暫存器的標記、不用每一列帶的,n_col = 1 時要 FAIL。
//////////////////////////////////////////////////////////////////////////////////

module tb_salt_fc_stale_clear;

	// 預設值是訓練端 out 層繞回版,n_col = 4
	parameter integer IN_NEURONS          = 1296;
	parameter integer OUT_NEURONS         = 10;
	parameter integer NEURONS_PER_ROW     = 4;
	parameter integer TIME_WIDTH          = 11;
	parameter integer WEIGHT_WIDTH        = 7;
	parameter integer MEMBRANE_INT_WIDTH  = 14;
	parameter integer MEMBRANE_FRAC_WIDTH = 0;
	parameter integer DECAY_FRAC_WIDTH    = 6;
	parameter integer DECAY_TABLE_DEPTH   = 75;
	parameter bit     ROUND               = 1;
	parameter bit     SATURATE            = 0;
	parameter integer FIFO_DEPTH          = 16;
	parameter integer READ_LATENCY        = 2;
	parameter integer COMPUTE_LATENCY     = 2;
	parameter bit     OVERLAP             = 1;
	parameter WEIGHT_FILE = "../../../../SaltNET.srcs/sim_1/new/fc/ref/salt_fc_stale_clear_IN1296_OUT10_COL4_IV14_FV0_RD1_SAT0_weight.mem";
	parameter DECAY_FILE  = "../../../../SaltNET.srcs/sim_1/new/fc/ref/salt_fc_stale_clear_IN1296_OUT10_COL4_IV14_FV0_RD1_SAT0_decay.mem";

	// 跟 SaltFC 的 localparam 同一套公式
	localparam integer MEMBRANE_WIDTH      = MEMBRANE_INT_WIDTH + MEMBRANE_FRAC_WIDTH;
	localparam integer ROW_COUNT           = (OUT_NEURONS + NEURONS_PER_ROW - 1) / NEURONS_PER_ROW;
	localparam integer IN_NEURON_WIDTH     = (IN_NEURONS > 1) ? $clog2(IN_NEURONS) : 1;
	localparam integer OUT_NEURON_WIDTH    = (OUT_NEURONS > 1) ? $clog2(OUT_NEURONS) : 1;
	localparam integer WEIGHT_WORD_WIDTH   = NEURONS_PER_ROW * WEIGHT_WIDTH;
	localparam integer MEMBRANE_WORD_WIDTH = NEURONS_PER_ROW * MEMBRANE_WIDTH;
	localparam integer PIPELINE_DEPTH      = READ_LATENCY + COMPUTE_LATENCY - 1;
	localparam bit     MEMBRANE_OUTPUT     = 1'b1;   // tb_salt_fc_membrane_check.svh 要用

	localparam integer CLOCK_PERIOD = 10;
	localparam integer RESET_CYCLES = 3;
	localparam integer MAX_PRINTED  = 20;   // 錯誤訊息最多印幾筆,之後只計數
	localparam integer CYCLE_CONFIG_COUNT = 8;   // 答案檔 sample 行的拍數個數(這支不比拍數,照格式讀掉)

	// 「現在」自己往前走:每次 TIME_STEP ms(小於門檻 2^(W-1),也小於網路裡 conv 掃描的前提,W = 11 時 376),
	// 每 STEP_CYCLES 拍一次
	localparam integer TIME_STEP   = 300;
	localparam integer STEP_CYCLES = 3;
	localparam integer MARK_THRESHOLD = 2 ** (TIME_WIDTH - 1);
	localparam integer LAG_LIMIT      = MARK_THRESHOLD - DECAY_TABLE_DEPTH;   // 「現在」比還沒處理的最舊事件早多少以內

	// 涵蓋項目
	localparam integer COVER_MARKED_EVENT    = 0;
	localparam integer COVER_MARKED_IN_TABLE = 1;
	localparam integer COVER_MARK_OVERTAKEN  = 2;
	localparam integer COVER_COUNT           = 3;
	localparam string  COVER_NAMES [0:COVER_COUNT-1] = '{"marked_event", "marked_in_table", "mark_overtaken"};
	localparam bit     MARK_OVERTAKEN_REACHABLE = (READ_LATENCY >= 2) && (ROW_COUNT > PIPELINE_DEPTH);

	logic clk;
	logic rst_n;
	logic [TIME_WIDTH-1:0]                     current_time;   // 「現在」,current_full 的低 TIME_WIDTH 位
	logic                                      in_valid;
	logic                                      in_ready;
	logic [IN_NEURON_WIDTH-1:0]                in_neuron;
	logic [TIME_WIDTH-1:0]                     in_time;
	logic                                      out_valid;
	logic                                      out_ready;
	logic [OUT_NEURON_WIDTH-1:0]               out_neuron;
	logic [TIME_WIDTH-1:0]                     out_time;
	logic                                      membrane_valid;
	logic [OUT_NEURON_WIDTH-1:0]               membrane_row_base;
	logic [NEURONS_PER_ROW*MEMBRANE_WIDTH-1:0] membrane_values;
	logic [TIME_WIDTH-1:0]                     membrane_time;
	logic                                      idle;

	SaltFC #(
		.IN_NEURONS         (IN_NEURONS),
		.OUT_NEURONS        (OUT_NEURONS),
		.NEURONS_PER_ROW    (NEURONS_PER_ROW),
		.TIME_WIDTH         (TIME_WIDTH),
		.WEIGHT_WIDTH       (WEIGHT_WIDTH),
		.MEMBRANE_INT_WIDTH (MEMBRANE_INT_WIDTH),
		.MEMBRANE_FRAC_WIDTH(MEMBRANE_FRAC_WIDTH),
		.DECAY_FRAC_WIDTH   (DECAY_FRAC_WIDTH),
		.DECAY_TABLE_DEPTH  (DECAY_TABLE_DEPTH),
		.ROUND              (ROUND),
		.SATURATE           (SATURATE),
		.SPIKE_OUTPUT       (1'b0),
		.MEMBRANE_OUTPUT    (MEMBRANE_OUTPUT),
		.WEIGHT_FILE        (WEIGHT_FILE),
		.DECAY_FILE         (DECAY_FILE),
		.FIFO_DEPTH         (FIFO_DEPTH),
		.READ_LATENCY       (READ_LATENCY),
		.COMPUTE_LATENCY    (COMPUTE_LATENCY),
		.OVERLAP            (OVERLAP),
		.STALE_CLEAR        (1'b1)
	) dut (.*);

	int current_full;   // 「現在」的完整時間(ms)
	assign current_time = TIME_WIDTH'(current_full);

	initial clk = 1'b0;
	always #(CLOCK_PERIOD / 2) clk = ~clk;

	// ---------------------------------------------------------------
	// 一筆樣本的答案
	// ---------------------------------------------------------------
	int in_count, out_count, state_count;
	int expected_in_src[$], expected_in_t[$], expected_in_full_t[$];
	int state_neuron[$], state_membrane[$];
	int sent_row[$], sent_src[$];   // 讀過、資料還沒出來的 (y, src),照讀的順序
	int expected_marked_in_table;   // 跟上一筆隔 2^W 以上、繞回後算出的 Δt 在表內的事件數

	// 統計
	int error_count       = 0;
	int run_count         = 0;
	int state_check_count = 0;
	int read_check_count  = 0;   // 檢查過讀出值的拍數(位置 R 剛到)
	int max_lag           = 0;   // check_premise 量到的最大落後
	int cover_count [0:COVER_COUNT-1];

	function automatic string parameter_text();
		return $sformatf({"IN_NEURONS=%0d OUT_NEURONS=%0d NEURONS_PER_ROW=%0d TIME_WIDTH=%0d WEIGHT_WIDTH=%0d ",
		                  "MEMBRANE_INT_WIDTH=%0d MEMBRANE_FRAC_WIDTH=%0d DECAY_FRAC_WIDTH=%0d DECAY_TABLE_DEPTH=%0d ",
		                  "ROUND=%0d SATURATE=%0d FIFO_DEPTH=%0d READ_LATENCY=%0d COMPUTE_LATENCY=%0d OVERLAP=%0d"},
		                 IN_NEURONS, OUT_NEURONS, NEURONS_PER_ROW, TIME_WIDTH, WEIGHT_WIDTH, MEMBRANE_INT_WIDTH,
		                 MEMBRANE_FRAC_WIDTH, DECAY_FRAC_WIDTH, DECAY_TABLE_DEPTH, ROUND, SATURATE, FIFO_DEPTH,
		                 READ_LATENCY, COMPUTE_LATENCY, OVERLAP);
	endfunction

	function automatic void report_error(string message);
		if (error_count < MAX_PRINTED) begin
			$display("MISMATCH t=%0t %s", $time, message);
		end
		error_count++;
	endfunction

	`include "tb_salt_fc_update_lines.svh"
	`include "tb_salt_fc_membrane_check.svh"
	`include "tb_salt_fc_idle_check.svh"

	// 讀一筆樣本;讀到 end 回傳 0
	function automatic bit read_sample(int fd, int sample_index);
		string kind;
		int scan_count;
		int a, b, c;
		scan_count = $fscanf(fd, "%s", kind);
		if (scan_count != 1) begin
			$fatal(1, "答案檔第 %0d 筆樣本之前讀不到資料", sample_index);
		end
		if (kind == "end") begin
			scan_count = $fscanf(fd, "%d", a);
			if (scan_count != 1 || a != sample_index) begin
				$fatal(1, "答案檔 end 行的樣本數 %0d,實際讀到 %0d 筆", a, sample_index);
			end
			return 1'b0;
		end
		if (kind != "sample") begin
			$fatal(1, "答案檔第 %0d 筆樣本開頭不是 sample,是 %s", sample_index, kind);
		end
		scan_count = $fscanf(fd, "%d %d %d", in_count, out_count, state_count);
		if (scan_count != 3) $fatal(1, "sample 行格式不對");
		if (out_count != 0) $fatal(1, "樣本 %0d 的答案有 %0d 筆輸出,這支 testbench 只測不 fire", sample_index, out_count);
		if (state_count != OUT_NEURONS) $fatal(1, "樣本 %0d 的 state 數 %0d,n_out=%0d", sample_index, state_count, OUT_NEURONS);
		for (int config_index = 0; config_index < CYCLE_CONFIG_COUNT; config_index++) begin
			scan_count = $fscanf(fd, "%d", a);
			if (scan_count != 1) $fatal(1, "sample 行少了第 %0d 組的拍數", config_index);
		end

		expected_in_src.delete(); expected_in_t.delete(); expected_in_full_t.delete();
		expected_marked_in_table = 0;
		for (int i = 0; i < in_count; i++) begin
			scan_count = $fscanf(fd, "%s %d %d %d", kind, a, b, c);
			if (scan_count != 4 || kind != "in") $fatal(1, "樣本 %0d 第 %0d 個 in 行格式不對", sample_index, i);
			if (b != c % (2 ** TIME_WIDTH)) $fatal(1, "樣本 %0d 第 %0d 個 in 行:t=%0d 不是完整時間 %0d mod 2^W", sample_index, i, b, c);
			if (i > 0 && c < expected_in_full_t[i - 1]) $fatal(1, "樣本 %0d 第 %0d 個 in 行:時間倒退", sample_index, i);
			if (i > 0 && c - expected_in_full_t[i - 1] >= 2 ** TIME_WIDTH &&
			    (c - expected_in_full_t[i - 1]) % (2 ** TIME_WIDTH) <= DECAY_TABLE_DEPTH) begin
				expected_marked_in_table++;
			end
			expected_in_src.push_back(a); expected_in_t.push_back(b); expected_in_full_t.push_back(c);
		end
		read_update_lines(fd, sample_index, in_count);
		state_neuron.delete(); state_membrane.delete();
		for (int i = 0; i < state_count; i++) begin
			scan_count = $fscanf(fd, "%s %d %d", kind, a, b);
			if (scan_count != 3 || kind != "state") $fatal(1, "樣本 %0d 第 %0d 個 state 行格式不對", sample_index, i);
			state_neuron.push_back(a); state_membrane.push_back(b);
		end
		return 1'b1;
	endfunction

	// 管線位置 1..L 有沒有列
	function automatic bit pipe_occupied();
		for (int position = 1; position <= PIPELINE_DEPTH; position++) begin
			if (dut.pipe_valid[position]) return 1'b1;
		end
		return 1'b0;
	endfunction

	// 讀出的資料出來那一拍:位置 R 的列剛到(停住的拍子位置上還是同一列,不算剛到)
	function automatic bit read_data_arrived();
		return dut.pipe_valid[READ_LATENCY] && !dut.pipe_held;
	endfunction

	// SaltFC 整個空下來:管線裡沒有列,FIFO 也沒有事件
	function automatic bit dut_idle();
		return !pipe_occupied() && !dut.fifo_read_valid && !dut.clearing;
	endfunction

	// 位置 R 剛到:讀出值要等於記憶體裡的內容;posedge 之前呼叫,記憶體還沒被這一拍寫入
	function automatic void check_read_data(string where);
		int row_sent, src_sent;
		logic [MEMBRANE_WORD_WIDTH-1:0] membrane_truth;
		logic [WEIGHT_WORD_WIDTH-1:0]   weight_truth;
		if (sent_row.size() == 0) begin
			report_error($sformatf("%s 資料出來了,可是沒有讀過", where));
			return;
		end
		row_sent = sent_row.pop_front();
		src_sent = sent_src.pop_front();
		if (row_sent != dut.pipe_row[READ_LATENCY]) begin
			report_error($sformatf("%s 位置 R 的列 y=%0d,讀的順序是 y=%0d", where, dut.pipe_row[READ_LATENCY], row_sent));
		end
		membrane_truth = dut.neuron_memory.memory_array.bank[row_sent];
		weight_truth   = dut.weight_memory.memory_array.rom[row_sent * IN_NEURONS + src_sent];
		if (dut.membrane_word !== membrane_truth) begin
			report_error($sformatf("%s V̂ 讀錯:y=%0d used=%h truth=%h", where, row_sent, dut.membrane_word, membrane_truth));
		end
		if (dut.weight_word !== weight_truth) begin
			report_error($sformatf("%s 權重讀錯:y=%0d src=%0d used=%h truth=%h", where, row_sent, src_sent,
			                       dut.weight_word, weight_truth));
		end
		read_check_count++;
	endfunction

	// 標記的前提:「現在」每次往前不到門檻;「現在」減掉還沒處理的最舊事件(還有列沒讀的這筆,或 FIFO 最前面那筆)
	// 要小於門檻 - Δt_max
	function automatic void check_premise(string where, int previous_full);
		logic [TIME_WIDTH-1:0] oldest_time;
		int lag;
		if (current_full - previous_full >= MARK_THRESHOLD) begin
			report_error($sformatf("%s 前提不成立:「現在」一次往前 %0d ms,要小於 %0d", where,
			                       current_full - previous_full, MARK_THRESHOLD));
		end
		if (!dut.next_from_fifo)       oldest_time = dut.event_time;
		else if (dut.fifo_read_valid)  oldest_time = dut.fifo_time;
		else return;
		lag = TIME_WIDTH'(current_time - oldest_time);
		if (lag > max_lag) max_lag = lag;
		if (lag >= LAG_LIMIT) begin
			report_error($sformatf("%s 前提不成立:「現在」=%0d 比還沒處理的最舊事件 %0d 早 %0d ms,要小於 %0d",
			                       where, current_time, oldest_time, lag, LAG_LIMIT));
		end
	endfunction

	// 數涵蓋項目;posedge 之前呼叫
	function automatic void count_coverage();
		// 新事件拿進來那一拍,它帶走的標記是 event_time_stale(read_last_time_stale)
		if (dut.take_new_event && dut.event_time_stale) begin
			cover_count[COVER_MARKED_EVENT]++;
			if (TIME_WIDTH'(dut.fifo_time - dut.event_time) <= DECAY_TABLE_DEPTH) cover_count[COVER_MARKED_IN_TABLE]++;
		end
		if (read_data_arrived() && dut.pipe_last_time_stale[READ_LATENCY] != dut.event_last_time_stale) begin
			cover_count[COVER_MARK_OVERTAKEN]++;
		end
	endfunction

	task automatic apply_reset();
		@(negedge clk);
		rst_n        = 1'b0;
		in_valid     = 1'b0;
		current_full = 0;
		repeat (RESET_CYCLES) @(negedge clk);
		rst_n = 1'b1;
	endtask

	// 一筆樣本
	task automatic run_sample(int sample_index);
		int  in_index      = 0;
		bit  presenting    = 1'b0;
		int  step_wait     = 0;   // 「現在」自己往前走:還要等幾拍才跳下一次
		int  previous_full = 0;   // 上一拍的「現在」
		int  cycle         = 0;
		int  max_cycles;
		bit  sampled_in_handshake;
		bit  idle_behavior_checking = 1'b0;   // 第一筆輸入被收下的下一拍起是 1
		bit  previous_idle_quiet    = 1'b0;   // check_idle 用
		string where;

		max_cycles = (expected_in_full_t[in_count - 1] / TIME_STEP + 1) * (STEP_CYCLES + 1)
		           + in_count * (ROW_COUNT + PIPELINE_DEPTH + 4) + 1000;
		sent_row.delete();
		sent_src.delete();
		start_membrane_check();
		apply_reset();
		previous_full = current_full;

		forever begin
			where = $sformatf("sample=%0d cycle=%0d", sample_index, cycle);

			// ---------------- negedge:驅動輸入、「現在」 ----------------
			if (!presenting && in_index < in_count) begin
				if (expected_in_full_t[in_index] - current_full <= TIME_STEP) begin
					presenting = 1'b1;
					in_neuron  = IN_NEURON_WIDTH'(expected_in_src[in_index]);
					in_time    = TIME_WIDTH'(expected_in_t[in_index]);
				end else if (dut_idle() && !membrane_valid) begin
					// 隔很久:SaltFC 空下來之後,「現在」一步一步往前走
					if (step_wait == 0) begin
						current_full = current_full + TIME_STEP;
						step_wait    = STEP_CYCLES - 1;
					end else begin
						step_wait--;
					end
				end
			end
			in_valid = presenting;
			#1;

			// ---------------- posedge 之前:取樣、檢查 ----------------
			if ($isunknown(out_valid) || $isunknown(in_ready)) begin
				report_error($sformatf("%s out_valid=%b in_ready=%b 是 X", where, out_valid, in_ready));
			end
			if (out_valid) report_error($sformatf("%s 不 fire 的層 out_valid=1", where));
			if (dut.clearing) begin
				if (in_ready) report_error($sformatf("%s 清除期間 in_ready=1", where));
				if (dut.fifo_read_valid) report_error($sformatf("%s 清除期間 FIFO 有事件", where));
			end
			check_idle(where, idle_behavior_checking, previous_idle_quiet);
			check_premise(where, previous_full);
			previous_full = current_full;
			count_coverage();
			sampled_in_handshake = in_valid && in_ready;

			if (dut.read_next_row) begin
				sent_row.push_back(dut.read_row);
				sent_src.push_back(dut.read_src);
			end
			if (read_data_arrived()) check_read_data(where);
			check_membrane_output(where);

			// ---------------- posedge ----------------
			@(posedge clk);
			#1;
			cycle++;
			if (sampled_in_handshake) begin
				// 收下這筆:「現在」= 它的完整時間(網路裡 conv1 收下的事件時間,下一拍起各層看得到)
				current_full = expected_in_full_t[in_index];
				presenting             = 1'b0;
				step_wait              = 0;
				in_index++;
				idle_behavior_checking = 1'b1;
			end

			// idle 包含膜電位輸出:最後一列寫回之後,下一拍才送出,送完 idle 才是 1
			if (in_index == in_count && !presenting && idle) break;
			if (cycle > max_cycles) begin
				report_error($sformatf("%s 跑了 %0d 拍還沒結束:in %0d/%0d", where, cycle, in_index, in_count));
				break;
			end
			@(negedge clk);
		end

		check_membrane_count(sample_index);

		// 時間暫存器:最後一筆事件的 t(mod 2^W)
		if (dut.event_time != TIME_WIDTH'(expected_in_t[in_count - 1])) begin
			report_error($sformatf("sample=%0d event_time:expected=%0d actual=%0d", sample_index,
			                       expected_in_t[in_count - 1], dut.event_time));
		end

		// 神經元狀態:第 i 顆在第 i / n_col 列、第 i % n_col 段
		for (int i = 0; i < state_count; i++) begin
			logic [MEMBRANE_WORD_WIDTH-1:0]   word;
			logic signed [MEMBRANE_WIDTH-1:0] membrane;
			word     = dut.neuron_memory.memory_array.bank[state_neuron[i] / NEURONS_PER_ROW];
			membrane = word[(state_neuron[i] % NEURONS_PER_ROW) * MEMBRANE_WIDTH +: MEMBRANE_WIDTH];
			if (membrane != MEMBRANE_WIDTH'(state_membrane[i])) begin
				report_error($sformatf("sample=%0d neuron=%0d:expected=%0d actual=%0d", sample_index,
				                       state_neuron[i], state_membrane[i], membrane));
			end
			state_check_count++;
		end
		run_count++;
	endtask

	initial begin
		string ref_dir;
		string ref_path;
		int    ref_fd;
		int    sample_index;
		bit    coverage_ok;
		string coverage_text;
		string verdict;

		rst_n        = 1'b0;
		in_valid     = 1'b0;
		out_ready    = 1'b1;
		in_neuron    = '0; in_time = '0;
		current_full = 0;
		for (int i = 0; i < COVER_COUNT; i++) cover_count[i] = 0;

		if (!$value$plusargs("REF_DIR=%s", ref_dir))
			$fatal(1, "缺少 -testplusarg REF_DIR=<答案檔目錄>");
		ref_path = $sformatf("%s/salt_fc_stale_clear_IN%0d_OUT%0d_COL%0d_IV%0d_FV%0d_RD%0d_SAT%0d.txt",
		                     ref_dir, IN_NEURONS, OUT_NEURONS, NEURONS_PER_ROW, MEMBRANE_INT_WIDTH,
		                     MEMBRANE_FRAC_WIDTH, ROUND, SATURATE);
		ref_fd = $fopen(ref_path, "r");
		if (ref_fd == 0) $fatal(1, "打不開答案檔 %s", ref_path);

		sample_index = 0;
		while (read_sample(ref_fd, sample_index)) begin
			run_sample(sample_index);
			sample_index++;
		end
		$fclose(ref_fd);

		// marked_in_table 要剛好是答案裡沒有標記會算錯的事件數(一條輸入時;多筆樣本時 expected 只記最後一筆,不比)
		if (sample_index == 1 && cover_count[COVER_MARKED_IN_TABLE] != expected_marked_in_table) begin
			report_error($sformatf("帶著標記、Δt 在表內的事件 %0d 筆,答案裡這種事件 %0d 筆",
			                       cover_count[COVER_MARKED_IN_TABLE], expected_marked_in_table));
		end

		// 字串不用 ?: 選:兩邊都是字串常數時結果是補到等寬的位元向量,印出來會多空白
		coverage_ok = 1'b1;
		for (int i = 0; i < COVER_COUNT; i++) begin
			bit required;
			required = (i != COVER_MARK_OVERTAKEN) || MARK_OVERTAKEN_REACHABLE;
			if (required) begin
				$display("coverage %s=%0d", COVER_NAMES[i], cover_count[i]);
			end else begin
				$display("coverage %s=%0d (not required)", COVER_NAMES[i], cover_count[i]);
			end
			if (required && cover_count[i] == 0) begin
				$display("COVERAGE MISSING %s", COVER_NAMES[i]);
				coverage_ok = 1'b0;
			end
		end

		if (coverage_ok) coverage_text = "ok";
		else coverage_text = "missing";
		if (error_count == 0 && coverage_ok && run_count > 0) verdict = "ALL PASS";
		else verdict = "FAIL";
		$display("%s: sample_count=%0d run_count=%0d membrane_check_count=%0d state_check_count=%0d read_check_count=%0d marked_event=%0d marked_in_table=%0d mark_overtaken=%0d max_lag=%0d error_count=%0d coverage=%s %s",
		         parameter_text(), sample_index, run_count, membrane_check_count, state_check_count, read_check_count,
		         cover_count[COVER_MARKED_EVENT], cover_count[COVER_MARKED_IN_TABLE], cover_count[COVER_MARK_OVERTAKEN],
		         max_lag, error_count, coverage_text, verdict);
		$finish;
	end

endmodule
