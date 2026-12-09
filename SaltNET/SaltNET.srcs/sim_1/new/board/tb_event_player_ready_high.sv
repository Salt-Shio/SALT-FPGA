`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_event_player_ready_high
// Description:
//   EventPlayer,情況:下游一直收(out_ready = 1)。每一筆在公式算的那一拍拉 out_valid、當拍被收下,
//   每個情境(gen_event_player_mem.py 的清單)reset 一次、從頭播一次。比對都在 tb_event_player_common.svh。
//////////////////////////////////////////////////////////////////////////////////

module tb_event_player_ready_high;

	`include "tb_event_player_common.svh"

	function automatic void reset_driver();
	endfunction

	function automatic bit ready_now();
		return 1'b1;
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
