# ArtixHFT-TickToTrade — Project Progress & Roadmap

## Current Milestone: `v1.0` (Completed & Verified)

### Completed Modules
- [x] `rtl/pkg/hft_pkg.sv` — ITCH/OUCH protocol constants, structs, and 5-rule Risk bitmasks
- [x] `rtl/net/crc32_eth.sv` — Single-cycle 8-bit reflected IEEE 802.3 Ethernet CRC-32 (`0xEDB88320`)
- [x] `rtl/net/eth_udp_itch_parser.sv` — Cut-through zero-buffer Ethernet/IPv4/UDP/ITCH (`'A'/'E'/'X'`) parser
- [x] `rtl/book/hardware_order_book.sv` — BRAM-friendly 1024-entry Order Store + 64-tick Bid/Ask arrays + 1-cycle priority-encoder BBO finder
- [x] `rtl/strat/strategy_risk_engine.sv` — 1-cycle spread/imbalance strategy + 5-rule Pre-Trade Risk Firewall
- [x] `rtl/net/eth_udp_ouch_tx.sv` — Wire-speed 64B Ethernet/IPv4/UDP/OUCH serializer with live IPv4 checksum + CRC-32 + 12B IFG
- [x] `rtl/top/artixhft_top.sv` — Full Tick-to-Trade pipeline + cycle-accurate latency profiler (`last`/`min`/`max`)
- [x] `tb/pkt_utils.py` + 3 cocotb testbenches + `tb/run_all_sims.py`
- [x] `scripts/vivado/build_bitstream.tcl` (125 MHz timing gate) + `Makefile` + `.github/workflows/ci.yml`

### Verification Sign-Off
- Verilator 5.006 strict lint (`-Wall`): **0 Errors, 0 Warnings**
- `cocotb 1.9.2` + Verilator 5.006 regression: **3/3 PASS**
  - `test_itch_parser`: PASS (3 valid ITCH `'A'/'E'/'X'`, 3 filtered drops)
  - `test_order_book`: PASS (126 ops including BBO wipeout recovery, 100% match vs Python `RefOrderBook`)
  - `test_tick_to_trade_e2e`: PASS (RFC 1071 IPv4 checksum + `zlib.crc32` FCS bit-exact, all 5 Risk Firewall rules verified, **Wire-to-Wire Latency = 6 cycles / 48 ns @ 125 MHz**)

## Planned `v1.1` DaVinci Board Bring-Up (Next Phase)
- [ ] Wrap `artixhft_top` with Artix-7 `IDDR`/`ODDR` RGMII-to-GMII bridge (`RTL8211E` PHY on Alientek DaVinci).
- [ ] Add AXI-Lite / UART CSR controller to tune strategy thresholds, risk caps, and read live latency histograms from a host Python script.
- [ ] Loopback benchmark on PC ↔ DaVinci Gigabit Ethernet using Python `scapy` / raw sockets to capture real OUCH response frames in Wireshark.
