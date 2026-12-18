`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_board_chain_dma_random
// Description:
//   整串模擬 BoardChain,情況:DMA 每拍一半機率收(串通 PS-PL Part 5 接網路上板比對 spec 第 4-3 項)。
//   有沒有丟筆看更新多密,不保證;收到的每一筆照編號比答案、筆數對得上就好。
//   比對都在 tb_board_chain_common.svh。
//////////////////////////////////////////////////////////////////////////////////

module tb_board_chain_dma_random;

	`include "tb_board_chain_common.svh"

	function automatic void reset_driver();
	endfunction

	function automatic bit ready_now();
		return ($urandom_range(0, 1) == 1);
	endfunction

	// 收到幾筆、丟幾筆不限:共用的比對已經查過收到 + 丟 = 更新次數
	function automatic void check_mode(int received, int dropped, int updates, bit numbers_from_zero);
	endfunction

	initial run_all();

endmodule
