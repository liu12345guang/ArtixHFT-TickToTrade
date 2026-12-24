# ArtixHFT-TickToTrade — Project Progress

## Current Milestone: `v1.1` (Completed & Verified)

### Completed in `v1.0`
- [x] Core GMII Tick-to-Trade pipeline (`eth_udp_itch_parser`, `hardware_order_book`, `strategy_risk_engine`, `eth_udp_ouch_tx`, `crc32_eth`, `artixhft_top`)
- [x] Verified `6 cycles` (`48 ns @ 125 MHz`) core wire-to-wire Tick-to-Trade latency + 5-rule Pre-Trade Risk Firewall

### Completed in `v1.1`
- [x] `rtl/phy/rgmii_to_gmii_bridge.sv` — Artix-7 `IDDR`/`ODDR`/`BUFG` RGMII bridge + `>= 10 ms` `RTL8211E` reset timer
- [x] `rtl/phy/eth_preamble_framer.sv` — Cut-through SFD strip on RX + 8-byte `7×0x55+0xD5` prepend on TX
- [x] `rtl/top/artixhft_davinci_top.sv` — DaVinci board top with physical Kill-Switch (`key_kill_ni`) and 4 status LEDs
- [x] `constraints/davinci_xc7a35t_rgmii.xdc` — 125 MHz center-aligned RGMII DDR timing, `IOSTANDARD LVCMOS33`, `SLEW FAST`, QSPI x4 config
- [x] `tb/test_rgmii_board_e2e/test_rgmii_board_e2e.py` — 4-bit DDR RGMII + 72B wire frame + CRC-32 + Kill-Switch verification
- [x] `host/hft_live_bench.py` — PC Gigabit Ethernet ITCH sender + OUCH receiver + RTT percentile profiler (`--self-test` verified)

### Verification Sign-Off (`v1.1`)
- Verilator 5.006 strict lint (`artixhft_davinci_top`): **0 Errors, 0 Warnings**
- Verilator + cocotb regression: **4/4 PASS**
- PC host benchmark loopback self-test: **5/5 OUCH frames PASS**
