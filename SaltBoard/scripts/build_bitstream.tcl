# Build the SaltBoard bitstream (spec: docs/SNN/Plan/<PS-PL Plan>-Spec/Part2, Part 2 transfer on board):
# synthesis, place and route, write_bitstream with a .bin, then copy the .bin to
# SaltBoard/app_bundle/salt-board.bit.bin (the file xmutil loadapp loads; not in git).
# Run create_project.tcl first.
#
# Reports go to SaltBoard/project/reports/:
#   info.txt            : routed WNS, WHS, and whether timing is met
#   timing_summary.rpt, worst.rpt (10 worst setup paths), util.rpt, util_hier.rpt (per instance)
# Stops with an error when the routed design misses timing (WNS < 0 or WHS < 0); no .bin is copied then.
#
# Usage (from SaltBoard/project):
#   vivado -mode batch -source ../scripts/build_bitstream.tcl [-tclargs <jobs>]
#   jobs: parallel jobs for launch_runs, default 4
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set board_dir [file normalize [file join [file dirname [info script]] ..]]
set project_dir [file join $board_dir project]
set report_dir [file join $project_dir reports]
set bundle_bin [file join $board_dir app_bundle salt-board.bit.bin]
set jobs [expr {[llength $argv] > 0 ? [lindex $argv 0] : 4}]

open_project [file join $project_dir SaltBoard.xpr]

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
puts $fp "route wns $wns"
puts $fp "route whs $whs"
puts $fp "timing met $met"
close $fp
report_timing_summary -file [file join $report_dir timing_summary.rpt]
report_timing -max_paths 10 -nworst 1 -file [file join $report_dir worst.rpt]
report_utilization -file [file join $report_dir util.rpt]
report_utilization -hierarchical -hierarchical_depth 3 -file [file join $report_dir util_hier.rpt]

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
