# Run the tb_event_player_* testbenches (EventPlayer, the on-board test player) once per parameter set, each in its own
# simulation set (sim_event_player_ready_high, sim_event_player_ready_random, sim_event_player_start) of the SaltNET
# project. Each testbench covers one situation; the shared checks are in tb_event_player_common.svh.
#   ready_high   : the downstream always accepts; every event appears at the cycle given by the rule in the spec
#   ready_random : the downstream accepts 7 times out of 10, plus random runs of 1~300 refused cycles
#   start        : the start rule (only a 0 -> 1 change of start while idle starts playing)
# Generate the input files first (WSL): scripts/board/gen_event_player_mem.py writes event_player_cases.txt and one
# event_player_<case>.txt per case into sim_1/new/board/ref (small, version controlled).
# Parameter sets: READ_LATENCY 1 and 2 (the two Block Memory Generator settings the player supports).
# The first run creates the simulation sets (sim_common.tcl registers all RTL in sources_1); later runs skip that.
# One Vivado session runs one simulation set only (see run_tb_salt_conv.tcl), so:
#   one testbench name in -tclargs : run that testbench in this session
#   no testbench name, or several  : start one child Vivado (batch) per testbench, one after another;
#                                    each child writes SaltNET.sim/<testbench>.log
#   NAME:value in -tclargs         : run only the parameter sets with that parameter value (e.g. READ_LATENCY:1)
# Usage:
#   PowerShell (batch mode, close the GUI first):
#       cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.sim
#       vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/board/run_tb_event_player.tcl
#   Run only some testbenches: add -tclargs followed by their names, e.g. -tclargs tb_event_player_start
# Outputs go to SaltNET.sim/<simset>/behav/xsim; each set is judged from simulate.log right after it runs.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set scripts_dir [file dirname [file normalize [info script]]]
source [file join $scripts_dir .. sim_common.tcl]

set testbenches [list tb_event_player_ready_high tb_event_player_ready_random tb_event_player_start]
set requested_testbenches {}
set set_conditions {}
foreach arg $argv {
    if {[string match tb_event_player_* $arg]} {
        lappend requested_testbenches $arg
    } elseif {[regexp {^[A-Z0-9_]+:[^:=\s]+$} $arg]} {
        lappend set_conditions $arg
    } else {
        error "unknown argument '$arg': expected a testbench name (tb_event_player_*) or a NAME:value condition"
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

set ref_dir sim_1/new/board/ref

# READ_LATENCY
set param_sets {
    {1}
    {2}
}

proc event_player_generic {param_set} {
    # The input files are generated: stop with a hint instead of letting xsim fail to open them
    set cases_path [file join [project_srcs_dir] $::ref_dir event_player_cases.txt]
    if {![file exists $cases_path]} {
        error "input file not found: $cases_path (generate it with scripts/board/gen_event_player_mem.py)"
    }
    return "READ_LATENCY=[lindex $param_set 0]"
}

# tb_event_player_* print the same NAME=value list as the generic, followed by a colon
proc event_player_prefix {param_set} {
    return "READ_LATENCY=[lindex $param_set 0]:"
}

set tb_name [lindex $testbenches 0]
if {[lsearch -exact {tb_event_player_ready_high tb_event_player_ready_random tb_event_player_start} $tb_name] < 0} {
    error "unknown testbench '$tb_name'"
}

# Keep only the sets that meet every NAME:value condition from -tclargs
if {[llength $set_conditions] > 0} {
    set selected_sets {}
    foreach param_set $param_sets {
        set params "READ_LATENCY=[lindex $param_set 0]"
        set selected 1
        foreach condition $set_conditions {
            if {[lsearch -exact $params [string map {: =} $condition]] < 0} {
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
create_simset_if_missing $simset_name $tb_name [list board/$tb_name.sv board/tb_event_player_common.svh]
run_param_sets $simset_name $tb_name $ref_dir $param_sets event_player_generic event_player_prefix
