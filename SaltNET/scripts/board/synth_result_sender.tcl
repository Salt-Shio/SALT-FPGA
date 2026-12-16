# Synthesis + implementation (opt, place, route) of ResultSender (the on-board result sender, scripts/board), to measure
# timing and resources. Non-project mode: it does not touch SaltNET.xpr, so it can run while a simulation runs.
# The shared flow is in scripts/synth_common.tcl; general notes (how to read the reports, pitfalls) are in the
# development guide listed in docs/SNN/workflow.md.
# ResultSender reads no trained model, so the version argument of the other synth_*.tcl scripts does not apply, and
# there is no NeuronUpdate multiply DSP to protect (synth_implement with protect_multiply_dsps = 0).
# Parameters are the on-board setting: OUT_NEURONS 10, MEMBRANE_WIDTH 14 (the wrap model, the wider of the two),
# TIME_WIDTH 16, FIFO_DEPTH 512, FIFO_USE_BRAM 1.
# out_data comes straight from the FIFO BRAM read through the word select; like every other port its delay is 0.
# Usage (PowerShell; the run directory is under SaltNET.runs, which is not version controlled):
#   cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.runs
#   vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/board/synth_result_sender.tcl -tclargs 8
#   argument: clock period in ns (default 8: 125 MHz, the on-board clock; 4.8 is the network target)
# Outputs go to SaltNET.runs/result_sender_<period>/: info.txt (WNS, worst path of each path group below),
# <group>.rpt, timing_summary.rpt, worst.rpt, util_synth.rpt, bram_regs.txt, util.rpt, util_hier.rpt, post_route.dcp.
# Path groups (from -> to):
#   sender_inside : any register, block RAM of ResultSender -> any register, block RAM of ResultSender
#   fifo_to_out   : the FIFO block RAMs -> output ports (out_data through the word select)
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

source [file join [file dirname [file normalize [info script]]] .. synth_common.tcl]

set period [expr {[llength $argv] > 0 ? [lindex $argv 0] : 8}]
if {[llength $argv] > 1} {
    error "unexpected arguments: [lrange $argv 1 end]"
}

synth_enter_run_dir result_sender_$period
synth_top ResultSender [list OUT_NEURONS=10 MEMBRANE_WIDTH=14 TIME_WIDTH=16 FIFO_DEPTH=512 FIFO_USE_BRAM=1]
synth_implement $period 0

set sender_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL}]
set fifo_brams [get_cells -quiet -hier -filter {REF_NAME =~ RAMB*}]
synth_report "ResultSender period $period" [list \
    [list sender_inside $sender_cells $sender_cells] \
    [list fifo_to_out $fifo_brams [all_outputs]] \
]
