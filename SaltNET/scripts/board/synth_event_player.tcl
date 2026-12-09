# Synthesis + implementation (opt, place, route) of EventPlayer (the on-board test player, scripts/board), to measure
# timing and resources. Non-project mode: it does not touch SaltNET.xpr, so it can run while a simulation runs.
# The shared flow is in scripts/synth_common.tcl; general notes (how to read the reports, pitfalls) are in the
# development guide listed in docs/SNN/workflow.md.
# The player reads no trained model, so the version argument of the other synth_*.tcl scripts does not apply, and
# there is no NeuronUpdate multiply DSP to protect (synth_implement with protect_multiply_dsps = 0).
# The input BRAM is outside the player (Block Memory Generator in the block design); its read port is the
# bram_* ports here, delay 0 like every other port.
# Usage (PowerShell; the run directory is under SaltNET.runs, which is not version controlled):
#   cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.runs
#   vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/board/synth_event_player.tcl -tclargs 2 8
#   arguments: READ_LATENCY (1 or 2), clock period in ns (default 8: 125 MHz, the on-board clock)
# Outputs go to SaltNET.runs/event_player_r<READ_LATENCY>_<period>/: info.txt (WNS, worst path of the path group
# below), player_inside.rpt, timing_summary.rpt, worst.rpt, util_synth.rpt, bram_regs.txt, util.rpt, util_hier.rpt,
# post_route.dcp.
# Path groups (from -> to):
#   player_inside : any register of the player -> any register of the player
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

source [file join [file dirname [file normalize [info script]]] .. synth_common.tcl]

set read_latency [lindex $argv 0]
if {[lsearch -exact {1 2} $read_latency] < 0} {
    error "unknown READ_LATENCY '$read_latency': expected 1 or 2"
}
set period [expr {[llength $argv] > 1 ? [lindex $argv 1] : 8}]
if {[llength $argv] > 2} {
    error "unexpected arguments: [lrange $argv 2 end]"
}

synth_enter_run_dir event_player_r${read_latency}_$period
synth_top EventPlayer [list ADDR_WIDTH=11 READ_LATENCY=$read_latency]
synth_implement $period 0

set player_cells [get_cells -quiet -hier -filter {IS_SEQUENTIAL}]
synth_report "READ_LATENCY $read_latency period $period" [list \
    [list player_inside $player_cells $player_cells] \
]
