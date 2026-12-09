`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_event_player_ready_random
// Description:
//   EventPlayer,情況:下游隨機擋。每拍 7 成機率收;另外每拍 1/500 的機率開始一段連續不收(1~300 拍),
//   比一個 µs 在 k = 255 時的拍數還長。擋住期間 out_valid 維持、內容不變,被收下之後下一筆照公式
//   (用實際被收下的那拍)拉 out_valid。每個情境 reset 一次、從頭播一次。比對都在 tb_event_player_common.svh。
//////////////////////////////////////////////////////////////////////////////////

module tb_event_player_ready_random;

	`include "tb_event_player_common.svh"

	int stall_left = 0;   // 這段連續不收還剩幾拍

	function automatic void reset_driver();
		stall_left = 0;
	endfunction

	function automatic bit ready_now();
		if (stall_left > 0) begin
			stall_left--;
			return 1'b0;
		end
		if ($urandom_range(0, 499) == 0) begin
			stall_left = $urandom_range(1, 300) - 1;
			return 1'b0;
		end
		return ($urandom_range(0, 9) < 7);
	endfunction

	initial begin
		string names [$];
		read_case_list(names);
		foreach (names[i]) begin
			load_case(names[i], 1'b0);
			play_case();
		end
		print_summary(names.size());
		$finish;
	end

endmodule
