//////////////////////////////////////////////////////////////////////////////////
// tb_board_chain_common.svh
//   tb_board_chain_*.sv 共用的部分,在各自的 module 裡 `include,不單獨編譯。
//   整串模擬(串通 PS-PL Part 5 接網路上板比對 spec 第 4 項、驗證段):DUT 是 BoardChain
//   (播放器 → µs 換 ms → 網路 → ResultSender,加判斷跑完),testbench 扮演輸入 BRAM 跟 DMA。
//   每支 testbench 只換 DMA 那側(out_ready)怎麼擋。
//   輸入檔、答案檔跟上板讀同一份(spec 第 7 項):<REF_DIR>/net_cases_<wrap|saturate>.txt(照 SATURATE 選)一行一筆樣本
//   「<輸入檔> <答案檔>」,由 scripts/board/gen_board_net_answer.py 產生;輸入檔的 cycles_per_us 不用,k 用 CYCLES_PER_US。
//   輸入 BRAM 用陣列代替,讀出 1 拍,讀取開關關著時保持(跟 tb_event_player 相同);沒用到的格子填隨機值。
//
//   每一拍(negedge 給值、#1 取樣)查:
//     比對 1:網路收下(網路例化的 in_valid && in_ready)的第 i 筆 (x, y, c, t)(網路的 port)等於輸入檔第 i 筆換算的值,
//       t = floor(t_us / 1000) 的低 TIME_WIDTH 位元,last = (i == N-1)。
//     sample_done = 1 時,前面的拍子已經收下全部 N 筆(收下最後一筆那拍就判成跑完也算錯)。
//     收下最後一筆的下一拍 sample_done = 0:那筆已經在 conv1 裡,idle 要是 0(spec 第 2 項)。
//     sample_done 變 1 之後不掉回 0,也不再有 update_done(ResultSender 的前提)。
//     out_valid 拉起來到被收下之前不掉,out_data、out_last 不變;out_last = 1 只在一筆的最後一個字。
//     結尾之後的 TAIL_CYCLES 拍 out_valid = 0。
//   收到一筆(RECORD_WORDS 個字)就比(比對 2):
//     一般更新:編號嚴格遞增、小於答案行數,第 0 格 t、第 3+i 格 V̂_i 等於答案編號那一行,其餘格是 0。
//     結尾(最後一個字 out_last = 1):更新次數 = 答案行數 = 數到的 update_done 次數,收到筆數 + 丟筆數 = 更新次數,
//       第 4 格起是 0。
//   每筆樣本結束時另外照 DMA 的擋法查(check_mode,各 testbench 定義)。逾時當錯。
//   只用一個 initial 流程:negedge 給值、#1 取樣並判斷,posedge 後 #1 更新 BRAM 讀出。
//
//   include 這個檔案的 module 要定義:
//     function automatic void reset_driver();   每筆樣本開始前,把驅動 out_ready 用的狀態回到初始值
//     function automatic bit  ready_now();      這一拍 out_ready 給多少(negedge 時呼叫,可以看 dut.sample_done)
//     function automatic void check_mode(int received, int dropped, int updates, bit numbers_from_zero);
//                                               一筆樣本收完結尾後,照這支的擋法查收到幾筆、丟幾筆;
//                                               numbers_from_zero:收到的編號剛好是 0、1、2…
//   參數用 xelab -generic_top 帶入,答案目錄用 xsim -testplusarg REF_DIR=<目錄> 帶入。
//
//   檔案照流程由上往下排:
//     1 參數、DUT、時脈、輸入 BRAM
//     2 讀情境清單、輸入檔、答案檔
//     3 比對:每一拍的檢查、收到一筆的比對
//     4 一拍:negedge 給值 → 取樣、檢查 → posedge 後更新 BRAM 讀出
//     5 一筆樣本:reset → 寫 BRAM → 放開 reset → 開始 → 收到結尾 → 再跑 TAIL_CYCLES 拍
//////////////////////////////////////////////////////////////////////////////////

	// ===============================================================
	// 1 參數、DUT、時脈、輸入 BRAM
	// ===============================================================
	// 網路的參數:預設是訓練端飽和版的目標設定(scripts/net/salt_conv_fc_net_params.tcl),資料檔由腳本帶入
	parameter integer IN_CHANNELS              = 2;
	parameter integer IN_ROWS                  = 34;
	parameter integer IN_COLS                  = 34;
	parameter integer CONV1_OUT_CHANNELS       = 8;
	parameter integer CONV1_KERNEL_SIZE        = 3;
	parameter integer CONV1_STRIDE             = 2;
	parameter integer CONV1_PADDING            = 1;
	parameter integer CONV1_MEMBRANE_INT_WIDTH = 9;
	parameter integer CONV1_DECAY_TABLE_DEPTH  = 75;
	parameter integer CONV1_FIFO_DEPTH         = 16;
	parameter CONV1_WEIGHT_FILE    = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv1_weight.mem";
	parameter CONV1_THRESHOLD_FILE = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv1_threshold.mem";
	parameter CONV1_DECAY_FILE     = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv1_decay.mem";
	parameter integer CONV2_OUT_CHANNELS       = 16;
	parameter integer CONV2_KERNEL_SIZE        = 3;
	parameter integer CONV2_STRIDE             = 2;
	parameter integer CONV2_PADDING            = 1;
	parameter integer CONV2_MEMBRANE_INT_WIDTH = 11;
	parameter integer CONV2_DECAY_TABLE_DEPTH  = 75;
	parameter integer CONV2_FIFO_DEPTH         = 16;
	parameter CONV2_WEIGHT_FILE    = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv2_weight.mem";
	parameter CONV2_THRESHOLD_FILE = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv2_threshold.mem";
	parameter CONV2_DECAY_FILE     = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/conv2_decay.mem";
	parameter integer FC_OUT_NEURONS        = 10;
	parameter integer FC_NEURONS_PER_ROW    = 4;
	parameter integer FC_MEMBRANE_INT_WIDTH = 11;
	parameter integer FC_DECAY_TABLE_DEPTH  = 75;
	parameter integer FC_FIFO_DEPTH         = 16;
	parameter FC_WEIGHT_FILE = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/out_weight.mem";
	parameter FC_DECAY_FILE  = "../../../../SaltNET.srcs/sources_1/mem/quant_b7_sat_w9-11-11/out_decay.mem";
	parameter integer TIME_WIDTH          = 16;
	parameter integer WEIGHT_WIDTH        = 7;
	parameter integer MEMBRANE_FRAC_WIDTH = 0;
	parameter integer DECAY_FRAC_WIDTH    = 6;
	parameter bit     ROUND               = 1;
	parameter bit     SATURATE            = 1;
	parameter integer READ_LATENCY        = 2;
	parameter integer COMPUTE_LATENCY     = 2;
	parameter bit     OVERLAP             = 1;
	parameter bit     STALE_CLEAR         = 0;
	parameter integer SCAN_CELLS_PER_TICK = 1;

	// 這次模擬:k(每 µs 幾拍)、跑清單的前幾筆樣本
	parameter integer CYCLES_PER_US = 1;
	parameter integer SAMPLE_COUNT  = 10;

	// 上板的設定(BoardChain 的預設)
	localparam integer ADDR_WIDTH          = 11;
	localparam integer DEPTH               = 1 << ADDR_WIDTH;
	localparam integer PLAYER_READ_LATENCY = 1;     // Block Memory Generator 輸出不加暫存器
	localparam integer RESULT_FIFO_DEPTH   = 512;
	localparam integer EVENT_WIDTH         = 64;
	localparam integer TIME_US_WIDTH       = 34;
	// 照 spec 自己算,不引用 DUT 的 localparam
	localparam integer SLOT_WIDTH        = 16;
	localparam integer WORD_WIDTH        = 128;
	localparam integer SLOTS_PER_WORD    = WORD_WIDTH / SLOT_WIDTH;
	localparam integer RECORD_SLOTS      = 3 + FC_OUT_NEURONS;
	localparam integer RECORD_WORDS      = (RECORD_SLOTS * SLOT_WIDTH + WORD_WIDTH - 1) / WORD_WIDTH;
	localparam integer RECORD_WIDTH      = RECORD_WORDS * WORD_WIDTH;
	localparam integer FC_MEMBRANE_WIDTH = FC_MEMBRANE_INT_WIDTH + MEMBRANE_FRAC_WIDTH;

	localparam integer MAX_PRINTED    = 50;        // 錯誤只印前幾個
	localparam integer TAIL_CYCLES    = 300;       // 結尾之後多跑幾拍,看有沒有多送
	localparam longint TIMEOUT_CYCLES = 2000000;   // 最後一筆事件的送出拍數之後,最多再等幾拍結尾

	typedef logic [RECORD_WIDTH-1:0] record_t;

	logic                   clk   = 0;
	logic                   rst_n = 0;
	logic                   start = 0;
	logic [ADDR_WIDTH-1:0]  event_count   = '0;
	logic [7:0]             cycles_per_us = '0;
	logic                   bram_enable;
	logic [ADDR_WIDTH-1:0]  bram_addr;
	logic [EVENT_WIDTH-1:0] bram_word;
	logic                   out_valid;
	logic                   out_ready = 0;
	logic [WORD_WIDTH-1:0]  out_data;
	logic                   out_last;
	logic                   send_done;
	logic                   last_accepted;
	logic                   idle;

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
		.PLAYER_READ_LATENCY     (PLAYER_READ_LATENCY),
		.RESULT_FIFO_DEPTH       (RESULT_FIFO_DEPTH),
		.RESULT_FIFO_USE_BRAM    (1'b1)
	) dut (
		.clk          (clk),
		.rst_n        (rst_n),
		.start        (start),
		.event_count  (event_count),
		.cycles_per_us(cycles_per_us),
		.bram_enable  (bram_enable),
		.bram_addr    (bram_addr),
		.bram_word    (bram_word),
		.out_valid    (out_valid),
		.out_ready    (out_ready),
		.out_data     (out_data),
		.out_last     (out_last),
		.send_done    (send_done),
		.last_accepted(last_accepted),
		.idle         (idle)
	);

	always #4 clk = ~clk;   // 125 MHz

	// 輸入 BRAM:讀出暫存器只在讀取開關開的拍子換(讀出 1 拍)
	logic [EVENT_WIDTH-1:0] memory [0:DEPTH-1];
	logic [EVENT_WIDTH-1:0] read_register;

	assign bram_word = read_register;

	// ===============================================================
	// 2 讀情境清單、輸入檔、答案檔
	// ===============================================================
	string                  input_name;
	logic [EVENT_WIDTH-1:0] input_words [$];      // 這筆樣本的 N 個事件字
	int                     answer_time [$];      // 答案第 n 行的 t
	int                     answer_membrane [$];  // 答案第 n 行的 V̂_i 在 n*FC_OUT_NEURONS + i

	function automatic string ref_path(string file_name);
		string ref_dir;
		if (!$value$plusargs("REF_DIR=%s", ref_dir)) $fatal(1, "缺少 -testplusarg REF_DIR=<SaltBoard/software/cases>");
		return {ref_dir, "/", file_name};
	endfunction

	// 情境清單:一行「<輸入檔> <答案檔>」,繞回版、飽和版各一份
	task automatic read_case_list(output string input_names [$], output string answer_names [$]);
		int    fd;
		string list_name;
		string input_file;
		string answer_file;
		list_name = SATURATE ? "net_cases_saturate.txt" : "net_cases_wrap.txt";
		input_names  = {};
		answer_names = {};
		fd = $fopen(ref_path(list_name), "r");
		if (fd == 0) $fatal(1, "打不開 %s(先跑 scripts/board/gen_board_net_answer.py)", ref_path(list_name));
		while ($fscanf(fd, "%s %s", input_file, answer_file) == 2) begin
			input_names.push_back(input_file);
			answer_names.push_back(answer_file);
		end
		$fclose(fd);
		if (input_names.size() < SAMPLE_COUNT) $fatal(1, "%s 只有 %0d 筆,要跑 %0d 筆", list_name, input_names.size(), SAMPLE_COUNT);
	endtask

	// 輸入檔(串通 PS-PL Part 1 播放器的格式):cycles_per_us 不用,k 用 CYCLES_PER_US
	task automatic read_input(string file_name);
		int                     fd;
		string                  kind;
		int                     file_cycles_per_us;
		int                     count;
		logic [EVENT_WIDTH-1:0] word;
		input_name  = file_name;
		input_words = {};
		fd = $fopen(ref_path(file_name), "r");
		if (fd == 0) $fatal(1, "打不開 %s", ref_path(file_name));
		if ($fscanf(fd, "%s %d", kind, file_cycles_per_us) != 2 || kind != "cycles_per_us") $fatal(1, "%s:第 1 行不是 cycles_per_us", file_name);
		if ($fscanf(fd, "%s %d", kind, count) != 2 || kind != "count") $fatal(1, "%s:第 2 行不是 count", file_name);
		for (int i = 0; i < count; i++) begin
			if ($fscanf(fd, "%s %h", kind, word) != 2 || kind != "event") $fatal(1, "%s:第 %0d 個 event 讀不到", file_name, i);
			input_words.push_back(word);
		end
		$fclose(fd);
		if (count < 1 || count > DEPTH - 1) $fatal(1, "%s:N=%0d 不在 1~%0d", file_name, count, DEPTH - 1);
	endtask

	// 答案檔(gen_board_net_answer.py):neurons、count,接 count 行 update <t> <V̂_0> ...
	task automatic read_answer(string file_name);
		int    fd;
		string kind;
		int    neurons;
		int    count;
		int    value;
		answer_time     = {};
		answer_membrane = {};
		fd = $fopen(ref_path(file_name), "r");
		if (fd == 0) $fatal(1, "打不開 %s", ref_path(file_name));
		if ($fscanf(fd, "%s %d", kind, neurons) != 2 || kind != "neurons") $fatal(1, "%s:第 1 行不是 neurons", file_name);
		if (neurons != FC_OUT_NEURONS) $fatal(1, "%s:neurons=%0d,FC_OUT_NEURONS=%0d", file_name, neurons, FC_OUT_NEURONS);
		if ($fscanf(fd, "%s %d", kind, count) != 2 || kind != "count") $fatal(1, "%s:第 2 行不是 count", file_name);
		for (int n = 0; n < count; n++) begin
			if ($fscanf(fd, "%s %d", kind, value) != 2 || kind != "update") $fatal(1, "%s:第 %0d 行 update 讀不到", file_name, n);
			answer_time.push_back(value);
			for (int i = 0; i < FC_OUT_NEURONS; i++) begin
				if ($fscanf(fd, "%d", value) != 1) $fatal(1, "%s:第 %0d 行的 V̂_%0d 讀不到", file_name, n, i);
				answer_membrane.push_back(value);
			end
		end
		$fclose(fd);
	endtask

	// ===============================================================
	// 3 比對
	// ===============================================================
	longint cycle       = 0;
	int     check_count = 0;
	int     error_count = 0;
	int     sample_index;

	// 這筆樣本的狀態
	int     accepted_count;       // 網路已經收下幾筆(比對 1 的 i)
	bit     check_after_last;     // 上一拍收下最後一筆:這一拍 sample_done 要是 0
	bit     sample_done_seen;     // sample_done 變過 1
	int     update_done_count;    // 數到的 update_done 次數
	record_t record_bits;         // 收到一半的那一筆
	int     record_word_index;    // 這一筆收到第幾個字
	int     received_count;       // 收到幾筆一般更新
	longint last_number;          // 上一筆一般更新的編號(-1:還沒收到)
	bit     numbers_from_zero;    // 收到的編號剛好是 0、1、2…
	bit     trailer_received;
	longint trailer_updates;
	longint trailer_drops;
	// 上一拍 out_valid = 1 卻沒被收
	bit                    previous_held = 0;
	logic [WORD_WIDTH-1:0] previous_data = '0;
	logic                  previous_last = 0;
	// 統計(印在總結行)
	int     input_check_count  = 0;
	int     record_check_count = 0;
	int     total_received     = 0;
	int     total_dropped      = 0;

	function automatic void report_error(string message);
		if (error_count < MAX_PRINTED) $display("MISMATCH cycle=%0d sample=%0d input=%s %s", cycle, sample_index, input_name, message);
		error_count++;
	endfunction

	function automatic void expect_true(bit condition, string message);
		check_count++;
		if (!condition) report_error(message);
	endfunction

	function automatic void reset_sample_state();
		accepted_count    = 0;
		check_after_last  = 0;
		sample_done_seen  = 0;
		update_done_count = 0;
		record_bits       = '0;
		record_word_index = 0;
		received_count    = 0;
		last_number       = -1;
		numbers_from_zero = 1;
		trailer_received  = 0;
		trailer_updates   = 0;
		trailer_drops     = 0;
		previous_held     = 0;
	endfunction

	function automatic logic [SLOT_WIDTH-1:0] record_slot(record_t record, int slot);
		return record[slot*SLOT_WIDTH +: SLOT_WIDTH];
	endfunction

	// 比對 1:網路收下的這一筆跟輸入檔第 accepted_count 筆換算的值。讀網路例化的 port(dut.net.in_*),
	// 不讀 BoardChain 裡接過去之前的線:接線接錯才看得到。last 不是網路的 port,讀 µs 換 ms 拆出來的 net_in_last
	function automatic void check_net_input();
		logic [EVENT_WIDTH-1:0] word;
		longint unsigned        time_us;
		int                     expected_x, expected_y, expected_c;
		logic [TIME_WIDTH-1:0]  expected_t;
		bit                     expected_last;
		if (accepted_count >= input_words.size()) begin
			report_error($sformatf("網路收下第 %0d 筆,輸入只有 %0d 筆", accepted_count, input_words.size()));
			return;
		end
		word          = input_words[accepted_count];
		time_us       = longint'(word[TIME_US_WIDTH-1:0]);
		expected_x    = int'(word[46 +: 11]);
		expected_y    = int'(word[35 +: 11]);
		expected_c    = int'(word[34]);
		expected_t    = TIME_WIDTH'(time_us / 1000);
		expected_last = (accepted_count == input_words.size() - 1);
		input_check_count++;
		// 座標整個 11 位元比:超出網路輸入範圍的座標(上層保證不會有)也會錯
		expect_true(!$isunknown({dut.net.in_x, dut.net.in_y, dut.net.in_channel, dut.net.in_time})
		            && int'(dut.net.in_x) == expected_x && int'(dut.net.in_y) == expected_y
		            && int'(dut.net.in_channel) == expected_c && dut.net.in_time === expected_t,
		            $sformatf("比對 1 第 %0d 筆:expected (x,y,c,t)=(%0d,%0d,%0d,%0d) actual=(%0d,%0d,%0d,%0d)", accepted_count,
		                      expected_x, expected_y, expected_c, expected_t,
		                      dut.net.in_x, dut.net.in_y, dut.net.in_channel, dut.net.in_time));
		expect_true(dut.net_in_last === expected_last,
		            $sformatf("比對 1 第 %0d 筆 last:expected=%0b actual=%b", accepted_count, expected_last, dut.net_in_last));
	endfunction

	// 比對 2:一般更新
	function automatic void check_update_record(record_t record);
		longint number;
		int     expected_v;
		int     actual_v;
		number = longint'({record_slot(record, 2), record_slot(record, 1)});
		record_check_count++;
		if (number != received_count) numbers_from_zero = 0;
		expect_true(number > last_number, $sformatf("編號 %0d 不比上一筆 %0d 大", number, last_number));
		last_number = number;
		received_count++;
		if (number >= answer_time.size()) begin
			report_error($sformatf("編號 %0d 超出答案的 %0d 行", number, answer_time.size()));
			return;
		end
		expect_true(record_slot(record, 0) === SLOT_WIDTH'(answer_time[number]),
		            $sformatf("編號 %0d 的 t:expected=%0d actual=%0d", number, answer_time[number], record_slot(record, 0)));
		for (int i = 0; i < FC_OUT_NEURONS; i++) begin
			expected_v = answer_membrane[number * FC_OUT_NEURONS + i];
			actual_v   = int'($signed(record_slot(record, 3 + i)));
			expect_true(actual_v == expected_v, $sformatf("編號 %0d 的 V̂_%0d:expected=%0d actual=%0d", number, i, expected_v, actual_v));
		end
		for (int slot = RECORD_SLOTS; slot < RECORD_WORDS * SLOTS_PER_WORD; slot++) begin
			expect_true(record_slot(record, slot) === '0, $sformatf("編號 %0d 第 %0d 格補的不是 0:%h", number, slot, record_slot(record, slot)));
		end
	endfunction

	// 比對 2:結尾
	function automatic void check_trailer_record(record_t record);
		trailer_received = 1;
		trailer_updates  = longint'({record_slot(record, 1), record_slot(record, 0)});
		trailer_drops    = longint'({record_slot(record, 3), record_slot(record, 2)});
		for (int slot = 4; slot < RECORD_WORDS * SLOTS_PER_WORD; slot++) begin
			expect_true(record_slot(record, slot) === '0, $sformatf("結尾第 %0d 格不是 0:%h", slot, record_slot(record, slot)));
		end
		expect_true(trailer_updates == answer_time.size(),
		            $sformatf("結尾的更新次數 %0d,答案 %0d 行", trailer_updates, answer_time.size()));
		expect_true(trailer_updates == update_done_count,
		            $sformatf("結尾的更新次數 %0d,數到的 update_done %0d 次", trailer_updates, update_done_count));
		expect_true(received_count + trailer_drops == trailer_updates,
		            $sformatf("收到 %0d 筆 + 丟 %0d 筆,更新次數 %0d", received_count, trailer_drops, trailer_updates));
		expect_true(accepted_count == input_words.size(),
		            $sformatf("收到結尾時網路收下 %0d 筆,輸入 %0d 筆", accepted_count, input_words.size()));
	endfunction

	// DMA 收下一個字
	function automatic void receive_word(logic [WORD_WIDTH-1:0] data, logic last);
		if (trailer_received) begin
			report_error($sformatf("結尾之後又收到字 %h", data));
			return;
		end
		record_bits[record_word_index*WORD_WIDTH +: WORD_WIDTH] = data;
		if (last === 1'b1) begin
			expect_true(record_word_index == RECORD_WORDS - 1,
			            $sformatf("out_last 在一筆的第 %0d 個字,一筆 %0d 個字", record_word_index, RECORD_WORDS));
			check_trailer_record(record_bits);
			record_word_index = 0;
		end else if (record_word_index == RECORD_WORDS - 1) begin
			check_update_record(record_bits);
			record_word_index = 0;
		end else begin
			record_word_index++;
		end
	endfunction

	// 取樣完的這一拍。ready 是這拍給的 out_ready
	function automatic void check_cycle(logic ready);
		bit net_accept;
		expect_true(!$isunknown({out_valid, dut.sample_done, dut.net_update_done}),
		            $sformatf("out_valid=%b sample_done=%b update_done=%b 有 X", out_valid, dut.sample_done, dut.net_update_done));

		// 判斷跑完:先用前面的拍子收下的筆數判斷,再算這一拍收下的
		if (dut.sample_done === 1'b1) begin
			expect_true(accepted_count == input_words.size(),
			            $sformatf("sample_done=1,網路只收下 %0d 筆,輸入 %0d 筆", accepted_count, input_words.size()));
			expect_true(dut.net_update_done !== 1'b1, "sample_done=1 這一拍還有 update_done");
		end
		if (check_after_last) begin
			expect_true(dut.sample_done === 1'b0, "收下最後一筆的下一拍 sample_done=1");
			check_after_last = 0;
		end
		if (sample_done_seen) expect_true(dut.sample_done === 1'b1, "sample_done 變 1 之後又掉回 0");
		if (dut.sample_done === 1'b1) sample_done_seen = 1;

		net_accept = (dut.net.in_valid === 1'b1) && (dut.net.in_ready === 1'b1);
		if (net_accept) begin
			check_net_input();
			if (accepted_count == input_words.size() - 1) check_after_last = 1;
			accepted_count++;
		end
		if (dut.net_update_done === 1'b1) update_done_count++;

		// AXI:沒被收的字下一拍不能掉、不能變。結尾之後不再送
		if (trailer_received) expect_true(out_valid === 1'b0, $sformatf("結尾之後 out_valid=1:%h last=%b", out_data, out_last));
		if (previous_held) begin
			expect_true(out_valid === 1'b1, "上一拍沒被收,這一拍 out_valid=0");
			expect_true(out_data === previous_data && out_last === previous_last,
			            $sformatf("上一拍沒被收,這一拍內容變了:%h last=%b -> %h last=%b", previous_data, previous_last, out_data, out_last));
		end
		if (out_valid === 1'b1 && ready) receive_word(out_data, out_last);
		previous_held = (out_valid === 1'b1) && !ready;
		previous_data = out_data;
		previous_last = out_last;
	endfunction

	// ===============================================================
	// 4 一拍
	// ===============================================================
	task automatic step(input logic drive_rst_n, input logic drive_start);
		logic                  sampled_enable;
		logic [ADDR_WIDTH-1:0] sampled_addr;
		logic                  drive_ready;

		@(negedge clk);
		rst_n       = drive_rst_n;
		start       = drive_start;
		drive_ready = drive_rst_n ? ready_now() : 1'b0;
		out_ready   = drive_ready;
		#1;
		sampled_enable = bram_enable;
		sampled_addr   = bram_addr;
		if (drive_rst_n) check_cycle(drive_ready);

		@(posedge clk);
		#1;
		if (sampled_enable === 1'b1) read_register = memory[sampled_addr];
		cycle++;
	endtask

	// ===============================================================
	// 5 一筆樣本
	// ===============================================================
	task automatic run_sample(string input_file, string answer_file);
		longint start_cycle;
		longint deadline;
		longint unsigned first_time_us;
		longint unsigned last_time_us;
		int     tail_left;

		read_input(input_file);
		read_answer(answer_file);
		reset_sample_state();
		reset_driver();

		// reset 期間寫 BRAM(PS 的步驟 1、2),沒用到的格子填隨機值
		for (int address = 0; address < DEPTH; address++) begin
			memory[address] = (address < input_words.size()) ? input_words[address] : {$urandom(), $urandom()};
		end
		read_register = {$urandom(), $urandom()};
		event_count   = ADDR_WIDTH'(input_words.size());
		cycles_per_us = 8'(CYCLES_PER_US);
		repeat (3) step(1'b0, 1'b0);

		// 放開 reset,下一拍 start 0 → 1
		step(1'b1, 1'b0);
		start_cycle   = cycle;
		first_time_us = longint'(input_words[0][TIME_US_WIDTH-1:0]);
		last_time_us  = longint'(input_words[input_words.size()-1][TIME_US_WIDTH-1:0]);
		deadline      = start_cycle + longint'(last_time_us - first_time_us) * CYCLES_PER_US + TIMEOUT_CYCLES;
		while (!trailer_received) begin
			if (cycle > deadline) begin
				report_error($sformatf("逾時:網路收下 %0d / %0d 筆,收到 %0d 筆更新,沒收到結尾", accepted_count,
				                       input_words.size(), received_count));
				break;
			end
			step(1'b1, 1'b1);
		end
		tail_left = TAIL_CYCLES;
		while (tail_left > 0) begin
			step(1'b1, 1'b1);
			tail_left--;
		end
		if (trailer_received) check_mode(received_count, int'(trailer_drops), int'(trailer_updates), numbers_from_zero);
		total_received += received_count;
		total_dropped  += int'(trailer_drops);
		$display("sample=%0d input=%s accepted=%0d received=%0d dropped=%0d updates=%0d answer=%0d cycles=%0d",
		         sample_index, input_name, accepted_count, received_count, trailer_drops, trailer_updates,
		         answer_time.size(), cycle - start_cycle);
	endtask

	function automatic string parameter_text();
		return $sformatf({"IN_CHANNELS=%0d IN_ROWS=%0d IN_COLS=%0d ",
		                  "CONV1_OUT_CHANNELS=%0d CONV1_KERNEL_SIZE=%0d CONV1_STRIDE=%0d CONV1_PADDING=%0d ",
		                  "CONV1_MEMBRANE_INT_WIDTH=%0d CONV1_DECAY_TABLE_DEPTH=%0d CONV1_FIFO_DEPTH=%0d ",
		                  "CONV2_OUT_CHANNELS=%0d CONV2_KERNEL_SIZE=%0d CONV2_STRIDE=%0d CONV2_PADDING=%0d ",
		                  "CONV2_MEMBRANE_INT_WIDTH=%0d CONV2_DECAY_TABLE_DEPTH=%0d CONV2_FIFO_DEPTH=%0d ",
		                  "FC_OUT_NEURONS=%0d FC_NEURONS_PER_ROW=%0d FC_MEMBRANE_INT_WIDTH=%0d FC_DECAY_TABLE_DEPTH=%0d ",
		                  "FC_FIFO_DEPTH=%0d ",
		                  "TIME_WIDTH=%0d WEIGHT_WIDTH=%0d MEMBRANE_FRAC_WIDTH=%0d DECAY_FRAC_WIDTH=%0d ",
		                  "ROUND=%0d SATURATE=%0d READ_LATENCY=%0d COMPUTE_LATENCY=%0d OVERLAP=%0d ",
		                  "STALE_CLEAR=%0d SCAN_CELLS_PER_TICK=%0d CYCLES_PER_US=%0d SAMPLE_COUNT=%0d"},
		                 IN_CHANNELS, IN_ROWS, IN_COLS,
		                 CONV1_OUT_CHANNELS, CONV1_KERNEL_SIZE, CONV1_STRIDE, CONV1_PADDING,
		                 CONV1_MEMBRANE_INT_WIDTH, CONV1_DECAY_TABLE_DEPTH, CONV1_FIFO_DEPTH,
		                 CONV2_OUT_CHANNELS, CONV2_KERNEL_SIZE, CONV2_STRIDE, CONV2_PADDING,
		                 CONV2_MEMBRANE_INT_WIDTH, CONV2_DECAY_TABLE_DEPTH, CONV2_FIFO_DEPTH,
		                 FC_OUT_NEURONS, FC_NEURONS_PER_ROW, FC_MEMBRANE_INT_WIDTH, FC_DECAY_TABLE_DEPTH,
		                 FC_FIFO_DEPTH,
		                 TIME_WIDTH, WEIGHT_WIDTH, MEMBRANE_FRAC_WIDTH, DECAY_FRAC_WIDTH,
		                 ROUND, SATURATE, READ_LATENCY, COMPUTE_LATENCY, OVERLAP,
		                 STALE_CLEAR, SCAN_CELLS_PER_TICK, CYCLES_PER_US, SAMPLE_COUNT);
	endfunction

	// 跑清單的前 SAMPLE_COUNT 筆,印總結行:參數 NAME=value 開頭,ALL PASS / FAIL 結尾(run_tb_board_chain.tcl 照這個格式找)
	task automatic run_all();
		string input_names [$];
		string answer_names [$];
		read_case_list(input_names, answer_names);
		for (sample_index = 0; sample_index < SAMPLE_COUNT; sample_index++) begin
			run_sample(input_names[sample_index], answer_names[sample_index]);
		end
		$display("%s: sample_count=%0d input_check_count=%0d record_check_count=%0d received=%0d dropped=%0d check_count=%0d error_count=%0d %s",
		         parameter_text(), SAMPLE_COUNT, input_check_count, record_check_count, total_received, total_dropped,
		         check_count, error_count, (error_count == 0 && SAMPLE_COUNT > 0) ? "ALL PASS" : "FAIL");
		$finish;
	endtask
