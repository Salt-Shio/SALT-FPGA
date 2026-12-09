//////////////////////////////////////////////////////////////////////////////////
// tb_event_player_common.svh
//   tb_event_player_*.sv 共用的部分,在各自的 module 裡 `include,不單獨編譯。
//   EventPlayer(串通 PS-PL Part 1 播放器 spec):輸入 BRAM 用陣列代替 Block Memory Generator,
//   讀取延遲照 READ_LATENCY(R = 1 只有讀出暫存器,讀取開關關著時保持;R = 2 多一級每拍都推的輸出暫存器)。
//   情境由 scripts/board/gen_event_player_mem.py 產生(檔頭有格式):每個情境的 k、N、N 個事件字。
//   沒用到的格子填隨機值,多讀、讀錯格都會變成送錯內容。
//
//   每一拍(posedge 之前取樣)比:
//     第 i 筆在第 max(p_(i-1) + R + 2, s + (t_i - t_0)*k) 拍拉 out_valid,早一拍、晚一拍都錯
//       (s 是 start 0 → 1 那拍,p_(i-1) 是第 i-1 筆被收下那拍,p_(-1) = s;spec 實作規則)。
//     out_valid = 1 時 out_event 是第 i 個字、out_last = (i == N-1)。
//     上一拍 out_valid = 1、out_ready = 0:這一拍 out_valid 要還是 1,out_event、out_last 不變。
//     沒在等任何一筆(還沒開始、N 筆都送完)時 out_valid = 0、bram_enable = 0。
//     send_done:開始的下一拍起是 0,第 N 筆被收下的下一拍起是 1;reset 期間跟 reset 之後是 0。
//   拍數:「第 n 拍」指第 n 個 posedge 之前取樣的那一拍;negedge 給的輸入在這一拍,DUT 在下一個 posedge 收。
//   只用一個 initial 流程:negedge 給值、#1 取樣並判斷,posedge 後 #1 更新記憶體的讀出。
//
//   include 這個檔案的 module 要定義:
//     function automatic void reset_driver();   每個情境開始前,把下游驅動用的狀態回到初始值
//     function automatic bit  ready_now();      這一拍 out_ready 給多少
//   參數用 xelab -generic_top 帶入,情境目錄用 xsim -testplusarg REF_DIR=<目錄> 帶入。
//
//   檔案照流程由上往下排:
//     1 DUT、時脈、輸入 BRAM
//     2 讀情境
//     3 比對:每一拍的檢查
//     4 一拍:negedge 給值 → 取樣、檢查 → posedge 後更新 BRAM 讀出
//     5 一個情境:reset → 寫 BRAM → 開始 → 送完再多跑幾拍
//////////////////////////////////////////////////////////////////////////////////

	parameter integer READ_LATENCY = 2;

	localparam integer ADDR_WIDTH  = 11;
	localparam integer DEPTH       = 1 << ADDR_WIDTH;
	localparam integer EVENT_WIDTH = 64;
	localparam integer TIME_WIDTH  = 34;
	localparam integer MAX_PRINTED = 50;    // 錯誤只印前幾個
	localparam integer TAIL_CYCLES = 600;   // 送完之後多跑幾拍,看有沒有多送、多讀(比 255 µs 的拍數還長)

	// ===============================================================
	// 1 DUT、時脈、輸入 BRAM
	// ===============================================================
	logic                   clk   = 0;
	logic                   rst_n = 0;
	logic                   start = 0;
	logic [ADDR_WIDTH-1:0]  event_count   = '0;
	logic [7:0]             cycles_per_us = '0;
	logic                   send_done;
	logic                   bram_enable;
	logic [ADDR_WIDTH-1:0]  bram_addr;
	logic [EVENT_WIDTH-1:0] bram_word;
	logic                   out_valid;
	logic                   out_ready = 0;
	logic [EVENT_WIDTH-1:0] out_event;
	logic                   out_last;

	EventPlayer #(
		.ADDR_WIDTH  (ADDR_WIDTH),
		.READ_LATENCY(READ_LATENCY)
	) dut (
		.clk          (clk),
		.rst_n        (rst_n),
		.start        (start),
		.event_count  (event_count),
		.cycles_per_us(cycles_per_us),
		.send_done    (send_done),
		.bram_enable  (bram_enable),
		.bram_addr    (bram_addr),
		.bram_word    (bram_word),
		.out_valid    (out_valid),
		.out_ready    (out_ready),
		.out_event    (out_event),
		.out_last     (out_last)
	);

	always #4 clk = ~clk;   // 125 MHz

	// 輸入 BRAM:read_stage[1] 是讀出暫存器(讀取開關開的拍子才換),read_stage[2] 是輸出暫存器(每拍推)
	logic [EVENT_WIDTH-1:0] memory     [0:DEPTH-1];
	logic [EVENT_WIDTH-1:0] read_stage [1:READ_LATENCY];

	assign bram_word = read_stage[READ_LATENCY];

	// ===============================================================
	// 2 讀情境
	// ===============================================================
	string                  case_name;
	int                     case_cycles_per_us;        // 這個情境的 k
	logic [EVENT_WIDTH-1:0] case_words [$];      // 這個情境的 N 個事件字

	function automatic string ref_path(string file_name);
		string ref_dir;
		if (!$value$plusargs("REF_DIR=%s", ref_dir)) ref_dir = "ref";
		return {ref_dir, "/", file_name};
	endfunction

	// 情境清單:一行一個情境檔名
	task automatic read_case_list(output string names [$]);
		int    fd;
		string name;
		names = {};
		fd = $fopen(ref_path("event_player_cases.txt"), "r");
		if (fd == 0) $fatal(1, "打不開 %s(先跑 scripts/board/gen_event_player_mem.py)", ref_path("event_player_cases.txt"));
		while ($fscanf(fd, "%s", name) == 1) names.push_back(name);
		$fclose(fd);
		if (names.size() == 0) $fatal(1, "情境清單是空的");
	endtask

	task automatic read_case(string file_name);
		int                     fd;
		string                  kind;
		int                     count;
		logic [EVENT_WIDTH-1:0] word;
		case_name  = file_name;
		case_words = {};
		fd = $fopen(ref_path(file_name), "r");
		if (fd == 0) $fatal(1, "打不開 %s", ref_path(file_name));
		if ($fscanf(fd, "%s %d", kind, case_cycles_per_us) != 2 || kind != "cycles_per_us") $fatal(1, "%s:第 1 行不是 cycles_per_us", file_name);
		if ($fscanf(fd, "%s %d", kind, count) != 2 || kind != "count") $fatal(1, "%s:第 2 行不是 count", file_name);
		for (int i = 0; i < count; i++) begin
			if ($fscanf(fd, "%s %h", kind, word) != 2 || kind != "event") $fatal(1, "%s:第 %0d 個 event 讀不到", file_name, i);
			case_words.push_back(word);
		end
		$fclose(fd);
		if (case_cycles_per_us < 1 || case_cycles_per_us > 255) $fatal(1, "%s:k=%0d 不在 1~255", file_name, case_cycles_per_us);
		if (count < 1 || count > DEPTH - 1) $fatal(1, "%s:N=%0d 不在 1~%0d", file_name, count, DEPTH - 1);
	endtask

	function automatic longint unsigned event_time(int index);
		return longint'(case_words[index][TIME_WIDTH-1:0]);
	endfunction

	// ===============================================================
	// 3 比對
	// ===============================================================
	int cycle       = 0;
	int check_count = 0;
	int error_count = 0;

	// 播放的狀態:playing = 1 時在等第 next_index 筆,它最早在第 due_cycle 拍拉 out_valid
	bit     playing       = 0;
	int     next_index    = 0;
	longint start_cycle   = 0;   // s
	longint due_cycle     = 0;
	longint last_cycle    = 0;   // 最後一個該發生的拍(逾時用)
	// send_done 的期望值:第 done_change_cycle 拍起換成 done_change_value
	bit     done_expected      = 0;
	bit     done_change_value  = 0;
	longint done_change_cycle  = 0;
	// 上一拍 out_valid = 1 卻沒被收
	bit                     previous_held  = 0;
	logic [EVENT_WIDTH-1:0] previous_event = '0;
	logic                   previous_last  = 0;

	function automatic void report_error(string message);
		if (error_count < MAX_PRINTED) $display("MISMATCH cycle=%0d case=%s %s", cycle, case_name, message);
		error_count++;
	endfunction

	function automatic void expect_true(bit condition, string message);
		check_count++;
		if (!condition) report_error(message);
	endfunction

	// 第 index 筆最早拉 out_valid 的拍:previous_sent 是第 index-1 筆被收下那拍(第 0 筆給 s)
	function automatic longint first_valid_cycle(int index, longint previous_sent);
		longint after_read = previous_sent + READ_LATENCY + 2;
		longint on_time    = start_cycle + longint'(event_time(index) - event_time(0)) * case_cycles_per_us;
		return (after_read > on_time) ? after_read : on_time;
	endfunction

	// 這一拍(第 cycle 拍)driving start 0 → 1,而且播放器閒著:這拍是 s
	function automatic void begin_playback();
		playing           = 1;
		next_index        = 0;
		start_cycle       = cycle;
		due_cycle         = first_valid_cycle(0, cycle);
		done_change_value = 0;
		done_change_cycle = cycle + 1;
		last_cycle        = cycle + longint'(event_time(case_words.size() - 1) - event_time(0)) * case_cycles_per_us
		                    + case_words.size() * (READ_LATENCY + 2) + 1;
	endfunction

	// reset:播放器回到閒著,send_done 是 0
	function automatic void reset_expectation();
		playing           = 0;
		previous_held     = 0;
		done_expected     = 0;
		done_change_value = 0;
		done_change_cycle = cycle;
	endfunction

	// 取樣完的這一拍。ready 是這拍給的 out_ready
	function automatic void check_cycle(logic valid, logic ready, logic [EVENT_WIDTH-1:0] event_word, logic last,
	                                    logic done, logic enable);
		bit expected_last;

		if (cycle >= done_change_cycle) done_expected = done_change_value;
		expect_true(!$isunknown({valid, done, enable}), $sformatf("out_valid=%b send_done=%b bram_enable=%b 有 X", valid, done, enable));
		expect_true(done === done_expected, $sformatf("send_done: expected=%0b actual=%b", done_expected, done));

		if (previous_held) begin
			expect_true(valid === 1'b1, "上一拍沒被收,這一拍 out_valid=0");
			expect_true(event_word === previous_event && last === previous_last,
			            $sformatf("上一拍沒被收,這一拍內容變了:%h last=%b -> %h last=%b", previous_event, previous_last, event_word, last));
		end

		if (!playing) begin
			expect_true(valid === 1'b0, $sformatf("沒在等任何一筆,out_valid=%b out_event=%h", valid, event_word));
			expect_true(enable === 1'b0, $sformatf("沒在等任何一筆,bram_enable=%b addr=%0d", enable, bram_addr));
		end else if (cycle < due_cycle) begin
			expect_true(valid === 1'b0, $sformatf("第 %0d 筆最早在第 %0d 拍,這拍就拉 out_valid", next_index, due_cycle));
		end else begin
			expect_true(valid === 1'b1, $sformatf("第 %0d 筆該在第 %0d 拍拉 out_valid,這拍 out_valid=%b", next_index, due_cycle, valid));
			if (valid === 1'b1) begin
				expected_last = (next_index == case_words.size() - 1);
				expect_true(event_word === case_words[next_index],
				            $sformatf("第 %0d 筆:expected=%h actual=%h", next_index, case_words[next_index], event_word));
				expect_true(last === expected_last, $sformatf("第 %0d 筆 out_last:expected=%0b actual=%b", next_index, expected_last, last));
			end
		end

		// 收下:下一筆的最早拍,或送完
		if (playing && valid === 1'b1 && ready) begin
			next_index++;
			if (next_index == case_words.size()) begin
				playing           = 0;
				done_change_value = 1;
				done_change_cycle = cycle + 1;
			end else begin
				due_cycle = first_valid_cycle(next_index, cycle);
			end
		end

		previous_held  = (valid === 1'b1) && !ready;
		previous_event = event_word;
		previous_last  = last;
	endfunction

	// ===============================================================
	// 4 一拍
	// ===============================================================
	task automatic step(input logic drive_rst_n, input logic drive_start, input logic drive_ready);
		logic                   sampled_enable;
		logic [ADDR_WIDTH-1:0]  sampled_addr;

		@(negedge clk);
		rst_n     = drive_rst_n;
		start     = drive_start;
		out_ready = drive_ready;
		#1;
		sampled_enable = bram_enable;
		sampled_addr   = bram_addr;
		if (!drive_rst_n) reset_expectation();
		check_cycle(out_valid, drive_ready, out_event, out_last, send_done, bram_enable);

		@(posedge clk);
		#1;
		// BRAM 在這個 posedge 收位址:R = 1 時讀出暫存器換成那一格,R = 2 時輸出暫存器再推一級
		for (int stage = READ_LATENCY; stage >= 2; stage--) read_stage[stage] = read_stage[stage-1];
		if (sampled_enable === 1'b1) read_stage[1] = memory[sampled_addr];
		cycle++;
	endtask

	// ===============================================================
	// 5 一個情境
	// ===============================================================
	// reset(start 照給的值)→ 情境寫進 BRAM、其他格填隨機值 → start = 0 一拍
	task automatic load_case(string file_name, logic start_during_reset);
		read_case(file_name);
		reset_driver();
		for (int address = 0; address < DEPTH; address++) begin
			memory[address] = (address < case_words.size()) ? case_words[address] : {$urandom(), $urandom()};
		end
		for (int stage = 1; stage <= READ_LATENCY; stage++) read_stage[stage] = {$urandom(), $urandom()};
		event_count   = ADDR_WIDTH'(case_words.size());
		cycles_per_us = 8'(case_cycles_per_us);
		repeat (3) step(1'b0, start_during_reset, 1'b0);
	endtask

	// start 給 0 一拍再給 1(開始),一路跑到送完再多跑 TAIL_CYCLES 拍;start 之後維持 1。
	// start_low_offset >= 0 時,開始後第 start_low_offset 拍 start 給 0、下一拍給回 1(播放中 1 → 0 → 1,要不理)。
	// 逾時當錯
	task automatic play_case(int start_low_offset = -1);
		int tail_left = TAIL_CYCLES;
		step(1'b1, 1'b0, ready_now());
		begin_playback();
		step(1'b1, 1'b1, ready_now());
		while (playing || tail_left > 0) begin
			if (!playing) tail_left--;
			if (playing && cycle > last_cycle + 100000) begin
				report_error($sformatf("逾時:第 %0d 筆一直沒送完", next_index));
				break;
			end
			step(1'b1, !(start_low_offset >= 0 && cycle == start_cycle + start_low_offset), ready_now());
		end
		expect_true(next_index == case_words.size(), $sformatf("送出 %0d 筆,應該 %0d 筆", next_index, case_words.size()));
	endtask

	// 總結行:參數 NAME=value 開頭,ALL PASS / FAIL 結尾(run_tb_event_player.tcl 照這個格式找)
	function automatic void print_summary(int case_count);
		$display("READ_LATENCY=%0d: case_count=%0d cycle_count=%0d check_count=%0d error_count=%0d %s",
		         READ_LATENCY, case_count, cycle, check_count, error_count, (error_count == 0) ? "ALL PASS" : "FAIL");
	endfunction
