# ==============================================================================
# ArtixHFT-TickToTrade v1.1 — Vivado Non-Project Mode Build Script
# Target Board : Alientek DaVinci (正点原子达芬奇)
# Target Device: xc7a35tfgg484-2 (Artix-7, Speed Grade -2)
# Ethernet PHY : Realtek RTL8211E (125.0 MHz DDR RGMII)
# ==============================================================================

set part_name "xc7a35tfgg484-2"
set top_module "artixhft_davinci_top"
set out_dir "build/vivado"

file mkdir $out_dir
set_part $part_name

# 1. Read SystemVerilog RTL (core + Artix-7 IDDR/ODDR RGMII bridge + board top)
read_verilog -sv [list \
    rtl/pkg/hft_pkg.sv \
    rtl/net/crc32_eth.sv \
    rtl/net/eth_udp_itch_parser.sv \
    rtl/book/hardware_order_book.sv \
    rtl/strat/strategy_risk_engine.sv \
    rtl/net/eth_udp_ouch_tx.sv \
    rtl/top/artixhft_top.sv \
    rtl/phy/rgmii_to_gmii_bridge.sv \
    rtl/phy/eth_preamble_framer.sv \
    rtl/top/artixhft_davinci_top.sv \
]

# 2. Read Alientek DaVinci RGMII timing & I/O constraints
read_xdc constraints/davinci_xc7a35t_rgmii.xdc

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
puts "ArtixHFT-TickToTrade v1.1 Post-Route WNS @ 125 MHz: $wns ns"
puts "======================================================================"
if {$wns < 0.0} {
    puts "ERROR: Timing violation detected (WNS = $wns ns < 0.0 ns)!"
    exit 1
}

puts "SUCCESS: 125 MHz RGMII timing closed with WNS = $wns ns."
puts "NOTE: Uncomment verified PACKAGE_PIN bindings in constraints/davinci_xc7a35t_rgmii.xdc before write_bitstream."
