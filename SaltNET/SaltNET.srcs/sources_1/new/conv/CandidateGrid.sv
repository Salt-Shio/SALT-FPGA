`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: CandidateGrid
// Description:
//   一筆事件在一個 output channel 的全部候選神經元(conv候選與bank位址.md 第 1、2 節),純組合邏輯。
//   y、x 各例化一個 CandidateAxis,兩軸的 AXIS_BANK_COUNT 組兩兩配對成 AXIS_BANK_COUNT x AXIS_BANK_COUNT 組,
//   第 [r_y][r_x] 組就是 bank (r_y, r_x) 的候選,再算出它在 bank 內的位址。
//   o_y、k_y 只跟 r_y 有關,o_x、k_x 只跟 r_x 有關,所以 out_y、tap_y 照 r_y 各一份,out_x、tap_x 照 r_x 各一份;
//   bank (r_y, r_x) 的候選座標是 (out_y[r_y], out_x[r_x])、tap 是 (tap_y[r_y], tap_x[r_x])。
//   valid[r_y][r_x]=0 時,這個 bank 的 bank_addr、座標、tap 不保證,上層不能使用。
//   bank 內位址(conv候選與bank位址.md 第 3 節):
//     addr = (o_c * ROW_SLOTS + g_y) * COL_SLOTS + g_x,緊密排列,不補到 2 的次方。
//   每個 bank 一律開 OUT_CHANNELS * ROW_SLOTS * COL_SLOTS 格,邊界不整除時有些 bank 會空幾格。
//   top_row_bank、left_col_bank:窗(這一拍 M x M 個候選框住的範圍)左上角那格的 bank,
//   就是 y 軸、x 軸 CandidateAxis 的 min_bank,給 ConvSpikeSelect 決定讀的順序(convfire挑選.md 第 3 節)。
//   只看事件座標,跟 out_channel、valid 無關。
//////////////////////////////////////////////////////////////////////////////////

module CandidateGrid #(
	parameter integer X_WIDTH      = 9,
	parameter integer Y_WIDTH      = 9,
	parameter integer OUT_CHANNELS = 16,   // OC
	parameter integer OUT_ROWS     = 64,   // H_out
	parameter integer OUT_COLS     = 64,   // W_out
	parameter integer KERNEL_SIZE  = 3,    // K
	parameter integer STRIDE       = 1,    // S
	parameter integer PADDING      = 1,    // P

	// 推導出來的值($clog2(1)=0 時至少保留 1 bit)
	// BANK_COUNT、*_SLOTS、*_WIDTH 跟 CandidateAxis 的 localparam 同一套公式,port 位寬要對上才能接
	localparam integer AXIS_BANK_COUNT   = (KERNEL_SIZE + STRIDE - 1) / STRIDE,                  // M = ceil(K/S),每軸的 bank 數
	localparam integer ROW_SLOTS         = (OUT_ROWS + AXIS_BANK_COUNT - 1) / AXIS_BANK_COUNT,   // G_y = ceil(H_out/M)
	localparam integer COL_SLOTS         = (OUT_COLS + AXIS_BANK_COUNT - 1) / AXIS_BANK_COUNT,   // G_x = ceil(W_out/M)
	localparam integer BANK_DEPTH        = OUT_CHANNELS * ROW_SLOTS * COL_SLOTS,                 // 每個 bank 的格數
	localparam integer BANK_ADDR_WIDTH   = (BANK_DEPTH > 1) ? $clog2(BANK_DEPTH) : 1,
	localparam integer OUT_CHANNEL_WIDTH = (OUT_CHANNELS > 1) ? $clog2(OUT_CHANNELS) : 1,
	localparam integer OUT_Y_WIDTH       = (OUT_ROWS > 1) ? $clog2(OUT_ROWS) : 1,
	localparam integer OUT_X_WIDTH       = (OUT_COLS > 1) ? $clog2(OUT_COLS) : 1,
	localparam integer ROW_OFFSET_WIDTH  = (ROW_SLOTS > 1) ? $clog2(ROW_SLOTS) : 1,
	localparam integer COL_OFFSET_WIDTH  = (COL_SLOTS > 1) ? $clog2(COL_SLOTS) : 1,
	localparam integer TAP_WIDTH         = (KERNEL_SIZE > 1) ? $clog2(KERNEL_SIZE) : 1,
	localparam integer BANK_INDEX_WIDTH  = (AXIS_BANK_COUNT > 1) ? $clog2(AXIS_BANK_COUNT) : 1
)(
	input  logic [Y_WIDTH-1:0]           in_y,                                                   // y,事件座標
	input  logic [X_WIDTH-1:0]           in_x,                                                   // x,事件座標
	input  logic [OUT_CHANNEL_WIDTH-1:0] out_channel,                                            // o_c,這一拍處理的 output channel

	output logic                         valid     [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1],   // 這個 bank 有沒有合法候選
	output logic [BANK_ADDR_WIDTH-1:0]   bank_addr [0:AXIS_BANK_COUNT-1][0:AXIS_BANK_COUNT-1],   // 候選在 bank 內的位址
	output logic [OUT_Y_WIDTH-1:0]       out_y     [0:AXIS_BANK_COUNT-1],                        // o_y,第 r_y 列
	output logic [OUT_X_WIDTH-1:0]       out_x     [0:AXIS_BANK_COUNT-1],                        // o_x,第 r_x 行
	output logic [TAP_WIDTH-1:0]         tap_y     [0:AXIS_BANK_COUNT-1],                        // k_y,第 r_y 列
	output logic [TAP_WIDTH-1:0]         tap_x     [0:AXIS_BANK_COUNT-1],                        // k_x,第 r_x 行
	output logic [BANK_INDEX_WIDTH-1:0]  top_row_bank,                                           // 窗最上面那列的 o_y mod M
	output logic [BANK_INDEX_WIDTH-1:0]  left_col_bank                                           // 窗最左邊那行的 o_x mod M
);

	// y 軸的候選,第 r_y 組是 o_y mod M = r_y 的那個;o_y、k_y 直接接到輸出
	logic                        row_valid  [0:AXIS_BANK_COUNT-1];
	logic [ROW_OFFSET_WIDTH-1:0] row_offset [0:AXIS_BANK_COUNT-1];   // g_y = floor(o_y/M)

	// x 軸的候選,第 r_x 組是 o_x mod M = r_x 的那個;o_x、k_x 直接接到輸出
	logic                        col_valid  [0:AXIS_BANK_COUNT-1];
	logic [COL_OFFSET_WIDTH-1:0] col_offset [0:AXIS_BANK_COUNT-1];   // g_x = floor(o_x/M)

	CandidateAxis #(
		.KERNEL_SIZE   (KERNEL_SIZE),
		.STRIDE        (STRIDE),
		.PADDING       (PADDING),
		.OUT_SIZE      (OUT_ROWS),
		.IN_COORD_WIDTH(Y_WIDTH)
	) row_axis (
		.in_coord   (in_y),
		.valid      (row_valid),
		.out_coord  (out_y),
		.bank_offset(row_offset),
		.tap        (tap_y),
		.min_bank   (top_row_bank)
	);

	CandidateAxis #(
		.KERNEL_SIZE   (KERNEL_SIZE),
		.STRIDE        (STRIDE),
		.PADDING       (PADDING),
		.OUT_SIZE      (OUT_COLS),
		.IN_COORD_WIDTH(X_WIDTH)
	) col_axis (
		.in_coord   (in_x),
		.valid      (col_valid),
		.out_coord  (out_x),
		.bank_offset(col_offset),
		.tap        (tap_x),
		.min_bank   (left_col_bank)
	);

	always_comb begin
		for (int unsigned row_bank = 0; row_bank < AXIS_BANK_COUNT; row_bank++) begin
			for (int unsigned col_bank = 0; col_bank < AXIS_BANK_COUNT; col_bank++) begin
				valid[row_bank][col_bank] = row_valid[row_bank] && col_valid[col_bank];

				// 兩軸都合法時 g_y < ROW_SLOTS、g_x < COL_SLOTS,結果一定小於 BANK_DEPTH,截斷不會丟資料
				bank_addr[row_bank][col_bank] = BANK_ADDR_WIDTH'((out_channel * ROW_SLOTS + row_offset[row_bank]) * COL_SLOTS
				                                                 + col_offset[col_bank]);
			end
		end
	end

endmodule
