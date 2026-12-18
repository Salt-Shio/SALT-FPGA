# Synthesis + implementation (opt, place, route) of the whole trained network SaltConvFCNet
# (conv1 -> conv2 -> ConvToFCAdapter -> SaltFC (output layer) -> FCMembraneRegister), to measure timing and resources.
# Non-project mode: it does not touch SaltNET.xpr, so it can run while a simulation runs.
# The shared flow is in scripts/synth_common.tcl; general notes (how to read the reports,
# pitfalls) are in the development guide listed in docs/SNN/workflow.md.
# Usage (PowerShell; the run directory is under SaltNET.runs, which is not version controlled):
#   cd D:\Project\SALT\SALT-FPGA\SaltNET\SaltNET.runs
#   vivado -mode batch -source D:/Project/SALT/SALT-FPGA/SaltNET/scripts/net/synth_salt_conv_fc_net.tcl -tclargs saturate 4.8
#   arguments: version (wrap | saturate), clock period in ns (default 4.8: the 5 ns target with 0.2 ns kept back),
#              then optional words: synth_only (stop after synthesis), stale_clear (STALE_CLEAR = 1: every conv
#              scans its neuron memory, the FC keeps a stale mark; without it STALE_CLEAR = 0)
# Outputs go to SaltNET.runs/conv_fc_net_<version>_<period>[_stale_clear]/: info.txt (WNS, worst path of every path group below),
# one .rpt per path group, timing_summary.rpt, worst.rpt, util_synth.rpt, bram_regs.txt, util.rpt, util_hier.rpt,
# post_route.dcp.
# Path groups (from -> to; "inside" = both ends in the same instance):
#   conv1_output_to_conv2, conv2_output_to_adapter, adapter_output_to_fc, fc_output_to_membrane_register:
#       an event (or the membrane output) going down into the next instance's FIFO or register
#   conv2_ready_to_conv1   : conv2 in_ready (FIFO full) -> conv1 stall, write-back
#   adapter_ready_to_conv2 : the adapter's event register -> its in_ready -> conv2 stall, write-back
#   fc_ready_to_adapter    : SaltFC in_ready (FIFO full) -> the adapter's event register
#   fc_ready_to_conv2      : SaltFC in_ready -> the adapter's in_ready (1 LUT) -> conv2 stall, write-back
#   fc_weight_read_address : anything in SaltFC -> the address pins of its weight BRAMs (FIFO head -> y*n_in + src)
#   conv<n>_neuron_address : anything in that conv -> the address pins (read and write) of its neuron BRAMs
#                            (read: FIFO head -> CandidateGrid, or the scan address with STALE_CLEAR = 1)
#   conv<n>_neuron_enable  : anything in that conv -> the enable pins (read and write) of its neuron BRAMs
#                            (read: compute stage 2 -> stall -> read enable)
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

source [file join [file dirname [file normalize [info script]]] .. synth_common.tcl]
source [file join [file dirname [file normalize [info script]]] salt_conv_fc_net_params.tcl]

set arguments [synth_arguments $argv]
set version [dict get $arguments version]
set period [dict get $arguments period]

# Target configuration of salt_conv_fc_net_params.tcl (FC n_col = 4, every FIFO 16 deep), STALE_CLEAR from the
# arguments; data files from the model's .mem folder (out_weight.mem is packed for n_col = 4)
set params [salt_conv_fc_net_params_with $version [list STALE_CLEAR [dict get $arguments stale_clear]]]
set generics [split [salt_conv_fc_net_integer_generic $params] " "]
dict for {name path} [salt_conv_fc_net_data_files $version] {
    lappend generics [synth_data_file_generic $name $path]
}

synth_enter_run_dir [synth_run_name conv_fc_net $arguments]
synth_top SaltConvFCNet $generics
if {[dict get $arguments synth_only]} {
    return
}
synth_implement $period

set conv1_cells    [synth_instance_cells conv1]
set conv2_cells    [synth_instance_cells conv2]
set adapter_cells  [synth_instance_cells conv_to_fc]
set fc_cells       [synth_instance_cells fc]
set register_cells [synth_instance_cells membrane_register]
synth_report [synth_header $arguments] [list \
    [list conv1_output_to_conv2           $conv1_cells   $conv2_cells] \
    [list conv2_ready_to_conv1            $conv2_cells   $conv1_cells] \
    [list conv2_output_to_adapter         $conv2_cells   $adapter_cells] \
    [list adapter_ready_to_conv2          $adapter_cells $conv2_cells] \
    [list adapter_output_to_fc            $adapter_cells $fc_cells] \
    [list fc_ready_to_adapter             $fc_cells      $adapter_cells] \
    [list fc_ready_to_conv2               $fc_cells      $conv2_cells] \
    [list fc_output_to_membrane_register  $fc_cells      $register_cells] \
    [list conv1_inside                    $conv1_cells   $conv1_cells] \
    [list conv2_inside                    $conv2_cells   $conv2_cells] \
    [list adapter_inside                  $adapter_cells $adapter_cells] \
    [list fc_inside                       $fc_cells      $fc_cells] \
    [list membrane_register_inside        $register_cells $register_cells] \
    [list fc_weight_read_address          $fc_cells      [synth_bram_address_pins fc/weight_memory]] \
    [list conv1_neuron_address            $conv1_cells   [synth_bram_address_pins conv1/*neuron_memory]] \
    [list conv1_neuron_enable             $conv1_cells   [synth_bram_pins conv1/*neuron_memory EN*]] \
    [list conv2_neuron_address            $conv2_cells   [synth_bram_address_pins conv2/*neuron_memory]] \
    [list conv2_neuron_enable             $conv2_cells   [synth_bram_pins conv2/*neuron_memory EN*]] \
]
