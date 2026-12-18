`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_board_chain_dma_block
// Description:
//   整串模擬 BoardChain,情況:樣本跑完(sample_done = 1)之前 DMA 完全不收,之後一直收
//   (串通 PS-PL Part 5 接網路上板比對 spec 第 4-3 項,逼出丟筆)。
//   ResultSender 的 FIFO 只留得住前 RESULT_FIFO_DEPTH 筆,後面的丟掉:收到的是編號 0 到
//   min(更新次數, RESULT_FIFO_DEPTH) - 1。結尾要等 FIFO 裡的全部送完才送。比對都在 tb_board_chain_common.svh。
//////////////////////////////////////////////////////////////////////////////////

module tb_board_chain_dma_block;

	`include "tb_board_chain_common.svh"

	function automatic void reset_driver();
	endfunction

	// negedge 時呼叫:這一拍的 sample_done 已經穩定
	function automatic bit ready_now();
		return (dut.sample_done === 1'b1);
	endfunction

	function automatic void check_mode(int received, int dropped, int updates, bit numbers_from_zero);
		int expected_received = (updates < RESULT_FIFO_DEPTH) ? updates : RESULT_FIFO_DEPTH;
		expect_true(received == expected_received && numbers_from_zero,
		            $sformatf("跑完才收,收到 %0d 筆(編號從 0 連續:%0b),應該是前 %0d 筆", received, numbers_from_zero,
		                      expected_received));
	endfunction

	initial run_all();

endmodule
