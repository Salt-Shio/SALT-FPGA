# Run the tb_salt_conv_fc_net_* testbenches (the whole network SaltConvFCNet: conv1 -> conv2 -> ConvToFCAdapter ->
# SaltFC -> FCMembraneRegister) once per parameter set, each in its own simulation set
# (sim_salt_conv_fc_net_input_high, sim_salt_conv_fc_net_input_random, sim_salt_conv_fc_net_stale_clear) of the
# SaltNET project. Each testbench covers one situation; the shared checks are in tb_salt_conv_fc_net_common.svh.
# Generate the reference files first (WSL), then run; reference files are not version controlled:
#   input_high, input_random : scripts/net/gen_salt_conv_fc_net_ref.py writes salt_conv_fc_net_SAT0.txt and _SAT1.txt
#                              (about 35 MB each) and the FC data files
#   stale_clear              : scripts/net/gen_salt_conv_fc_net_stale_clear_ref.py writes
#                              salt_conv_fc_net_stale_clear_SAT0.txt and _SAT1.txt (about 60 MB each); it uses the
#                              FC n_col = 4 data files written by gen_salt_conv_fc_net_ref.py
# Parameter sets: the trained conv1 + conv2 + out layer, wrap and saturate versions, pipeline R2C2 with overlap; built
# from the target configuration in salt_conv_fc_net_params.tcl.
#   input_high, input_random : FC n_col = 4 and FIFO depth 16 (the target configuration), and FC n_col = 1 and FIFO
#                              depth 2 (the FC needs 10 cycles per event, so its FIFO fills up and back-pressure
#                              reaches the adapter, conv2 and conv1); no scan (STALE_CLEAR = 0), 16-bit time
#   stale_clear              : FC n_col = 4, FIFO depth 16, scan and FC stale mark on (STALE_CLEAR = 1, one cell
#                              per tick) and 11-bit time, so the time stamps wrap every 2048 ms within one long input stream
# The first run creates the simulation sets (sim_common.tcl registers all RTL in sources_1); later runs skip that.
# One Vivado session runs one simulation set only (see run_tb_salt_conv.tcl), so:
#   one testbench name in -tclargs : run that testbench in this session
#   no testbench name, or several  : start one child Vivado (batch) per testbench, one after another;
#                                    each child writes SaltNET.sim/<testbench>.log
#   NAME:value in -tclargs         : run only the parameter sets with that parameter value (e.g. FC_NEURONS_PER_ROW:1)
# Usage:
#   PowerShell (batch mode, close the GUI first):
#       cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.sim
#       vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/net/run_tb_salt_conv_fc_net.tcl
#   Run only some testbenches: add -tclargs followed by their names, e.g. -tclargs tb_salt_conv_fc_net_input_high
# Outputs go to SaltNET.sim/<simset>/behav/xsim; each set is judged from simulate.log right after it runs.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set scripts_dir [file dirname [file normalize [info script]]]
source [file join $scripts_dir .. sim_common.tcl]
source [file join $scripts_dir salt_conv_fc_net_params.tcl]

