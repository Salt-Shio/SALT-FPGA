# Create the on-board Vivado project SaltBoard (spec: docs/SNN/Plan/<PS-PL Plan>-Spec/Part2, Part 2 transfer on board;
# Part5, Part 5 network on board: DMA stream 128 bits, GPIO channel 2 3 bits, the network chain instead of the bare player).
# The project goes to SaltBoard/project/ (not in git); an existing one is deleted first, so this script is the
# only source of truth for the block design. Settings changed in the GUI must be written back here.
#
# What it builds:
#   block design salt_board : Zynq PS, AXI GPIO, AXI BRAM Controller + Block Memory Generator (input BRAM),
#                             AXI DMA (simple mode, S2MM only). Lines going to BoardChain are external ports.
#   top SaltBoardTop        : SaltBoard/rtl/SaltBoardTop.sv, instantiates salt_board_wrapper and BoardChain.
#   SaltNET RTL             : every .sv under SaltNET/SaltNET.srcs/sources_1/new/{lib,conv,fc,net,board} (the same folders
#                             the SaltNET scripts read), referenced, not copied. The network parameters and data files
#                             are set by build_bitstream.tcl (one bitstream per model version).
# Ends with validate_bd_design and writes SaltBoard/project/bram_portb.txt (interface parameters of the input BRAM
# port B, to check that its address is in bytes).
#
# Usage (from SaltBoard/project, so that the Vivado log and journal land there):
#   vivado -mode batch -source ../scripts/create_project.tcl
# Then build the bitstream with build_bitstream.tcl (once per version: wrap, saturate).
# This file is ASCII only: Vivado reads Tcl sources in the system code page, not UTF-8.

set board_dir [file normalize [file join [file dirname [info script]] ..]]
set project_dir [file join $board_dir project]
set saltnet_rtl_dir [file normalize [file join $board_dir .. SaltNET SaltNET.srcs sources_1 new]]
set saltnet_rtl_folders {lib conv fc net board}

set project_name SaltBoard
set part xck26-sfvc784-2LV-c
set bd_name salt_board

# pl_clk0 asked from the PS PLL; the .dtbo sets the same clock when the bitstream is loaded
set pl_clk_mhz 125

# Address map (the C program net_test.c uses the same numbers)
set bram_base 0xA0000000
set bram_range 16K
set gpio_base 0xA0010000
set gpio_range 64K
set dma_base 0xA0020000
set dma_range 64K

# ---------------------------------------------------------------
# Project
# ---------------------------------------------------------------
file mkdir $project_dir
if {[file exists [file join $project_dir $project_name.xpr]]} {
    foreach item {SaltBoard.xpr SaltBoard.srcs SaltBoard.gen SaltBoard.runs SaltBoard.cache SaltBoard.hw SaltBoard.ip_user_files SaltBoard.sim} {
        file delete -force [file join $project_dir $item]
    }
}
create_project $project_name $project_dir -part $part -force
set_property board_part xilinx.com:kv260_som:part0:1.4 [current_project]
set_property board_connections {som240_1_connector xilinx.com:kv260_carrier:som240_1_connector:1.3} [current_project]

# ---------------------------------------------------------------
# Block design
# ---------------------------------------------------------------
create_bd_design $bd_name

# PS: board preset first (DDR, MIO), then only the ports this design uses
set ps [create_bd_cell -type ip -vlnv xilinx.com:ip:zynq_ultra_ps_e ps]
apply_bd_automation -rule xilinx.com:bd_rule:zynq_ultra_ps_e -config {apply_board_preset "1"} $ps
set_property -dict [list \
    CONFIG.PSU__USE__M_AXI_GP0 {1} \
    CONFIG.PSU__MAXIGP0__DATA_WIDTH {32} \
    CONFIG.PSU__USE__M_AXI_GP1 {0} \
    CONFIG.PSU__USE__M_AXI_GP2 {0} \
    CONFIG.PSU__USE__S_AXI_GP0 {1} \
    CONFIG.PSU__SAXIGP0__DATA_WIDTH {128} \
    CONFIG.PSU__USE__IRQ0 {0} \
    CONFIG.PSU__USE__IRQ1 {0} \
    CONFIG.PSU__FPGA_PL0_ENABLE {1} \
    CONFIG.PSU__FPGA_PL1_ENABLE {0} \
    CONFIG.PSU__FPGA_PL2_ENABLE {0} \
    CONFIG.PSU__FPGA_PL3_ENABLE {0} \
    CONFIG.PSU__CRL_APB__PL0_REF_CTRL__FREQMHZ $pl_clk_mhz \
] $ps

