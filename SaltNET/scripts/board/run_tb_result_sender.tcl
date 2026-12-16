# Run tb_result_sender (ResultSender, the on-board result sender) once per parameter set, using simulation set
# sim_result_sender of the SaltNET project. The testbench makes its own updates and checks ResultSender against its
# own model; it reads no reference files.
# Parameter sets: OUT_NEURONS 10 (2 words a record), 4 (1 word, one FC row), 20 (3 words, more than 16 slots),
# each with FIFO_USE_BRAM 0 and 1, and FIFO_DEPTH 4 and 512 (512 is the on-board setting).
# The first run creates the simulation set (sim_common.tcl registers all RTL in sources_1); later runs skip that.
# Compile runs once; each parameter set changes the simset generic, then elaborates and simulates.
#   NAME:value in -tclargs : run only the parameter sets with that parameter value (e.g. FIFO_USE_BRAM:1)
# Usage:
#   PowerShell (batch mode, close the GUI first):
#       cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.sim
#       vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/board/run_tb_result_sender.tcl
# Outputs go to SaltNET.sim/sim_result_sender/behav/xsim; each set is judged from simulate.log right after it runs.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set scripts_dir [file dirname [file normalize [info script]]]
source [file join $scripts_dir .. sim_common.tcl]

set simset_name sim_result_sender

# OUT_NEURONS FIFO_USE_BRAM FIFO_DEPTH
set param_sets {}
foreach out_neurons {10 4 20} {
    foreach use_bram {0 1} {
        foreach depth {4 512} {
            lappend param_sets [list $out_neurons $use_bram $depth]
        }
    }
}

proc result_sender_generic {param_set} {
    lassign $param_set out_neurons use_bram depth
    return "OUT_NEURONS=$out_neurons FIFO_USE_BRAM=$use_bram FIFO_DEPTH=$depth"
}

# tb_result_sender prints the same NAME=value list as the generic, followed by a colon
proc result_sender_prefix {param_set} {
    return "[result_sender_generic $param_set]:"
}

# Keep only the sets that meet every NAME:value condition from -tclargs
set set_conditions {}
foreach arg $argv {
    if {[regexp {^[A-Z0-9_]+:[^:=\s]+$} $arg]} {
        lappend set_conditions $arg
    } else {
        error "unknown argument '$arg': expected a NAME:value condition"
    }
}
if {[llength $set_conditions] > 0} {
    set selected_sets {}
    foreach param_set $param_sets {
        set params [result_sender_generic $param_set]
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
create_simset_if_missing $simset_name tb_result_sender {board/tb_result_sender.sv}

run_param_sets $simset_name tb_result_sender {} $param_sets result_sender_generic result_sender_prefix
