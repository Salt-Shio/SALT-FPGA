`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Module Name: tb_event_player_start
// Description:
//   EventPlayer,情況:開始的規則(start 從 0 變 1 的那拍才開始,播放中不理)。下游一直收,
//   情境只用 spec 逐拍表的例子(event_player_example_k2.txt)。比對都在 tb_event_player_common.svh。
//   照時間順序:
//     1 reset 期間跟放開之後 start 一直是 1:不開始(上一筆跑完沒寫回 0 的情況)
//     2 start 0 → 1:播放;送完後 start 維持 1,不重新開始,send_done 維持 1
//     3 不 reset,start 再一次 0 → 1:重新播放,send_done 下一拍清成 0;
//       播放中 start 1 → 0 → 1(開始後第 5、6 拍)不理,每一筆的拍數照第一次開始算
//     4 送完後 reset、start 一直是 1:send_done 回 0,放開之後不開始
//////////////////////////////////////////////////////////////////////////////////

module tb_event_player_start;

	`include "tb_event_player_common.svh"

	localparam string CASE_FILE = "event_player_example_k2.txt";

	function automatic void reset_driver();
	endfunction

	function automatic bit ready_now();
		return 1'b1;
	endfunction

	initial begin
		// 1 reset 時 start 是 1
		load_case(CASE_FILE, 1'b1);
		repeat (TAIL_CYCLES) step(1'b1, 1'b1, 1'b1);

		// 2 start 0 → 1,送完後 start 維持 1
		play_case();

		// 3 不 reset 再開始一次,播放中 start 1 → 0 → 1
		play_case(5);

		// 4 送完後 reset,start 一直是 1
		repeat (3) step(1'b0, 1'b1, 1'b1);
		repeat (TAIL_CYCLES) step(1'b1, 1'b1, 1'b1);

		print_summary(1);
		$finish;
	end

endmodule
