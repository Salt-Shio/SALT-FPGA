# Run the tb_board_chain_* testbenches (BoardChain, the on-board chain: EventPlayer -> MicrosecondToMillisecond ->
# SaltConvFCNet -> ResultSender, plus the sample-done logic) once per parameter set, each in its own simulation set
# (sim_board_chain_dma_ready, sim_board_chain_dma_random, sim_board_chain_dma_block) of the SaltNET project.
# Each testbench covers one way the DMA side holds back; the shared checks are in tb_board_chain_common.svh.
#   dma_ready  : the DMA always accepts
#   dma_random : the DMA accepts with probability 1/2 every cycle
#   dma_block  : the DMA accepts nothing until sample_done, so the result FIFO fills up and updates are dropped
# The testbenches read the same input and answer files as the on-board test, from SaltBoard/software/cases
# (not version controlled): run scripts/board/gen_board_transfer_input.py (input files) and
# scripts/board/gen_board_net_answer.py (answer files, case lists net_cases_wrap.txt and net_cases_saturate.txt) first.
# Parameter sets: the target network configuration of scripts/net/salt_conv_fc_net_params.tcl, wrap and saturate, with
# k = 1 (CYCLES_PER_US) and all 10 samples; dma_ready also runs wrap with k = 125 (the on-board setting) on sample 0.
# The first run creates the simulation sets (sim_common.tcl registers all RTL in sources_1); later runs skip that.
# One Vivado session runs one simulation set only (see run_tb_salt_conv.tcl), so:
#   one testbench name in -tclargs : run that testbench in this session
#   no testbench name, or several  : start one child Vivado (batch) per testbench, one after another;
#                                    each child writes SaltNET.sim/<testbench>.log
#   NAME:value in -tclargs         : run only the parameter sets with that parameter value (e.g. CYCLES_PER_US:125)
# Usage:
#   PowerShell (batch mode, close the GUI first):
#       cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.sim
#       vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/board/run_tb_board_chain.tcl
#   Run only some testbenches: add -tclargs followed by their names, e.g. -tclargs tb_board_chain_dma_block
# Outputs go to SaltNET.sim/<simset>/behav/xsim; each set is judged from simulate.log right after it runs.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set scripts_dir [file dirname [file normalize [info script]]]
source [file join $scripts_dir .. sim_common.tcl]
source [file join $scripts_dir .. net salt_conv_fc_net_params.tcl]

set testbenches [list tb_board_chain_dma_ready tb_board_chain_dma_random tb_board_chain_dma_block]
set requested_testbenches {}
set set_conditions {}
foreach arg $argv {
    if {[string match tb_board_chain_* $arg]} {
        lappend requested_testbenches $arg
    } elseif {[regexp {^[A-Z0-9_]+:[^:=\s]+$} $arg]} {
        lappend set_conditions $arg
    } else {
        error "unknown argument '$arg': expected a testbench name (tb_board_chain_*) or a NAME:value condition"
    }
}
if {[llength $requested_testbenches] > 0} {
    set testbenches $requested_testbenches
}

# Several testbenches: one child Vivado per testbench, then report from their logs
if {[llength $testbenches] > 1} {
    run_testbenches_in_children [info script] $testbenches $set_conditions
    return
}

# Input and answer files: the on-board case folder, relative to SaltNET.srcs
set ref_dir ../../SaltBoard/software/cases

# Parameter sets: {version cycles_per_us sample_count}
set k1_sets {
    {wrap 1 10}
    {saturate 1 10}
}
set testbench_sets [dict create \
    tb_board_chain_dma_ready  [concat $k1_sets {{wrap 125 1}}] \
    tb_board_chain_dma_random $k1_sets \
    tb_board_chain_dma_block  $k1_sets \
]

# NAME=value list of the integer parameters, shared by the generic and the summary line prefix
proc board_chain_integer_params {param_set} {
    lassign $param_set version cycles_per_us sample_count
    set network [salt_conv_fc_net_integer_generic [salt_conv_fc_net_target_params $version]]
    return "$network CYCLES_PER_US=$cycles_per_us SAMPLE_COUNT=$sample_count"
}

proc board_chain_generic {param_set} {
    lassign $param_set version
    # The case lists are generated: stop with a hint instead of letting xsim fail to open them
    set list_path [file join [project_srcs_dir] $::ref_dir net_cases_$version.txt]
    if {![file exists $list_path]} {
        error "case list not found: $list_path (generate it with scripts/board/gen_board_net_answer.py)"
    }
    return "[board_chain_integer_params $param_set] [salt_conv_fc_net_file_generic [salt_conv_fc_net_data_files $version]]"
}

# tb_board_chain_* print the integer parameters as NAME=value, followed by a colon
proc board_chain_prefix {param_set} {
    return "[board_chain_integer_params $param_set]:"
}

set tb_name [lindex $testbenches 0]
if {![dict exists $testbench_sets $tb_name]} {
    error "unknown testbench '$tb_name': expected one of [dict keys $testbench_sets]"
}
set param_sets [dict get $testbench_sets $tb_name]

# Keep only the sets that meet every NAME:value condition from -tclargs
if {[llength $set_conditions] > 0} {
    set selected_sets {}
    foreach param_set $param_sets {
        set integer_params [board_chain_integer_params $param_set]
        set selected 1
        foreach condition $set_conditions {
            if {[lsearch -exact $integer_params [string map {: =} $condition]] < 0} {
                set selected 0
                break
            }
        }
        if {$selected} {
            lappend selected_sets $param_set
        }
    }
    if {[llength $selected_sets] == 0} {
        error "no parameter set meets the conditions: $set_conditions"
    }
    set param_sets $selected_sets
}

open_saltnet_project

set simset_name [string map {tb_ sim_} $tb_name]
create_simset_if_missing $simset_name $tb_name [list board/$tb_name.sv board/tb_board_chain_common.svh]
run_param_sets $simset_name $tb_name $ref_dir $param_sets board_chain_generic board_chain_prefix
