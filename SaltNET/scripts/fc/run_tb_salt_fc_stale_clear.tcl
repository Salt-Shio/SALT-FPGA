# Run tb_salt_fc_stale_clear once per parameter set, using simulation set sim_salt_fc_stale_clear of the SaltNET project.
# SaltFC with the stale mark on (STALE_CLEAR = 1): one long input without reset, 11-bit time, with gaps long enough for the
# time stamps to wrap between two FC events.
# Generate the reference files first (WSL): gen_salt_fc_stale_clear_ref.py (also writes the weight and decay files next
# to them). The parameter list below must match PARAM_SETS in that script.
# The first run creates the simulation set (sim_common.tcl registers all RTL in sources_1); later runs skip that.
# Compile runs once; each parameter set changes the simset generic, then elaborates and simulates.
# Usage:
#   PowerShell (batch mode, close the GUI first):
#       cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.sim
#       vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/fc/run_tb_salt_fc_stale_clear.tcl
#   Do not source this from the GUI Tcl console (see run_tb_salt_fc_no_spike.tcl).
# Outputs go to SaltNET.sim/sim_salt_fc_stale_clear/behav/xsim; each set is judged from simulate.log right after it runs.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set scripts_dir [file dirname [file normalize [info script]]]
source [file join $scripts_dir .. sim_common.tcl]

set simset_name sim_salt_fc_stale_clear
set ref_dir sim_1/new/fc/ref

# IN_NEURONS OUT_NEURONS NEURONS_PER_ROW TIME_WIDTH WEIGHT_WIDTH MEMBRANE_INT_WIDTH MEMBRANE_FRAC_WIDTH
# DECAY_FRAC_WIDTH DECAY_TABLE_DEPTH ROUND SATURATE FIFO_DEPTH: the trained output layer, wrap and saturate,
# n_col = 4 (3 rows) and n_col = 1 (10 rows: with R = 2 the rows of a marked event are still in the pipeline when
# the next event is taken).
# READ_LATENCY, COMPUTE_LATENCY, OVERLAP are added below.
set base_param_sets {
    {1296 10 4 11 7 14 0 6 75 1 0 16}
    {1296 10 1 11 7 14 0 6 75 1 0 16}
    {1296 10 4 11 7 11 0 6 75 1 1 16}
    {1296 10 1 11 7 11 0 6 75 1 1 16}
}

# {2 2 1} is the setting of SaltConvFCNet; {1 1 0} is the shortest pipeline (L = 1).
set pipeline_configs {{2 2 1} {1 1 0}}
set param_sets {}
foreach base_set $base_param_sets {
    foreach pipeline_config $pipeline_configs {
        lappend param_sets [concat $base_set $pipeline_config]
    }
}

# NAME=value list of the integer parameters, shared by the generic and the summary line prefix
proc salt_fc_stale_clear_integer_params {param_set} {
    lassign $param_set in_neurons out_neurons neurons_per_row time_width weight_width membrane_int_width \
        membrane_frac_width decay_frac_width decay_table_depth round saturate fifo_depth read_latency \
        compute_latency overlap
    return "IN_NEURONS=$in_neurons OUT_NEURONS=$out_neurons NEURONS_PER_ROW=$neurons_per_row TIME_WIDTH=$time_width WEIGHT_WIDTH=$weight_width MEMBRANE_INT_WIDTH=$membrane_int_width MEMBRANE_FRAC_WIDTH=$membrane_frac_width DECAY_FRAC_WIDTH=$decay_frac_width DECAY_TABLE_DEPTH=$decay_table_depth ROUND=$round SATURATE=$saturate FIFO_DEPTH=$fifo_depth READ_LATENCY=$read_latency COMPUTE_LATENCY=$compute_latency OVERLAP=$overlap"
}

# Data file name rule: same as StaleClearParamSet.stem in gen_salt_fc_stale_clear_ref.py
proc salt_fc_stale_clear_generic {param_set} {
    lassign $param_set in_neurons out_neurons neurons_per_row time_width weight_width membrane_int_width \
        membrane_frac_width decay_frac_width decay_table_depth round saturate
    set stem salt_fc_stale_clear_IN${in_neurons}_OUT${out_neurons}_COL${neurons_per_row}_IV${membrane_int_width}_FV${membrane_frac_width}_RD${round}_SAT${saturate}
    set generic [salt_fc_stale_clear_integer_params $param_set]
    foreach {name suffix} {WEIGHT_FILE _weight.mem DECAY_FILE _decay.mem} {
        set path [file join [project_srcs_dir] $::ref_dir $stem$suffix]
        if {![file exists $path]} {
            error "data file not found: $path"
        }
        append generic " $name=\"$path\""
    }
    return $generic
}

# tb_salt_fc_stale_clear prints the integer parameters as NAME=value, followed by a colon
proc salt_fc_stale_clear_prefix {param_set} {
    return "[salt_fc_stale_clear_integer_params $param_set]:"
}

open_saltnet_project
create_simset_if_missing $simset_name tb_salt_fc_stale_clear {fc/tb_salt_fc_stale_clear.sv fc/tb_salt_fc_update_lines.svh
    fc/tb_salt_fc_membrane_check.svh fc/tb_salt_fc_idle_check.svh}

run_param_sets $simset_name tb_salt_fc_stale_clear $ref_dir $param_sets salt_fc_stale_clear_generic \
    salt_fc_stale_clear_prefix
