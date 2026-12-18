# Build one SaltBoard bitstream (spec: docs/SNN/Plan/<PS-PL Plan>-Spec/Part2, Part 2 transfer on board; Part5, Part 5
# network on board, items 6 and 9): set the network parameters of the chosen model version on the top SaltBoardTop,
# then synthesis, place and route, write_bitstream with a .bin, and copy the .bin to
# SaltBoard/app_bundle/salt-board-<version>.bit.bin (load-salt-board.sh <version> loads it; not in git).
# The network parameters (target configuration) and data files come from SaltNET/scripts/net/salt_conv_fc_net_params.tcl,
# the same values the SaltNET simulations use. Run create_project.tcl first.
#
# Reports go to SaltBoard/project/reports/<version>/:
#   info.txt            : version, routed WNS, WHS, and whether timing is met
#   timing_summary.rpt, worst.rpt (10 worst setup paths), worst_hold.rpt (10 worst hold paths), util.rpt,
#   util_hier.rpt (per instance, down to the network layers)
# Stops with an error when the routed design misses timing (WNS < 0 or WHS < 0); no .bin is copied then.
#
# Usage (from SaltBoard/project):
#   vivado -mode batch -source ../scripts/build_bitstream.tcl -tclargs <version> [<jobs>]
#   version: wrap or saturate (quant_versions.txt names)
#   jobs: parallel jobs for launch_runs, default 4
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set board_dir [file normalize [file join [file dirname [info script]] ..]]
source [file join $board_dir .. SaltNET scripts net salt_conv_fc_net_params.tcl]

if {[llength $argv] < 1 || [llength $argv] > 2} {
    error "usage: -tclargs <wrap|saturate> \[<jobs>\]"
}
set version [lindex $argv 0]
salt_conv_fc_net_check_version $version
set jobs [expr {[llength $argv] > 1 ? [lindex $argv 1] : 4}]

set project_dir [file join $board_dir project]
set report_dir [file join $project_dir reports $version]
set bundle_bin [file join $board_dir app_bundle salt-board-$version.bit.bin]

open_project [file join $project_dir SaltBoard.xpr]

# Network parameters of this version on the top (SaltBoardTop passes them to BoardChain and SaltConvFCNet)
set generic "[salt_conv_fc_net_integer_generic [salt_conv_fc_net_target_params $version]] [salt_conv_fc_net_file_generic [salt_conv_fc_net_data_files $version]]"
set_property generic $generic [get_filesets sources_1]

# write_bitstream also writes a .bin (the format GENX320 loads with xmutil loadapp)
set_property STEPS.WRITE_BITSTREAM.ARGS.BIN_FILE true [get_runs impl_1]

reset_run synth_1
launch_runs synth_1 -jobs $jobs
wait_on_run synth_1
if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    error "synth_1 failed: see [get_property DIRECTORY [get_runs synth_1]]/runme.log"
}

launch_runs impl_1 -to_step write_bitstream -jobs $jobs
wait_on_run impl_1
if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    error "impl_1 failed: see [get_property DIRECTORY [get_runs impl_1]]/runme.log"
}

# Reports from the routed design
open_run impl_1
file mkdir $report_dir
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
set whs [get_property SLACK [get_timing_paths -max_paths 1 -hold]]
set met [expr {$wns >= 0 && $whs >= 0}]
set fp [open [file join $report_dir info.txt] w]
puts $fp "version $version"
puts $fp "route wns $wns"
puts $fp "route whs $whs"
puts $fp "timing met $met"
close $fp
report_timing_summary -file [file join $report_dir timing_summary.rpt]
report_timing -max_paths 10 -nworst 1 -file [file join $report_dir worst.rpt]
report_timing -hold -max_paths 10 -nworst 1 -file [file join $report_dir worst_hold.rpt]
report_utilization -file [file join $report_dir util.rpt]
report_utilization -hierarchical -hierarchical_depth 4 -file [file join $report_dir util_hier.rpt]

if {!$met} {
    error "timing not met: WNS $wns, WHS $whs (reports in $report_dir)"
}

set bins [glob -nocomplain [file join [get_property DIRECTORY [get_runs impl_1]] *.bin]]
if {[llength $bins] != 1} {
    error "expected one .bin in impl_1, found: $bins"
}
file mkdir [file dirname $bundle_bin]
file copy -force [lindex $bins 0] $bundle_bin
puts "bitstream: $bundle_bin"
