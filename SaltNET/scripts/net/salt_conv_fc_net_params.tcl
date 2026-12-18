# Parameters of the whole trained network SaltConvFCNet in its target configuration, the only copy (spec:
# docs/SNN/Plan/<PS-PL Plan>-Spec/Part5, item 6). Every script that builds or simulates the network reads them here:
#   scripts/net/run_tb_salt_conv_fc_net.tcl   (variations of the target set: FC n_col 1, FIFO depth 2, scan on)
#   scripts/net/synth_salt_conv_fc_net.tcl
#   scripts/board/run_tb_board_chain.tcl
#   SaltBoard/scripts/build_bitstream.tcl
# Target configuration: pipeline R2C2 with overlap, FC n_col = 4, every FIFO 16 deep, 16-bit time, no scan
# (STALE_CLEAR = 0). The two quantized models differ in the register widths i_V and the overflow handling; which model
# folder each version uses is in quant_versions.txt.
# Sourced; not meant to be run on its own. Sources quant_versions.tcl itself.
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

source [file join [file dirname [file normalize [info script]]] .. quant_versions.tcl]

# SaltNET.srcs: this file sits in SaltNET/scripts/net
set ::salt_conv_fc_net_srcs_dir [file normalize [file join [file dirname [file normalize [info script]]] .. .. SaltNET.srcs]]

# Integer parameters of SaltConvFCNet, in the order the tb_salt_conv_fc_net_* and tb_board_chain_* summary lines print them
set ::salt_conv_fc_net_integer_names {IN_CHANNELS IN_ROWS IN_COLS
    CONV1_OUT_CHANNELS CONV1_KERNEL_SIZE CONV1_STRIDE CONV1_PADDING CONV1_MEMBRANE_INT_WIDTH
    CONV1_DECAY_TABLE_DEPTH CONV1_FIFO_DEPTH
    CONV2_OUT_CHANNELS CONV2_KERNEL_SIZE CONV2_STRIDE CONV2_PADDING CONV2_MEMBRANE_INT_WIDTH
    CONV2_DECAY_TABLE_DEPTH CONV2_FIFO_DEPTH
    FC_OUT_NEURONS FC_NEURONS_PER_ROW FC_MEMBRANE_INT_WIDTH FC_DECAY_TABLE_DEPTH FC_FIFO_DEPTH
    TIME_WIDTH WEIGHT_WIDTH MEMBRANE_FRAC_WIDTH DECAY_FRAC_WIDTH ROUND SATURATE
    READ_LATENCY COMPUTE_LATENCY OVERLAP STALE_CLEAR SCAN_CELLS_PER_TICK}

proc salt_conv_fc_net_check_version {version} {
    if {[lsearch -exact {wrap saturate} $version] < 0} {
        error "unknown version '$version': expected wrap or saturate"
    }
}

# NAME value dict of the integer parameters of the target configuration, in salt_conv_fc_net_integer_names order
proc salt_conv_fc_net_target_params {version} {
    salt_conv_fc_net_check_version $version
    if {$version eq "wrap"} {
        set widths {12 14 14}
        set saturate 0
    } else {
        set widths {9 11 11}
        set saturate 1
    }
    lassign $widths conv1_width conv2_width fc_width
    return [dict create \
        IN_CHANNELS 2 IN_ROWS 34 IN_COLS 34 \
        CONV1_OUT_CHANNELS 8 CONV1_KERNEL_SIZE 3 CONV1_STRIDE 2 CONV1_PADDING 1 CONV1_MEMBRANE_INT_WIDTH $conv1_width \
        CONV1_DECAY_TABLE_DEPTH 75 CONV1_FIFO_DEPTH 16 \
        CONV2_OUT_CHANNELS 16 CONV2_KERNEL_SIZE 3 CONV2_STRIDE 2 CONV2_PADDING 1 CONV2_MEMBRANE_INT_WIDTH $conv2_width \
        CONV2_DECAY_TABLE_DEPTH 75 CONV2_FIFO_DEPTH 16 \
        FC_OUT_NEURONS 10 FC_NEURONS_PER_ROW 4 FC_MEMBRANE_INT_WIDTH $fc_width FC_DECAY_TABLE_DEPTH 75 FC_FIFO_DEPTH 16 \
        TIME_WIDTH 16 WEIGHT_WIDTH 7 MEMBRANE_FRAC_WIDTH 0 DECAY_FRAC_WIDTH 6 ROUND 1 SATURATE $saturate \
        READ_LATENCY 2 COMPUTE_LATENCY 2 OVERLAP 1 STALE_CLEAR 0 SCAN_CELLS_PER_TICK 1]
}

# The target set with some values replaced; overrides is a NAME value list of integer parameters that must exist
proc salt_conv_fc_net_params_with {version overrides} {
    set params [salt_conv_fc_net_target_params $version]
    foreach {name value} $overrides {
        if {![dict exists $params $name]} {
            error "unknown SaltConvFCNet parameter '$name'"
        }
        dict set params $name $value
    }
    return $params
}

# NAME=value list (space separated) of the integer parameters, in salt_conv_fc_net_integer_names order
proc salt_conv_fc_net_integer_generic {params} {
    set pairs {}
    foreach name $::salt_conv_fc_net_integer_names {
        if {![dict exists $params $name]} {
            error "parameter set has no '$name'"
        }
        lappend pairs "$name=[dict get $params $name]"
    }
    if {[dict size $params] != [llength $::salt_conv_fc_net_integer_names]} {
        error "parameter set has [dict size $params] entries, expected [llength $::salt_conv_fc_net_integer_names]"
    }
    return [join $pairs " "]
}

# NAME path dict of the data files of one model, all from its exported .mem folder (out_weight.mem is packed for
# FC n_col = 4, scripts/export_mem.py --fc-cols 4); errors if a file does not exist
proc salt_conv_fc_net_data_files {version} {
    salt_conv_fc_net_check_version $version
    set data_dir [file join $::salt_conv_fc_net_srcs_dir [quant_mem_dir $version]]
    set files [dict create]
    foreach layer {CONV1 CONV2} {
        set file_prefix [string tolower $layer]
        foreach {name suffix} {WEIGHT_FILE _weight.mem THRESHOLD_FILE _threshold.mem DECAY_FILE _decay.mem} {
            dict set files ${layer}_$name [file join $data_dir $file_prefix$suffix]
        }
    }
    dict set files FC_WEIGHT_FILE [file join $data_dir out_weight.mem]
    dict set files FC_DECAY_FILE [file join $data_dir out_decay.mem]
    dict for {name path} $files {
        if {![file exists $path]} {
            error "data file not found: $path"
        }
    }
    return $files
}

# NAME="path" list (space separated) of a NAME path dict, in dict order
proc salt_conv_fc_net_file_generic {files} {
    set pairs {}
    dict for {name path} $files {
        lappend pairs "$name=\"$path\""
    }
    return [join $pairs " "]
}
