# ==============================================================================
# ArtixHFT-TickToTrade — Vivado Non-Project Mode Build Script
# Target Board : Alientek DaVinci (正点原子达芬奇)
# Target Device: xc7a35tfgg484-2 (Artix-7, Speed Grade -2)
# Target Clock : 125.0 MHz (8.0 ns GMII/RGMII Gigabit Ethernet line rate)
# ==============================================================================

set part_name "xc7a35tfgg484-2"
set top_module "artixhft_top"
set out_dir "build/vivado"

file mkdir $out_dir
set_part $part_name

# 1. Read SystemVerilog RTL in dependency order
read_verilog -sv [list \
    rtl/pkg/hft_pkg.sv \
    rtl/net/crc32_eth.sv \
    rtl/net/eth_udp_itch_parser.sv \
    rtl/book/hardware_order_book.sv \
    rtl/strat/strategy_risk_engine.sv \
    rtl/net/eth_udp_ouch_tx.sv \
    rtl/top/artixhft_top.sv \
]

# 2. 125 MHz Gigabit Ethernet GMII clock constraint (8.000 ns period)
set xdc_file "$out_dir/timing_125mhz.xdc"
set fp [open $xdc_file w]
puts $fp "create_clock -period 8.000 -name gmii_clk [get_ports clk_i]"
puts $fp "set_property CFGBVS VCCO [current_design]"
puts $fp "set_property CONFIG_VOLTAGE 3.3 [current_design]"
close $fp
read_xdc $xdc_file

# 3. Synthesis & Implementation
synth_design -top $top_module -part $part_name -flatten_hierarchy rebuilt
write_checkpoint -force "$out_dir/post_synth.dcp"
report_utilization -file "$out_dir/post_synth_util.rpt"
report_timing_summary -file "$out_dir/post_synth_timing.rpt"

opt_design
place_design -directive Explore
phys_opt_design -directive AggressiveExplore
route_design -directive Explore

write_checkpoint -force "$out_dir/post_route.dcp"
report_utilization -file "$out_dir/post_route_util.rpt"
report_timing_summary -file "$out_dir/post_route_timing.rpt"
report_power -file "$out_dir/post_route_power.rpt"

# 4. Automated Timing Gate (WNS >= 0.000 ns @ 125 MHz)
set wns [get_property SLACK [get_timing_paths -max_paths 1 -nworst 1 -setup]]
puts "======================================================================"
puts "ArtixHFT-TickToTrade Post-Route WNS @ 125 MHz: $wns ns"
puts "======================================================================"
if {$wns < 0.0} {
    puts "ERROR: Timing violation detected (WNS = $wns ns < 0.0 ns)!"
    exit 1
}

puts "SUCCESS: 125 MHz Gigabit Ethernet timing closed with WNS = $wns ns."
