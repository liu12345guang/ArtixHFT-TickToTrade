# ==============================================================================
# ArtixHFT-TickToTrade v1.1 — Timing, RGMII DDR & Pin Constraints
# Target Board : Alientek DaVinci (正点原子达芬奇)
# Target Device: xc7a35tfgg484-2 (Artix-7, Speed Grade -2)
# Ethernet PHY : Realtek RTL8211E (1000BASE-T RGMII, 125 MHz DDR)
# ==============================================================================

# ------------------------------------------------------------------------------
# 1. Clock Definitions
# ------------------------------------------------------------------------------
# 50 MHz on-board crystal oscillator
create_clock -period 20.000 -name sys_clk_50m [get_ports sys_clk_i]

# 125 MHz Gigabit Ethernet RGMII RX clock from RTL8211E
create_clock -period 8.000 -name eth_rxc [get_ports eth_rxc_i]

# Forwarded 125 MHz RGMII TX clock driven by ODDR
create_generated_clock -name eth_txc \
    -source [get_pins u_rgmii_bridge/u_oddr_txc/C] \
    -divide_by 1 \
    [get_ports eth_txc_o]

set_clock_groups -asynchronous \
    -group [get_clocks sys_clk_50m] \
    -group [get_clocks {eth_rxc eth_txc}]

# ------------------------------------------------------------------------------
# 2. RGMII 125 MHz DDR I/O Timing Constraints (RTL8211E Center-Aligned RX/TX)
# ------------------------------------------------------------------------------
# RX: RTL8211E RXDLY enabled (2.0 ns nominal center-aligned data window)
set_input_delay -clock [get_clocks eth_rxc] -max  2.800 [get_ports {eth_rxd_i[*] eth_rx_ctl_i}]
set_input_delay -clock [get_clocks eth_rxc] -min  1.200 [get_ports {eth_rxd_i[*] eth_rx_ctl_i}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -max 2.800 -add_delay [get_ports {eth_rxd_i[*] eth_rx_ctl_i}]
set_input_delay -clock [get_clocks eth_rxc] -clock_fall -min 1.200 -add_delay [get_ports {eth_rxd_i[*] eth_rx_ctl_i}]

# TX: RTL8211E TXDLY enabled (PHY adds internal 2.0 ns clock skew; FPGA sends edge-aligned)
set_output_delay -clock [get_clocks eth_txc] -max  1.000 [get_ports {eth_txd_o[*] eth_tx_ctl_o}]
set_output_delay -clock [get_clocks eth_txc] -min -1.000 [get_ports {eth_txd_o[*] eth_tx_ctl_o}]
set_output_delay -clock [get_clocks eth_txc] -clock_fall -max  1.000 -add_delay [get_ports {eth_txd_o[*] eth_tx_ctl_o}]
set_output_delay -clock [get_clocks eth_txc] -clock_fall -min -1.000 -add_delay [get_ports {eth_txd_o[*] eth_tx_ctl_o}]

# Async reset & physical Kill-Switch button false paths
set_false_path -from [get_ports {sys_rst_ni key_kill_ni}]
set_false_path -to   [get_ports {eth_rst_no led_o[*]}]
set_property ASYNC_REG TRUE [get_cells {u_rgmii_bridge/rst_sync_q_reg[*] kill_sync_q_reg[*]}]

# ------------------------------------------------------------------------------
# 3. I/O Standards & Slew Rate (Bank 15/16/34 = 3.3V LVCMOS33 on DaVinci)
# ------------------------------------------------------------------------------
set_property IOSTANDARD LVCMOS33 [get_ports { \
    sys_clk_i sys_rst_ni key_kill_ni \
    eth_rxc_i eth_rx_ctl_i eth_rxd_i[*] \
    eth_txc_o eth_tx_ctl_o eth_txd_o[*] eth_rst_no \
    led_o[*] \
}]

set_property SLEW FAST [get_ports {eth_txc_o eth_tx_ctl_o eth_txd_o[*]}]
set_property IOB  TRUE [get_ports {eth_rx_ctl_i eth_rxd_i[*] eth_tx_ctl_o eth_txd_o[*]}]

# ------------------------------------------------------------------------------
# 4. Board PACKAGE_PIN Binding (Fill from your DaVinci V1.x/V2.x Schematic XDC)
#    IMPORTANT: Verify every pin against your exact Alientek DaVinci PCB silkscreen
#    revision before generating a bitstream! Uncomment and set PACKAGE_PIN below:
# ------------------------------------------------------------------------------
# set_property PACKAGE_PIN <PIN> [get_ports sys_clk_i]
# set_property PACKAGE_PIN <PIN> [get_ports sys_rst_ni]
# set_property PACKAGE_PIN <PIN> [get_ports key_kill_ni]
#
# # RTL8211E RGMII RX
# set_property PACKAGE_PIN <PIN> [get_ports eth_rxc_i]
# set_property PACKAGE_PIN <PIN> [get_ports eth_rx_ctl_i]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_rxd_i[0]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_rxd_i[1]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_rxd_i[2]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_rxd_i[3]}]
#
# # RTL8211E RGMII TX & Reset
# set_property PACKAGE_PIN <PIN> [get_ports eth_txc_o]
# set_property PACKAGE_PIN <PIN> [get_ports eth_tx_ctl_o]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_txd_o[0]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_txd_o[1]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_txd_o[2]}]
# set_property PACKAGE_PIN <PIN> [get_ports {eth_txd_o[3]}]
# set_property PACKAGE_PIN <PIN> [get_ports eth_rst_no]
#
# # Status LEDs
# set_property PACKAGE_PIN <PIN> [get_ports {led_o[0]}]
# set_property PACKAGE_PIN <PIN> [get_ports {led_o[1]}]
# set_property PACKAGE_PIN <PIN> [get_ports {led_o[2]}]
# set_property PACKAGE_PIN <PIN> [get_ports {led_o[3]}]

# ------------------------------------------------------------------------------
# 5. Artix-7 QSPI x4 Configuration & Bitstream Compression
# ------------------------------------------------------------------------------
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]
set_property BITSTREAM.GENERAL.COMPRESS TRUE [current_design]
set_property BITSTREAM.CONFIG.SPI_BUSWIDTH 4 [current_design]
set_property BITSTREAM.CONFIG.CONFIGRATE 50 [current_design]
