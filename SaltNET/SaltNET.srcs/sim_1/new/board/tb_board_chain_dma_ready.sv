`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_board_chain_dma_ready
// Description:
//   整串模擬 BoardChain,情況:DMA 一直收(串通 PS-PL Part 5 接網路上板比對 spec 第 4-3 項)。
//   FIFO 不會滿:每一筆都收到、丟筆數 0。k = 125、只跑第 0 筆的那一組(跟上板相同的設定)也用這支。
//   比對都在 tb_board_chain_common.svh。
//////////////////////////////////////////////////////////////////////////////////

module tb_board_chain_dma_ready;

	`include "tb_board_chain_common.svh"

	function automatic void reset_driver();
	endfunction

	function automatic bit ready_now();
		return 1'b1;
	endfunction

	function automatic void check_mode(int received, int dropped, int updates, bit numbers_from_zero);
		expect_true(dropped == 0, $sformatf("DMA 一直收,丟了 %0d 筆", dropped));
		expect_true(received == updates && numbers_from_zero,
		            $sformatf("DMA 一直收,收到 %0d 筆(編號從 0 連續:%0b),更新 %0d 次", received, numbers_from_zero, updates));
	endfunction

	initial run_all();

endmodule
