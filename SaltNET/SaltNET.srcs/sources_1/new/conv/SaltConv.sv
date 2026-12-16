`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: SaltConv
// Description:
//   事件驅動 Conv 層。設計依據見 docs/SNN/Plan/SaltConv-Spec/ 各 Part 的 spec,
//   管線的推導、資料流程圖、逐拍例子見 docs/SNN/Concept/電路/SaltConv管線.md。
//   名稱用描述性完整拼字,行尾註解標 Concept 文件的數學符號。
//
//   讀位址送出後 READ_LATENCY(R)拍資料才出來;COMPUTE_LATENCY(C)= 2 時計算再分兩級(SaltConv管線.md 第 3 節)。
//   讀位址送出後第 p 拍,這個 o_c 在「管線位置 p」(p = 1..L,L = R + C - 1):
//     位置 R 是計算第 1 級(讀出的資料在這一拍出來),位置 L 是計算第 2 級(寫回、送 fire);C = 1 時兩個是同一個。
//   OVERLAP = 0:前一個 o_c 到位置 L 才送下一個 o_c 的讀位址,一個 o_c 占 (L-1) + max(1, k) 拍。
//   OVERLAP = 1:每拍都送下一個 o_c 的讀位址;位置 L 的 o_c 送不完時整條管線停住,一個 o_c 占 max(1, k) 拍。
//   L = 1(R = C = 1)時兩種是同一個電路。k 是這個 o_c fire 的個數(out_ready 一直是 1 時)。
//   OC <= L 時,新事件的 o_c = 0 要等上一筆事件的 o_c = 0 寫回才讀(讀寫衝突,第 6 段)。
//   STALE_CLEAR = 1 時加掃描(conv/StaleScan,第 5 段):輪流讀每一格,太久沒更新的神經元寫 0,處理時間戳記繞回;
//   掃描時事件暫停,等管線空才讀。STALE_CLEAR = 0 時沒有掃描電路,讀位址、讀取開關、清除照原本接。
//
//   檔案照一筆事件的流程由上往下排:
//     0 共用控制:宣告(第 6 段才算出來,前面就要用)
//     1 事件進來:清除、FIFO、事件暫存器
//     2 下一個 o_c 是誰、讀位址
//     3 下一個 o_c 碰到哪些神經元(CandidateGrid)
//     4 管線位置 1..L:每個位置一份那個 o_c 的候選、t、o_c
//     5 讀出、算、寫回:權重、門檻、掃描、NeuronMemory + DecayLookup + NeuronUpdate、掃描的判斷
//     6 送出、做完沒、換不換、空了沒
//   排列規則:變數的宣告跟設定它的邏輯放在同一段;要用到的變數,設定它的那段排在前面。
//   互相依賴的(例如 last_read_out_channel 和 read_out_channel)放同一段,宣告在段首。
//   例外只有第 0 段的控制訊號:要等第 6 段整串算完才知道,第 1 段起就要用。
//////////////////////////////////////////////////////////////////////////////////

module SaltConv #(
	// 輸入座標/通道位寬
	parameter integer X_WIDTH          = 9,
	parameter integer Y_WIDTH          = 9,
	parameter integer IN_CHANNEL_WIDTH = 4,

	// 維度與幾何
	parameter integer IN_CHANNELS  = 2,    // C
	parameter integer OUT_CHANNELS = 16,   // OC
	parameter integer OUT_ROWS     = 64,   // H_out
	parameter integer OUT_COLS     = 64,   // W_out
	parameter integer KERNEL_SIZE  = 3,    // K
	parameter integer STRIDE       = 1,    // S
	parameter integer PADDING      = 1,    // P

	// 時間與資料
	parameter integer TIME_WIDTH          = 16,   // 單位:整數 ms
	parameter integer WEIGHT_WIDTH        = 7,    // b,權重碼位元寬
	parameter integer MEMBRANE_INT_WIDTH  = 9,    // i_V,膜電位暫存器整數位元(含符號位)
	parameter integer MEMBRANE_FRAC_WIDTH = 0,    // f_V,膜電位暫存器小數位元
	parameter integer DECAY_FRAC_WIDTH    = 6,    // f_a,衰減碼小數位元
	parameter integer DECAY_TABLE_DEPTH   = 75,   // Δt_max,衰減表深度

	// 量化行為(兩種都要能合成,由例化端選)
	parameter bit ROUND    = 1,   // 1:round,0:truncate
	parameter bit SATURATE = 1,   // 1:飽和,0:繞回

	// 訓練出來的資料,用 $readmemh 載入
	// 不寫型別:Vivado 不支援 SystemVerilog string 型別參數,也不支援空字串參數(UG901)
	parameter WEIGHT_FILE    = "weight.mem",      // 權重寬字,位址 (o_c,c),每字 KERNEL_SIZE*KERNEL_SIZE*WEIGHT_WIDTH bits
	parameter THRESHOLD_FILE = "threshold.mem",   // 門檻,位址 o_c,每字 MEMBRANE_WIDTH bits 有號
	parameter DECAY_FILE     = "decay.mem",       // 衰減表,位址 Δt-1,每字 DECAY_FRAC_WIDTH bits 無號

	// 輸入 FIFO
	parameter integer FIFO_DEPTH = 16,

	// 管線(SaltConv管線.md 第 3、4 節)
	parameter integer READ_LATENCY    = 1,   // R,送讀位址到資料可用的拍數;2 = 開 BRAM 輸出暫存器
	parameter integer COMPUTE_LATENCY = 1,   // C,計算級數:1 或 2(2 = NeuronUpdate 在 ② 之後切開)
	parameter bit     OVERLAP         = 0,   // 1:o_c 重疊,下一個 o_c 先讀、前一個還在算

	// 時間戳記繞回(docs/SNN/Todo「時間處理 → T3」)
	parameter bit     STALE_CLEAR         = 0,   // 1:掃描神經元記憶體,太久沒更新的寫 0;0:沒有掃描電路
	parameter integer SCAN_CELLS_PER_TICK = 1,   // N,每個刻度掃幾格;STALE_CLEAR = 0 時沒有作用

	// 推導出來的位寬($clog2(1)=0 時至少保留 1 bit)
	localparam integer MEMBRANE_WIDTH    = MEMBRANE_INT_WIDTH + MEMBRANE_FRAC_WIDTH,   // w
	localparam integer OUT_CHANNEL_WIDTH = (OUT_CHANNELS > 1) ? $clog2(OUT_CHANNELS) : 1,
	localparam integer OUT_Y_WIDTH       = (OUT_ROWS > 1) ? $clog2(OUT_ROWS) : 1,
	localparam integer OUT_X_WIDTH       = (OUT_COLS > 1) ? $clog2(OUT_COLS) : 1
)(
	input  logic clk,
	input  logic rst_n,   // active-low,同步釋放;釋放後先把神經元記憶體逐位址清 0,清完才拉高 in_ready

	// 「現在」:網路最新收進的事件時間,頂層給,掃描用來判斷神經元多久沒更新(docs/SNN/Todo「待決事項 → 系統整合」時間戳記繞回)。
	// STALE_CLEAR = 0 時沒有用到
	input  logic [TIME_WIDTH-1:0] current_time,

	// 輸入事件(分離欄位,valid/ready 握手)
	input  logic                        in_valid,
	output logic                        in_ready,
	input  logic [X_WIDTH-1:0]          in_x,
	input  logic [Y_WIDTH-1:0]          in_y,
	input  logic [IN_CHANNEL_WIDTH-1:0] in_channel,
	input  logic [TIME_WIDTH-1:0]       in_time,

	// 輸出事件(分離欄位,valid/ready 握手);conv 接 conv 時直接接下一層同名的 in_ 欄位
	output logic                         out_valid,
	input  logic                         out_ready,
	output logic [OUT_X_WIDTH-1:0]       out_x,         // o_x
	output logic [OUT_Y_WIDTH-1:0]       out_y,         // o_y
	output logic [OUT_CHANNEL_WIDTH-1:0] out_channel,   // o_c
	output logic [TIME_WIDTH-1:0]        out_time,

	// 空了:這一拍裡面沒有事件,也沒有東西正在送出(串通 PS-PL Part 3 空了port);組合邏輯,給上層判斷跑完
	output logic idle
);

	// 跟 CandidateGrid 的 localparam 同一套公式,port 位寬要對上才能接
	localparam integer AXIS_BANK_COUNT   = (KERNEL_SIZE + STRIDE - 1) / STRIDE;                  // M = ceil(K/S),每軸的 bank 數
	localparam integer ROW_SLOTS         = (OUT_ROWS + AXIS_BANK_COUNT - 1) / AXIS_BANK_COUNT;   // G_y
	localparam integer COL_SLOTS         = (OUT_COLS + AXIS_BANK_COUNT - 1) / AXIS_BANK_COUNT;   // G_x
	localparam integer BANK_DEPTH        = OUT_CHANNELS * ROW_SLOTS * COL_SLOTS;
	localparam integer BANK_ADDR_WIDTH   = (BANK_DEPTH > 1) ? $clog2(BANK_DEPTH) : 1;
	localparam integer TAP_WIDTH         = (KERNEL_SIZE > 1) ? $clog2(KERNEL_SIZE) : 1;
	localparam integer BANK_INDEX_WIDTH  = (AXIS_BANK_COUNT > 1) ? $clog2(AXIS_BANK_COUNT) : 1;
	localparam integer KERNEL_WORD_WIDTH = KERNEL_SIZE * KERNEL_SIZE * WEIGHT_WIDTH;
	localparam integer NEURON_WORD_WIDTH = TIME_WIDTH + MEMBRANE_WIDTH;                                 // 神經元記憶體一格 {t_last, V̂}
	localparam integer EVENT_WIDTH       = TIME_WIDTH + IN_CHANNEL_WIDTH + Y_WIDTH + X_WIDTH;   // FIFO 一格 {t, c, y, x}
	localparam integer PIPELINE_DEPTH    = READ_LATENCY + COMPUTE_LATENCY - 1;                  // L,計算第 2 級的位置

	// ===============================================================
	// 0 共用控制:第 6 段算,第 1 段起就要用
	// ===============================================================
	logic stall;            // 位置 L 的 o_c 這一拍送不完:整條管線停住
	logic read_next_oc;     // 這一拍送下一個 o_c 的讀位址
	logic take_new_event;   // 送的是新事件的 o_c = 0,從 FIFO 拿出最前面那筆

	// ===============================================================
	// 1 事件進來
	// ===============================================================
	// reset 釋放後先把神經元記憶體清 0;所有 bank 同一拍清同一個位址,計數器只有一份
	logic                       clearing;   // 還在清
	logic [BANK_ADDR_WIDTH-1:0] clear_addr;

	NeuronMemoryClear #(
		.BANK_DEPTH(BANK_DEPTH)
	) neuron_memory_clear (
		.clk       (clk),
		.rst_n     (rst_n),
		.clearing  (clearing),
		.clear_addr(clear_addr)
	);

	// 輸入 FIFO(FWFT:最前面那筆不用拿走就看得到)
	logic                   fifo_write_ready;
	logic                   fifo_read_valid;
	logic [EVENT_WIDTH-1:0] fifo_read_data;
	logic                   fifo_empty;   // FIFO 裡一筆都沒有(串通 PS-PL Part 4 結果送出 加)

	// 清除期間不收事件:in_ready 拉 0,wr_valid 也要擋,不然 FIFO 照樣收
	assign in_ready = fifo_write_ready && !clearing;

	EventFIFO #(
		.DATA_WIDTH(EVENT_WIDTH),
		.DEPTH     (FIFO_DEPTH)
	) event_fifo (
		.clk     (clk),
		.rst_n   (rst_n),
		.wr_valid(in_valid && !clearing),
		.wr_ready(fifo_write_ready),
		.wr_data ({in_time, in_channel, in_y, in_x}),
		.rd_valid(fifo_read_valid),
		.rd_ready(take_new_event),
		.rd_data (fifo_read_data),
		.empty   (fifo_empty)
	);

	// FIFO 最前面那筆
	logic [X_WIDTH-1:0]          fifo_x;
	logic [Y_WIDTH-1:0]          fifo_y;
	logic [IN_CHANNEL_WIDTH-1:0] fifo_channel;
	logic [TIME_WIDTH-1:0]       fifo_time;

	assign {fifo_time, fifo_channel, fifo_y, fifo_x} = fifo_read_data;

	// 事件暫存器:正在送讀位址的那筆。換事件那一拍,FIFO 最前面已經是下一筆,舊事件的 t 和 (x, y, c) 要自己留著
	// (管線位置上的 o_c 各自帶 t,見第 4 段)
	logic [X_WIDTH-1:0]          event_x;
	logic [Y_WIDTH-1:0]          event_y;
	logic [IN_CHANNEL_WIDTH-1:0] event_channel;
	logic [TIME_WIDTH-1:0]       event_time;

	always_ff @(posedge clk) begin
		if (take_new_event) begin
			event_x       <= fifo_x;
			event_y       <= fifo_y;
			event_channel <= fifo_channel;
			event_time    <= fifo_time;
		end
	end

	// ===============================================================
	// 2 下一個 o_c 是誰、讀位址(下一個 o_c 是誰只看暫存器和 FIFO;讀取開關見下面)
	// ===============================================================
	// 上一次送讀位址的 o_c、下一個 o_c:下一個 = 上一次 + 1(或新事件的 0),送讀位址時 上一次 ← 下一個
	logic [OUT_CHANNEL_WIDTH-1:0] last_read_out_channel;
	logic [OUT_CHANNEL_WIDTH-1:0] read_out_channel;

	logic next_from_fifo;      // 下一個 o_c 是 FIFO 最前面那筆事件的 o_c = 0
	logic next_oc_available;   // 下一個 o_c 有東西可做
	logic event_all_read;      // 事件暫存器那筆的 o_c 都送過讀位址了(空了沒用,第 6 段)

	// 上一次是 OC-1:下一個是 FIFO 那筆事件的 o_c = 0;否則是同一筆事件的 o_c + 1
	assign next_from_fifo    = (last_read_out_channel == OUT_CHANNEL_WIDTH'(OUT_CHANNELS - 1));
	// 跟 next_from_fifo 同一條線:上一次送的是最後一個 o_c,就沒有還沒讀的 o_c(reset 後也是)
	assign event_all_read    = next_from_fifo;
	// 下一個 oc 可不可用看: 是不是同一筆事件的 oc + 1 (!next_from_fifo) 如果不是就看 fifo 拿不拿的了 (fifo_read_valid)
	assign next_oc_available = !next_from_fifo || fifo_read_valid;

	// 下一個 o_c 要讀的那筆:新事件用 FIFO 最前面那筆,否則用事件暫存器
	logic [X_WIDTH-1:0]          read_x;
	logic [Y_WIDTH-1:0]          read_y;
	logic [IN_CHANNEL_WIDTH-1:0] read_channel;
	logic [TIME_WIDTH-1:0]       read_time;

	assign read_x           = next_from_fifo ? fifo_x : event_x;
	assign read_y           = next_from_fifo ? fifo_y : event_y;
	assign read_channel     = next_from_fifo ? fifo_channel : event_channel;
	assign read_time        = next_from_fifo ? fifo_time : event_time;
	assign read_out_channel = next_from_fifo ? '0 : OUT_CHANNEL_WIDTH'(last_read_out_channel + 1'b1);

	// 讀取開關:送下一個 o_c 的讀位址那拍才讀;管線往後推那拍,讀出第二級起才跟著推。
	// 讀出暫存器跟管線位置同一組條件移動,第 k 級永遠是位置 k+1 那個 o_c 的資料
	logic read_enable;
	logic read_shift_enable;   // 讀出第二級起往後推的開關

	assign read_enable       = read_next_oc;
	assign read_shift_enable = !stall;

	// reset 後當成上一次送讀位址的是一筆事件的最後一個 o_c(OC-1),第一個 o_c 就從 FIFO 拿
	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			last_read_out_channel <= OUT_CHANNEL_WIDTH'(OUT_CHANNELS - 1);
		end else if (read_next_oc) begin
			last_read_out_channel <= read_out_channel;
		end
	end

	// ===============================================================
	// 3 下一個 o_c 碰到哪些神經元
	// ===============================================================
	logic                        grid_valid     [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];
	logic [BANK_ADDR_WIDTH-1:0]  grid_bank_addr [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];
	logic [OUT_Y_WIDTH-1:0]      grid_out_y     [0:AXIS_BANK_COUNT-1];   // 照列,第 r_y 列一份
	logic [OUT_X_WIDTH-1:0]      grid_out_x     [0:AXIS_BANK_COUNT-1];   // 照行,第 r_x 行一份
	logic [TAP_WIDTH-1:0]        grid_tap_y     [0:AXIS_BANK_COUNT-1];
	logic [TAP_WIDTH-1:0]        grid_tap_x     [0:AXIS_BANK_COUNT-1];
	logic [BANK_INDEX_WIDTH-1:0] grid_top_row_bank;
	logic [BANK_INDEX_WIDTH-1:0] grid_left_col_bank;

	CandidateGrid #(
		.X_WIDTH     (X_WIDTH),
		.Y_WIDTH     (Y_WIDTH),
		.OUT_CHANNELS(OUT_CHANNELS),
		.OUT_ROWS    (OUT_ROWS),
		.OUT_COLS    (OUT_COLS),
		.KERNEL_SIZE (KERNEL_SIZE),
		.STRIDE      (STRIDE),
		.PADDING     (PADDING)
	) candidate_grid (
		.in_y         (read_y),
		.in_x         (read_x),
		.out_channel  (read_out_channel),
		.valid        (grid_valid),
		.bank_addr    (grid_bank_addr),
		.out_y        (grid_out_y),
		.out_x        (grid_out_x),
		.tap_y        (grid_tap_y),
		.tap_x        (grid_tap_x),
		.top_row_bank (grid_top_row_bank),
		.left_col_bank(grid_left_col_bank)
	);

	// ===============================================================
	// 4 管線位置 1..L:讀出的資料 R 拍後才出來,候選、t、o_c 跟著讀位址往後走,在位置 R、L 跟資料對齊
	// ===============================================================
	// 沒停住的拍子整排往後推一格,位置 1 放這一拍送讀位址的 o_c(沒送就是空的);停住時全部不動。
	// 位置 R 用 tap 選權重、t 算 Δt;位置 L 用其他的:寫回、門檻、挑 fire、送出,停住期間清剩下的 fire 也用這一份
	logic                         pipe_valid               [1:PIPELINE_DEPTH];   // 這個位置有 o_c
	logic [OUT_CHANNEL_WIDTH-1:0] pipe_channel             [1:PIPELINE_DEPTH];   // o_c
	logic [TIME_WIDTH-1:0]        pipe_time                [1:PIPELINE_DEPTH];   // t
	logic                         pipe_candidate_valid     [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];
	logic [BANK_ADDR_WIDTH-1:0]   pipe_bank_addr           [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];
	logic [OUT_Y_WIDTH-1:0]       pipe_out_y               [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1];
	logic [OUT_X_WIDTH-1:0]       pipe_out_x               [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1];
	logic [TAP_WIDTH-1:0]         pipe_tap_y               [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1];
	logic [TAP_WIDTH-1:0]         pipe_tap_x               [1:PIPELINE_DEPTH][0:AXIS_BANK_COUNT-1];
	logic [BANK_INDEX_WIDTH-1:0]  pipe_top_row_bank        [1:PIPELINE_DEPTH];
	logic [BANK_INDEX_WIDTH-1:0]  pipe_left_col_bank       [1:PIPELINE_DEPTH];
	logic                         pipe_held;   // 上一拍停住:每個位置上的 o_c 跟上一拍相同

	always_ff @(posedge clk) begin
		if (!stall) begin
			pipe_channel[1]         <= read_out_channel;
			pipe_time[1]            <= read_time;
			pipe_candidate_valid[1] <= grid_valid;
			pipe_bank_addr[1]       <= grid_bank_addr;
			pipe_out_y[1]           <= grid_out_y;
			pipe_out_x[1]           <= grid_out_x;
			pipe_tap_y[1]           <= grid_tap_y;
			pipe_tap_x[1]           <= grid_tap_x;
			pipe_top_row_bank[1]    <= grid_top_row_bank;
			pipe_left_col_bank[1]   <= grid_left_col_bank;
			for (int position = 2; position <= PIPELINE_DEPTH; position++) begin
				pipe_channel[position]         <= pipe_channel[position-1];
				pipe_time[position]            <= pipe_time[position-1];
				pipe_candidate_valid[position] <= pipe_candidate_valid[position-1];
				pipe_bank_addr[position]       <= pipe_bank_addr[position-1];
				pipe_out_y[position]           <= pipe_out_y[position-1];
				pipe_out_x[position]           <= pipe_out_x[position-1];
				pipe_tap_y[position]           <= pipe_tap_y[position-1];
				pipe_tap_x[position]           <= pipe_tap_x[position-1];
				pipe_top_row_bank[position]    <= pipe_top_row_bank[position-1];
				pipe_left_col_bank[position]   <= pipe_left_col_bank[position-1];
			end
		end
	end

	always_ff @(posedge clk or negedge rst_n) begin
		if (!rst_n) begin
			for (int position = 1; position <= PIPELINE_DEPTH; position++) begin
				pipe_valid[position] <= 1'b0;
			end
			pipe_held <= 1'b0;
		end else begin
			pipe_held <= stall;
			if (!stall) begin
				pipe_valid[1] <= read_next_oc;
				for (int position = 2; position <= PIPELINE_DEPTH; position++) begin
					pipe_valid[position] <= pipe_valid[position-1];
				end
			end
		end
	end

	// 剛到的那一拍:停住的拍子位置上還是同一個 o_c,不算剛到
	logic compute_cycle;   // 位置 L 的 o_c 剛到:讀出的資料(C = 2 時是切點暫存器)是它的,算、寫回、挑 s

	assign compute_cycle = pipe_valid[PIPELINE_DEPTH] && !pipe_held;

	// 管線位置 1..L 都沒有 o_c:事件讀出的格子都寫回了,位置 L 也沒有停住。掃描(第 5 段)跟空了沒(第 6 段)用
	logic pipeline_empty;

	always_comb begin
		pipeline_empty = 1'b1;
		for (int position = 1; position <= PIPELINE_DEPTH; position++) begin
			if (pipe_valid[position]) begin
				pipeline_empty = 1'b0;
			end
		end
	end

	// ===============================================================
	// 5 讀出、算、寫回
	// ===============================================================
	// 權重:讀下一個 o_c 的 (o_c, c);每個 bank 在下面的 generate 區塊裡用位置 R 那個 o_c 的 tap 選
	// (C = 2 時選好的權重碼存進切點暫存器)
	logic [KERNEL_WORD_WIDTH-1:0] kernel_word;

	WeightMemory #(
		.IN_INDEX_WIDTH(IN_CHANNEL_WIDTH),
		.IN_COUNT      (IN_CHANNELS),
		.OUT_COUNT     (OUT_CHANNELS),
		.WORD_WIDTH    (KERNEL_WORD_WIDTH),
		.READ_LATENCY  (READ_LATENCY),
		.WEIGHT_FILE   (WEIGHT_FILE)
	) weight_memory (
		.clk         (clk),
		.read_enable (read_enable),
		.shift_enable(read_shift_enable),
		.out_index   (read_out_channel),   // o_c
		.in_index    (read_channel),       // c
		.read_word   (kernel_word)         // q[o_c,c]
	);

	// 門檻:每個 o_c 一個,載入後是常數,依 o_c 選
	logic signed [MEMBRANE_WIDTH-1:0] thresholds [0:OUT_CHANNELS-1];

	initial begin
		$readmemh(THRESHOLD_FILE, thresholds);
	end

	// 掃描(STALE_CLEAR = 1):刻度、掃描位址、讓事件暫停;所有 bank 同一拍掃同一格。
	// 寫 0 共用 reset 清除那條路徑:清除位址在 reset 清除中用 clear_addr,否則用掃描位址
	logic                       scan_hold;         // 擋住事件的讀(第 6 段)
	logic                       scan_read;         // 這一拍所有 bank 讀 scan_addr
	logic                       scan_word_valid;   // 這一拍讀出的是 scan_addr 那一格
	logic                       scan_clear;        // 這一拍判斷要清的 bank 寫 0
	logic [BANK_ADDR_WIDTH-1:0] scan_addr;
	logic [BANK_ADDR_WIDTH-1:0] neuron_clear_addr;   // 每個 bank 的 NeuronMemory 清除位址

	if (STALE_CLEAR) begin : stale_scan_control
		StaleScan #(
			.TIME_WIDTH    (TIME_WIDTH),
			.BANK_DEPTH    (BANK_DEPTH),
			.CELLS_PER_TICK(SCAN_CELLS_PER_TICK),
			.READ_LATENCY  (READ_LATENCY)
		) stale_scan (
			.clk            (clk),
			.rst_n          (rst_n),
			.clearing       (clearing),
			.current_time   (current_time),
			.pipeline_empty (pipeline_empty),
			.scan_hold      (scan_hold),
			.scan_read      (scan_read),
			.scan_word_valid(scan_word_valid),
			.scan_clear     (scan_clear),
			.scan_addr      (scan_addr)
		);

		assign neuron_clear_addr = clearing ? clear_addr : scan_addr;
	end else begin : no_stale_scan_control
		assign scan_hold         = 1'b0;
		assign scan_read         = 1'b0;
		assign scan_word_valid   = 1'b0;
		assign scan_clear        = 1'b0;
		assign scan_addr         = '0;
		assign neuron_clear_addr = clear_addr;
	end

	// 每個 bank 一份:權重選 tap、NeuronMemory(打包 {t_last, V̂})+ DecayLookup + NeuronUpdate、掃描的判斷
	// 讀:下一個 o_c(第 3 段的 grid_*);寫:位置 L 的 o_c(第 4 段的 pipe_*),只在算的那一拍
	logic spike [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];

	for (genvar row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin : row_banks
		for (genvar col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin : col_banks
			// 權重碼:用位置 R 的 (k_y, k_x) 從 kernel 寬字選出 tap k_y*K + k_x(寬字排列見 conv候選與bank位址.md 第 4 節)。
			// tap 照軸各一份(跟 CandidateGrid 相同),這個 bank 用第 row_bank 列的 k_y、第 col_bank 行的 k_x。
			// K 不是 2 的次方時 tap 可能大於 K-1(這種候選的 valid 一定是 0),這時給 0,不去選寬字範圍外的 bit。
			// 這個檢查不能拿掉:拿掉後合成反而多 LUT(K=3、M=2 單獨合成 84 → 98),
			// tap 超出範圍的組合從常數 0 變成選到別的 tap 或超出寬字(Vivado 當 X 處理),選擇邏輯變大。
			logic        [TAP_WIDTH-1:0]    tap_y;         // k_y
			logic        [TAP_WIDTH-1:0]    tap_x;         // k_x
			logic signed [WEIGHT_WIDTH-1:0] weight_code;   // q[o_c,c,k_y,k_x]

			assign tap_y       = pipe_tap_y[READ_LATENCY][row_bank];
			assign tap_x       = pipe_tap_x[READ_LATENCY][col_bank];
			assign weight_code = (tap_y < KERNEL_SIZE && tap_x < KERNEL_SIZE)
			                   ? kernel_word[(tap_y * KERNEL_SIZE + tap_x) * WEIGHT_WIDTH +: WEIGHT_WIDTH]
			                   : '0;

			// 神經元記憶體:每格一個字 {t_last, V̂},V̂ 在低位(SaltConv Part 4 神經元記憶體與清除 spec)。
			// 讀取開關、讀位址、清除由下面的掃描判斷決定(STALE_CLEAR = 0 時照原本接),跟讀出的值互相依賴,宣告放這裡
			logic        [NEURON_WORD_WIDTH-1:0] read_word;
			logic signed [MEMBRANE_WIDTH-1:0]    membrane;       // 讀出的 V̂
			logic        [TIME_WIDTH-1:0]        last_time;      // 讀出的 t_last
			logic signed [MEMBRANE_WIDTH-1:0]    new_membrane;   // 算出的 V̂_new
			logic                                bank_read_enable;
			logic        [BANK_ADDR_WIDTH-1:0]   bank_read_addr;
			logic                                bank_clearing;   // reset 清除中,或掃描要清這個 bank 的 scan_addr

			NeuronMemory #(
				.DEPTH       (BANK_DEPTH),
				.WORD_WIDTH  (NEURON_WORD_WIDTH),
				.READ_LATENCY(READ_LATENCY)
			) neuron_memory (
				.clk         (clk),
				.clearing    (bank_clearing),
				.clear_addr  (neuron_clear_addr),
				.read_enable (bank_read_enable),
				.shift_enable(read_shift_enable),
				.read_addr   (bank_read_addr),
				.read_word   (read_word),
				// NeuronUpdate 對不合法的候選也照算,只寫回合法的;不是算的那一拍,讀出的資料跟候選對不上,不寫
				.write_enable(compute_cycle && pipe_candidate_valid[PIPELINE_DEPTH][row_bank][col_bank]),
				.write_addr  (pipe_bank_addr[PIPELINE_DEPTH][row_bank][col_bank]),
				.write_word  ({pipe_time[PIPELINE_DEPTH], new_membrane})   // {t_last,new = t, V̂_new}
			);

			assign membrane  = read_word[MEMBRANE_WIDTH-1:0];
			assign last_time = read_word[NEURON_WORD_WIDTH-1:MEMBRANE_WIDTH];

			// 掃描的判斷:年紀 = 現在 - t_last(W 位元減法),最高位是 1 表示年紀 >= 2^(W-1),
			// 電位不是 0 才清(電位 0 時之後怎麼算結果都一樣,不用寫)。判斷結果存一級暫存器,下一拍(scan_clear)寫全 0
			if (STALE_CLEAR) begin : stale_check
				logic [TIME_WIDTH-1:0] age;            // 現在 - t_last
				logic                  stale;          // 這一格太久沒更新而且電位不是 0
				logic                  clear_pending;  // 掃描這一格的判斷結果:要清

				assign age   = current_time - last_time;
				assign stale = age[TIME_WIDTH-1] && (membrane != '0);

				always_ff @(posedge clk) begin
					if (scan_word_valid) begin
						clear_pending <= stale;
					end
				end

				// 掃描時事件不讀(scan_hold),讀位址只給掃描;沒有合法候選的 bank 事件不讀
				assign bank_read_enable = scan_read || (read_enable && grid_valid[row_bank][col_bank]);
				assign bank_read_addr   = scan_hold ? scan_addr : grid_bank_addr[row_bank][col_bank];
				assign bank_clearing    = clearing || (scan_clear && clear_pending);
			end else begin : no_stale_check
				// 沒有合法候選的 bank 不讀
				assign bank_read_enable = read_enable && grid_valid[row_bank][col_bank];
				assign bank_read_addr   = grid_bank_addr[row_bank][col_bank];
				assign bank_clearing    = clearing;
			end

			// 衰減碼:每顆神經元有自己的 t_last,每個 bank 一份
			logic [DECAY_FRAC_WIDTH:0] decay_code;   // A

			DecayLookup #(
				.TIME_WIDTH       (TIME_WIDTH),
				.DECAY_FRAC_WIDTH (DECAY_FRAC_WIDTH),
				.DECAY_TABLE_DEPTH(DECAY_TABLE_DEPTH),
				.DECAY_FILE       (DECAY_FILE)
			) decay_lookup (
				.last_time (last_time),
				.event_time(pipe_time[READ_LATENCY]),   // 計算第 1 級用
				.decay_code(decay_code)
			);

			NeuronUpdate #(
				.WEIGHT_WIDTH       (WEIGHT_WIDTH),
				.MEMBRANE_INT_WIDTH (MEMBRANE_INT_WIDTH),
				.MEMBRANE_FRAC_WIDTH(MEMBRANE_FRAC_WIDTH),
				.DECAY_FRAC_WIDTH   (DECAY_FRAC_WIDTH),
				.ROUND              (ROUND),
				.SATURATE           (SATURATE),
				.SPIKE_OUTPUT       (1'b1),   // conv 一律 fire
				.COMPUTE_LATENCY    (COMPUTE_LATENCY)
			) neuron_update (
				.clk         (clk),
				.decay_code  (decay_code),
				.weight_code (weight_code),
				.membrane    (membrane),
				.threshold   (thresholds[pipe_channel[PIPELINE_DEPTH]]),   // 計算第 2 級用
				.spike       (spike[row_bank][col_bank]),
				.new_membrane(new_membrane)
			);
		end
	end

	// ===============================================================
	// 6 送出、做完沒、換不換、空了沒
	// ===============================================================
	// fire:這一拍要挑的、挑完剩下的、剩下的存起來下一拍再挑
	logic pending      [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];   // 這一拍還沒送出的 fire
	logic pending_left [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];   // 這一拍做完剩下的
	logic bitmask      [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];   // 位置 L 的 o_c 之前的拍子沒送出的 fire

	// 算的那一拍挑 s && valid,之後挑 bitmask
	always_comb begin
		for (int unsigned row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin
			for (int unsigned col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin
				// 不合法的候選也算出 spike,要先排除
				pending[row_bank][col_bank] = compute_cycle
				                            ? (spike[row_bank][col_bank] && pipe_candidate_valid[PIPELINE_DEPTH][row_bank][col_bank])
				                            : bitmask[row_bank][col_bank];
			end
		end
	end

	// 挑 (o_y, o_x) 最小的
	logic                   found;
	logic                   selected [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1];
	logic [OUT_Y_WIDTH-1:0] selected_y;
	logic [OUT_X_WIDTH-1:0] selected_x;

	ConvSpikeSelect #(
		.OUT_ROWS   (OUT_ROWS),
		.OUT_COLS   (OUT_COLS),
		.KERNEL_SIZE(KERNEL_SIZE),
		.STRIDE     (STRIDE)
	) spike_select (
		.pending      (pending),
		.out_y        (pipe_out_y[PIPELINE_DEPTH]),
		.out_x        (pipe_out_x[PIPELINE_DEPTH]),
		.top_row_bank (pipe_top_row_bank[PIPELINE_DEPTH]),
		.left_col_bank(pipe_left_col_bank[PIPELINE_DEPTH]),
		.found        (found),
		.selected     (selected),
		.selected_y   (selected_y),
		.selected_x   (selected_x)
	);

	// 送出;out_valid 不看 out_ready
	logic spike_sent;   // 這一拍有一個 fire 交出去

	assign out_valid   = pipe_valid[PIPELINE_DEPTH] && found;
	assign out_x       = selected_x;
	assign out_y       = selected_y;
	assign out_channel = pipe_channel[PIPELINE_DEPTH];
	assign out_time    = pipe_time[PIPELINE_DEPTH];
	assign spike_sent  = out_valid && out_ready;

	// 剩下哪些:挑出的那個沒送出去(out_ready=0)就不清,留著;算的那一拍 out_ready=0,整份 s && valid 留下
	always_comb begin
		for (int unsigned row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin
			for (int unsigned col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin
				pending_left[row_bank][col_bank] = pending[row_bank][col_bank]
				                                && !(spike_sent && selected[row_bank][col_bank]);
			end
		end
	end

	// 送完還有沒有剩:有 fire,而且下游不收或不只一個(一拍最多送一個)。
	// 跟挑中哪一個無關,只看個數,不等 ConvSpikeSelect,stall 不用跟著 pending_left 那條走
	logic pending_any;        // 這一拍要送的 fire 至少一個
	logic pending_multiple;   // 這一拍要送的 fire 至少兩個
	logic fires_left;         // 這一拍做完還有沒送出的 fire

	always_comb begin
		pending_any      = 1'b0;
		pending_multiple = 1'b0;
		for (int unsigned row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin
			for (int unsigned col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin
				if (pending[row_bank][col_bank]) begin
					if (pending_any) begin
						pending_multiple = 1'b1;
					end
					pending_any = 1'b1;
				end
			end
		end
	end

	assign fires_left = pending_any && (!out_ready || pending_multiple);
	assign stall      = pipe_valid[PIPELINE_DEPTH] && fires_left;

	// 位置 L 沒有 o_c 時清成 0;reset 期間 pipe_valid=0,釋放後第一拍就是 0
	always_ff @(posedge clk) begin
		for (int unsigned row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin
			for (int unsigned col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin
				bitmask[row_bank][col_bank] <= pipe_valid[PIPELINE_DEPTH] && pending_left[row_bank][col_bank];
			end
		end
	end

	// 不重疊:前一個 o_c 還在位置 1..L-1 就要等它到位置 L
	logic wait_previous_oc;

	if (!OVERLAP) begin : wait_previous_check
		always_comb begin
			wait_previous_oc = 1'b0;
			for (int position = 1; position < PIPELINE_DEPTH; position++) begin
				if (pipe_valid[position]) begin
					wait_previous_oc = 1'b1;
				end
			end
		end
	end else begin : no_wait_previous
		assign wait_previous_oc = 1'b0;
	end

	// 讀寫衝突(OC <= L):新事件的 o_c 跟上一筆事件同一個 o_c 讀寫同一批神經元,兩個要隔 L + 1 步(往前一步的拍子)。
	// 同一筆事件的 o_c 一步接一步送,所以只要比 o_c = 0:上一筆的 o_c = 0 還在管線裡(位置 1..L)就不送,
	// 位置 L 停住的拍子也算(OC = 1 時那幾拍其實已經寫回,為了只留一套規則照樣等,上一筆 k >= 2 時多 1 拍)。
	logic read_conflict;

	if (OUT_CHANNELS <= PIPELINE_DEPTH) begin : read_conflict_check
		logic zero_channel_too_close;   // 上一筆事件的 o_c = 0 跟現在差不到 L + 1 步

		always_comb begin
			zero_channel_too_close = 1'b0;
			for (int position = 1; position <= PIPELINE_DEPTH; position++) begin
				if (pipe_valid[position] && pipe_channel[position] == '0) begin
					zero_channel_too_close = 1'b1;
				end
			end
		end

		assign read_conflict = next_from_fifo && zero_channel_too_close;
	end else begin : no_read_conflict
		assign read_conflict = 1'b0;
	end

	// 管線裡前面的 o_c 擋住下一個;掃描時也不送(第 5 段的 scan_hold)
	logic next_oc_blocked;

	assign next_oc_blocked = wait_previous_oc || read_conflict || scan_hold;

	// 送不送下一個 o_c 的讀位址:管線沒停住、下一個 o_c 有東西可做、沒被擋住
	assign read_next_oc   = !stall && next_oc_available && !next_oc_blocked;
	// 下一個 o_c 是新事件的 o_c = 0,就把那筆事件從 FIFO 拿走
	assign take_new_event = read_next_oc && next_from_fifo;

	// 空了沒:FIFO 沒有事件、事件暫存器的 o_c 都讀過了(掃描會在一筆事件讀到一半時擋住,等管線空才掃)、
	// 管線沒有 o_c(送不出去的 fire 停在位置 L 也算有)、不在清除、不在掃描
	assign idle = fifo_empty && event_all_read && pipeline_empty && !clearing && !scan_hold;

endmodule
