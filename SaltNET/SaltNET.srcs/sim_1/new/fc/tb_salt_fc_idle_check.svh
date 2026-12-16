//////////////////////////////////////////////////////////////////////////////////
// tb_salt_fc_idle_check.svh
//   整層 SaltFC testbench(tb_salt_fc_common.svh、tb_salt_fc_no_spike.sv、tb_salt_fc_stale_clear.sv)共用的 idle 檢查
//   (串通 PS-PL Part 3 空了port),在 module 裡 `include,不單獨編譯。每拍(posedge 之前)查兩種:
//     每拍比對:idle 跟 testbench 自己的判斷 dut_idle() && !membrane_valid 相同。
//     行為檢查(這筆樣本第一筆輸入被收下的下一拍起):idle=1 的那一拍 out_valid、membrane_valid 都是 0;
//     上一拍 idle=1 而且沒收新事件,這一拍 idle 還要是 1。
//
//   include 這個檔案的 module 要先定義:
//     訊號 idle、out_valid、membrane_valid、in_valid、in_ready
//     function dut_idle()(SaltFC 的管線、FIFO、清除)、function report_error(string)
//////////////////////////////////////////////////////////////////////////////////

	// previous_quiet:上一拍在行為檢查範圍內、idle=1、沒收新事件,呼叫完更新成這一拍
	task automatic check_idle(string where, bit behavior_checking, ref bit previous_quiet);
		bit expected_idle = dut_idle() && !membrane_valid;
		if ($isunknown(idle)) begin
			report_error($sformatf("%s idle 是 X", where));
			previous_quiet = 1'b0;
			return;
		end
		if (idle != expected_idle) begin
			report_error($sformatf("%s idle=%0d,testbench 判斷是 %0d", where, idle, expected_idle));
		end
		if (behavior_checking) begin
			if (idle && out_valid) report_error($sformatf("%s idle=1 這一拍 out_valid=1", where));
			if (idle && membrane_valid) report_error($sformatf("%s idle=1 這一拍 membrane_valid=1", where));
			if (previous_quiet && !idle) report_error($sformatf("%s 上一拍 idle=1 而且沒收新事件,這一拍 idle=0", where));
		end
		previous_quiet = behavior_checking && idle && !(in_valid && in_ready);
	endtask