set testbenches [list tb_salt_conv_fc_net_input_high tb_salt_conv_fc_net_input_random tb_salt_conv_fc_net_stale_clear]
set requested_testbenches {}
set set_conditions {}
foreach arg $argv {
    if {[string match tb_salt_conv_fc_net_* $arg]} {
        lappend requested_testbenches $arg
    } elseif {[regexp {^[A-Z0-9_]+:[^:=\s]+$} $arg]} {
        lappend set_conditions $arg
    } else {
        error "unknown argument '$arg': expected a testbench name (tb_salt_conv_fc_net_*) or a NAME:value condition"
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

set ref_dir sim_1/new/net/ref

# Parameter sets: {version overrides}, the target set of salt_conv_fc_net_params.tcl (FC n_col = 4, every FIFO 16 deep,
# no scan, 16-bit time) with the NAME value pairs of overrides replaced.
# Each testbench runs its own sets and reads its own reference files (testbench_sets: reference file stem, sets).
set reset_per_sample_sets [list     {wrap {}}     {saturate {}}     {wrap {FC_NEURONS_PER_ROW 1 FC_FIFO_DEPTH 2}}     {saturate {FC_NEURONS_PER_ROW 1 FC_FIFO_DEPTH 2}} ]
set stale_clear_sets [list     {wrap {TIME_WIDTH 11 STALE_CLEAR 1}}     {saturate {TIME_WIDTH 11 STALE_CLEAR 1}} ]
set testbench_sets [dict create     tb_salt_conv_fc_net_input_high   [list salt_conv_fc_net $reset_per_sample_sets]     tb_salt_conv_fc_net_input_random [list salt_conv_fc_net $reset_per_sample_sets]     tb_salt_conv_fc_net_stale_clear  [list salt_conv_fc_net_stale_clear $stale_clear_sets] ]

# NAME value dict of the integer parameters of one set
proc salt_conv_fc_net_values {param_set} {
    lassign $param_set version overrides
    return [salt_conv_fc_net_params_with $version $overrides]
}

# NAME=value list of the integer parameters, shared by the generic and the summary line prefix
proc salt_conv_fc_net_integer_params {param_set} {
    return [salt_conv_fc_net_integer_generic [salt_conv_fc_net_values $param_set]]
}

# Output size of a conv layer: (H_in + 2P - K) / S + 1, same as SaltConvFCNet
proc conv_out_size {in_size kernel_size stride padding} {
    return [expr {($in_size + 2 * $padding - $kernel_size) / $stride + 1}]
}

proc salt_conv_fc_net_generic {param_set} {
    set v [salt_conv_fc_net_values $param_set]
    set srcs_dir [project_srcs_dir]
    set generic [salt_conv_fc_net_integer_params $param_set]

    # The reference file is not version controlled: stop with a hint instead of letting xsim fail to open it
    set ref_path [file join $srcs_dir $::ref_dir ${::reference_name}_SAT[dict get $v SATURATE].txt]
    if {![file exists $ref_path]} {
        error "reference file not found: $ref_path (generate it with scripts/net/gen_${::reference_name}_ref.py)"
    }

    # conv data files from the model's .mem folder; the FC data files from the ones gen_salt_conv_fc_net_ref.py
    # writes for every n_col (same name rule as ParamSet.stem in gen_salt_fc_ref.py; the output layer does not fire, SPK0)
    set files [salt_conv_fc_net_data_files [lindex $param_set 0]]
    set conv1_rows [conv_out_size [dict get $v IN_ROWS] [dict get $v CONV1_KERNEL_SIZE] [dict get $v CONV1_STRIDE] [dict get $v CONV1_PADDING]]
    set conv1_cols [conv_out_size [dict get $v IN_COLS] [dict get $v CONV1_KERNEL_SIZE] [dict get $v CONV1_STRIDE] [dict get $v CONV1_PADDING]]
    set conv2_rows [conv_out_size $conv1_rows [dict get $v CONV2_KERNEL_SIZE] [dict get $v CONV2_STRIDE] [dict get $v CONV2_PADDING]]
    set conv2_cols [conv_out_size $conv1_cols [dict get $v CONV2_KERNEL_SIZE] [dict get $v CONV2_STRIDE] [dict get $v CONV2_PADDING]]
    set fc_in_neurons [expr {[dict get $v CONV2_OUT_CHANNELS] * $conv2_rows * $conv2_cols}]
    set stem salt_fc_IN${fc_in_neurons}_OUT[dict get $v FC_OUT_NEURONS]_COL[dict get $v FC_NEURONS_PER_ROW]_IV[dict get $v FC_MEMBRANE_INT_WIDTH]_FV[dict get $v MEMBRANE_FRAC_WIDTH]_RD[dict get $v ROUND]_SAT[dict get $v SATURATE]_SPK0
    foreach {name suffix} {FC_WEIGHT_FILE _weight.mem FC_DECAY_FILE _decay.mem} {
        set path [file join $srcs_dir $::ref_dir $stem$suffix]
        if {![file exists $path]} {
            error "data file not found: $path"
        }
        dict set files $name $path
    }
    return "$generic [salt_conv_fc_net_file_generic $files]"
}

# tb_salt_conv_fc_net_* print the integer parameters as NAME=value, followed by a colon
proc salt_conv_fc_net_prefix {param_set} {
    return "[salt_conv_fc_net_integer_params $param_set]:"
}

# One testbench in this session: its reference file stem and parameter sets
set tb_name [lindex $testbenches 0]
if {![dict exists $testbench_sets $tb_name]} {
    error "unknown testbench '$tb_name': expected one of [dict keys $testbench_sets]"
}
lassign [dict get $testbench_sets $tb_name] reference_name param_sets

# Keep only the sets that meet every NAME:value condition from -tclargs
if {[llength $set_conditions] > 0} {
    set selected_sets {}
    foreach param_set $param_sets {
        set integer_params [salt_conv_fc_net_integer_params $param_set]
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
create_simset_if_missing $simset_name $tb_name [list net/$tb_name.sv net/tb_salt_conv_fc_net_common.svh]
run_param_sets $simset_name $tb_name $ref_dir $param_sets salt_conv_fc_net_generic salt_conv_fc_net_prefix
