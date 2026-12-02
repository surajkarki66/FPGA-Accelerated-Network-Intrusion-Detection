# Create the PYNQ-Z1 (Zynq-7020) Vivado project + FNN block design (PYNQ overlay).


if {$argc < 3} {
  puts "USAGE: create_bd.tcl -tclargs <proj_dir> <ip_repo> <part> \[bd_name\]"
  exit 1
}

set proj_dir   [file normalize [lindex $argv 0]]
set ip_repo    [file normalize [lindex $argv 1]]
set part       [lindex $argv 2]
set bd_name    [expr {$argc >= 4 ? [lindex $argv 3] : "fnn_bd"}]

set proj_name  [file tail $proj_dir]
set xpr        [file join $proj_dir ${proj_name}.xpr]
set comp_xml   [file join $ip_repo component.xml]

if {![file exists $comp_xml]} {
  puts "ERROR: missing $comp_xml — run board/package_fpga_top.sh first"
  exit 1
}

puts "Creating project $xpr"
puts "  IP_REPO=$ip_repo"
puts "  PART=$part"
puts "  BD=$bd_name"

file mkdir $proj_dir
create_project $proj_name $proj_dir -part $part -force
if {![string match "zynq" [get_property FAMILY [get_parts $part]]]} {
  puts "ERROR: $part is not a Zynq-7000 device (PYNQ-Z1 uses xc7z020clg400-1)"
  exit 1
}
set_property target_language Verilog [current_project]
set_property ip_repo_paths [list $ip_repo] [current_project]
update_ip_catalog -rebuild

create_bd_design $bd_name
current_bd_design $bd_name

# --- Zynq-7000 processing system (PYNQ-Z1) ---
set ps        processing_system7_0
set gp_master /$ps/M_AXI_GP0
set hp_slave  $ps/S_AXI_HP0
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 $ps
apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 -config [list \
  make_external {FIXED_IO, DDR} \
  apply_board_preset 0 \
  Master {Disable} Slave {Disable} \
] [get_bd_cells $ps]
# PYNQ-Z1: 50 MHz PS clock, 512 MiB DDR3. These are only recorded in the .hwh;
# the PYNQ image's FSBL does the real DDR/MIO setup.
set_property -dict [list \
  CONFIG.PCW_USE_M_AXI_GP0 {1} \
  CONFIG.PCW_USE_S_AXI_HP0 {1} \
  CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {64} \
  CONFIG.PCW_EN_CLK0_PORT {1} \
  CONFIG.PCW_EN_RST0_PORT {1} \
  CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
  CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ {50} \
  CONFIG.PCW_UIPARAM_DDR_PARTNO {MT41K256M16 RE-125} \
] [get_bd_cells $ps]

# --- FNN IP ---
create_bd_cell -type ip -vlnv user.org:user:fpga_top:1.0 fpga_top_0

# --- AXI DMA (simple mode) for the AXI-Stream data path ---
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 axi_dma_0
set_property -dict [list \
  CONFIG.c_include_sg {0} \
  CONFIG.c_sg_length_width {26} \
  CONFIG.c_addr_width {32} \
  CONFIG.c_m_axi_mm2s_data_width {32} \
  CONFIG.c_m_axis_mm2s_tdata_width {32} \
  CONFIG.c_m_axi_s2mm_data_width {32} \
  CONFIG.c_s_axis_s2mm_tdata_width {32} \
  CONFIG.c_mm2s_burst_size {64} \
  CONFIG.c_s2mm_burst_size {64} \
] [get_bd_cells axi_dma_0]

# DMA control registers: M_AXI_GP0 → new SmartConnect → S_AXI_LITE
# (also creates proc_sys_reset and wires FCLK_CLK0 to the DMA)
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
  Clk_master {Auto} \
  Clk_slave {Auto} \
  Clk_xbar {Auto} \
  Master $gp_master \
  Slave {/axi_dma_0/S_AXI_LITE} \
  ddr_seg {Auto} \
  intc_ip {New AXI SmartConnect} \
  master_apm {0} \
] [get_bd_intf_pins axi_dma_0/S_AXI_LITE]

# DMA memory masters → new SmartConnect → S_AXI_HP0 (DDR)
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
  Clk_master {Auto} \
  Clk_slave {Auto} \
  Clk_xbar {Auto} \
  Master {/axi_dma_0/M_AXI_MM2S} \
  Slave /$hp_slave \
  ddr_seg {Auto} \
  intc_ip {New AXI SmartConnect} \
  master_apm {0} \
] [get_bd_intf_pins $hp_slave]

set hp_smc [get_bd_cells -of_objects [get_bd_intf_pins -of_objects \
  [get_bd_intf_nets -of_objects [get_bd_intf_pins $hp_slave]] \
  -filter {MODE == Master}]]
apply_bd_automation -rule xilinx.com:bd_rule:axi4 -config [list \
  Clk_master {Auto} \
  Clk_slave {Auto} \
  Clk_xbar {Auto} \
  Master {/axi_dma_0/M_AXI_S2MM} \
  Slave /$hp_slave \
  ddr_seg {Auto} \
  intc_ip [list $hp_smc] \
  master_apm {0} \
] [get_bd_intf_pins axi_dma_0/M_AXI_S2MM]

# Streams
connect_bd_intf_net [get_bd_intf_pins axi_dma_0/M_AXIS_MM2S] [get_bd_intf_pins fpga_top_0/s_axis]
connect_bd_intf_net [get_bd_intf_pins fpga_top_0/m_axis] [get_bd_intf_pins axi_dma_0/S_AXIS_S2MM]

# fpga_top clock / reset: same FCLK_CLK0 domain and peripheral reset as the DMA
set pl_clk [get_bd_nets -of_objects [get_bd_pins axi_dma_0/s_axi_lite_aclk]]
connect_bd_net -net $pl_clk [get_bd_pins fpga_top_0/clk]
set rstn [get_bd_nets -of_objects [get_bd_pins axi_dma_0/axi_resetn]]
connect_bd_net -net $rstn [get_bd_pins fpga_top_0/rst_n]

# Auto-assign addresses (PYNQ reads them from the .hwh)
assign_bd_address
foreach seg [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces $ps/Data]] {
  puts "ADDR $seg offset=[get_property OFFSET $seg] range=[get_property RANGE $seg]"
}

regenerate_bd_layout
validate_bd_design
save_bd_design

# HDL wrapper as top
set wrapper [make_wrapper -files [get_files ${bd_name}.bd] -top]
add_files -norecurse $wrapper
set_property top ${bd_name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

save_bd_design
puts "XPR_OK=$xpr"
puts "TOP=${bd_name}_wrapper"
exit 0