# AXI GPIO: channel 1 PS -> PL (32 bits, all outputs), channel 2 PL -> PS (3 bits, all inputs: send_done,
# last_accepted, idle)
set gpio [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_gpio gpio]
set_property -dict [list \
    CONFIG.C_IS_DUAL {1} \
    CONFIG.C_GPIO_WIDTH {32} \
    CONFIG.C_ALL_OUTPUTS {1} \
    CONFIG.C_DOUT_DEFAULT {0x00000000} \
    CONFIG.C_GPIO2_WIDTH {3} \
    CONFIG.C_ALL_INPUTS_2 {1} \
    CONFIG.C_INTERRUPT_PRESENT {0} \
] $gpio

# Input BRAM: port A through the AXI BRAM Controller (PS writes), port B to the player (reads)
set bram_ctrl [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_bram_ctrl bram_ctrl]
set_property -dict [list \
    CONFIG.PROTOCOL {AXI4} \
    CONFIG.DATA_WIDTH {64} \
    CONFIG.SINGLE_PORT_BRAM {1} \
    CONFIG.ECC_TYPE {0} \
] $bram_ctrl

set input_bram [create_bd_cell -type ip -vlnv xilinx.com:ip:blk_mem_gen input_bram]
set_property -dict [list \
    CONFIG.use_bram_block {BRAM_Controller} \
    CONFIG.Memory_Type {True_Dual_Port_RAM} \
    CONFIG.Enable_32bit_Address {true} \
    CONFIG.Register_PortA_Output_of_Memory_Core {false} \
    CONFIG.Register_PortB_Output_of_Memory_Core {false} \
    CONFIG.EN_SAFETY_CKT {false} \
] $input_bram
connect_bd_intf_net [get_bd_intf_pins bram_ctrl/BRAM_PORTA] [get_bd_intf_pins input_bram/BRAM_PORTA]

# AXI DMA: simple (direct register) mode, stream to memory only, 128-bit stream (a ResultSender word) and 128-bit
# memory side (as wide as S_AXI_HPC0_FPD), 26-bit length register
set dma [create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma dma]
set_property -dict [list \
    CONFIG.c_include_sg {0} \
    CONFIG.c_include_mm2s {0} \
    CONFIG.c_include_s2mm {1} \
    CONFIG.c_sg_length_width {26} \
    CONFIG.c_addr_width {32} \
    CONFIG.c_s_axis_s2mm_tdata_width {128} \
    CONFIG.c_m_axi_s2mm_data_width {128} \
    CONFIG.c_include_s2mm_dre {0} \
] $dma

# PS -> GPIO, BRAM Controller, DMA registers through M_AXI_HPM0_FPD; DMA -> DDR through S_AXI_HPC0_FPD.
# The automation adds the SmartConnects and a proc_sys_reset driven by pl_resetn0, all clocked by pl_clk0.
set clk_rule {Clk_master {/ps/pl_clk0} Clk_slave {/ps/pl_clk0} Clk_xbar {/ps/pl_clk0}}
foreach slave {gpio/S_AXI bram_ctrl/S_AXI dma/S_AXI_LITE} {
    apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
        -config [concat {Master {/ps/M_AXI_HPM0_FPD} Slave} [list /$slave] $clk_rule {intc_ip {Auto} master_apm {0}}] \
        [get_bd_intf_pins $slave]
}
apply_bd_automation -rule xilinx.com:bd_rule:axi4 \
    -config [concat {Master {/dma/M_AXI_S2MM} Slave {/ps/S_AXI_HPC0_FPD}} $clk_rule {intc_ip {Auto} master_apm {0}}] \
    [get_bd_intf_pins ps/S_AXI_HPC0_FPD]

# External ports to SaltBoardTop
create_bd_port -dir O -type clk clk
connect_bd_net [get_bd_pins ps/pl_clk0] [get_bd_ports clk]

create_bd_port -dir O -from 31 -to 0 gpio_out
connect_bd_net [get_bd_pins gpio/gpio_io_o] [get_bd_ports gpio_out]
create_bd_port -dir I -from 2 -to 0 gpio_in
connect_bd_net [get_bd_pins gpio/gpio2_io_i] [get_bd_ports gpio_in]

make_bd_intf_pins_external [get_bd_intf_pins input_bram/BRAM_PORTB]
set_property name player_bram [get_bd_intf_ports -of_objects [get_bd_intf_nets -of_objects [get_bd_intf_pins input_bram/BRAM_PORTB]]]
# An external BRAM port has 32-bit, 8 KB defaults; port B must match port A (64-bit words, 16 KB).
# MEM_ADDRESS_MODE is read-only here; the IP reports BYTE_ADDRESS for port B in bram_portb.txt.
set_property -dict [list \
    CONFIG.MEM_WIDTH {64} \
    CONFIG.MEM_SIZE {16384} \
    CONFIG.MASTER_TYPE {BRAM_CTRL} \
    CONFIG.READ_LATENCY {1} \
] [get_bd_intf_ports player_bram]

make_bd_intf_pins_external [get_bd_intf_pins dma/S_AXIS_S2MM]
set_property name result_axis [get_bd_intf_ports -of_objects [get_bd_intf_nets -of_objects [get_bd_intf_pins dma/S_AXIS_S2MM]]]
set_property CONFIG.ASSOCIATED_BUSIF {result_axis} [get_bd_ports clk]

# Address map
assign_bd_address -offset $bram_base -range $bram_range -target_address_space [get_bd_addr_spaces ps/Data] \
    [get_bd_addr_segs bram_ctrl/S_AXI/Mem0] -force
assign_bd_address -offset $gpio_base -range $gpio_range -target_address_space [get_bd_addr_spaces ps/Data] \
    [get_bd_addr_segs gpio/S_AXI/Reg] -force
assign_bd_address -offset $dma_base -range $dma_range -target_address_space [get_bd_addr_spaces ps/Data] \
    [get_bd_addr_segs dma/S_AXI_LITE/Reg] -force
assign_bd_address -target_address_space [get_bd_addr_spaces dma/Data_S2MM]

validate_bd_design
save_bd_design

# Interface parameters of both input BRAM ports as the IP sees them (spec item 4: port B address in bytes,
# 64-bit words, read latency 1)
set fp [open [file join $project_dir bram_portb.txt] w]
foreach port {BRAM_PORTA BRAM_PORTB} {
    foreach property [lsort [list_property [get_bd_intf_pins input_bram/$port]]] {
        if {[string match CONFIG.* $property]} {
            puts $fp "$port $property [get_property $property [get_bd_intf_pins input_bram/$port]]"
        }
    }
}
close $fp

# ---------------------------------------------------------------
# Sources
# ---------------------------------------------------------------
set bd_file [get_files $bd_name.bd]
generate_target all $bd_file
add_files -norecurse [make_wrapper -files $bd_file -top]
set rtl_files [list [file join $board_dir rtl SaltBoardTop.sv]]
foreach rtl_folder $saltnet_rtl_folders {
    set rtl_files [concat $rtl_files [lsort [glob [file join $saltnet_rtl_dir $rtl_folder *.sv]]]]
}
add_files -norecurse $rtl_files
set_property top SaltBoardTop [current_fileset]
update_compile_order -fileset sources_1
