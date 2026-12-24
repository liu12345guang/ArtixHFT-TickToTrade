# ArtixHFT-TickToTrade (v1.1)

**Ultra-Low-Latency Gigabit Ethernet ITCH Market-Data Parser + O(1) Hardware Limit Order Book + 5-Rule Pre-Trade Risk Firewall + Wire-Speed OUCH/UDP Order Engine + Artix-7 IDDR/ODDR RGMII PHY Bridge**  
Target FPGA: **Alientek DaVinci (正点原子达芬奇) — Xilinx Artix-7 `XC7A35T-2FGG484I` + Realtek `RTL8211E` 1000BASE-T**

[![CI](https://img.shields.io/badge/Verilator_5.006_+_cocotb_1.9.2-4%2F4_PASS-brightgreen)]()
[![Latency](https://img.shields.io/badge/Core_Tick--to--Trade-6_cycles_(48_ns_@_125_MHz)-blue)]()
[![PHY](https://img.shields.io/badge/PHY-RTL8211E_IDDR%2FODDR_RGMII-orange)]()

## Architecture Overview

`ArtixHFT-TickToTrade` executes the full **RGMII RX → Preamble Strip → Cut-Through ITCH Parse → O(1) Order Book → 1-Cycle Strategy & Risk Firewall → Wire-Speed OUCH + CRC-32 TX → Preamble Prepend → RGMII TX** loop in a single 125 MHz synchronous clock domain (`eth_rxc`), eliminating OS networking, PCIe DMA, and async-FIFO CDC latency.

```mermaid
flowchart LR
    PHY_RX["RTL8211E RGMII RX\n(4b DDR @ 125 MHz)"] --> BRIDGE["IDDR/ODDR RGMII Bridge\n+ 10ms PHY Reset"]
    BRIDGE --> PRE["IEEE 802.3 Preamble\n7x 0x55 + 0xD5 Framer"]
    PRE --> PARSER["Cut-Through ITCH Parser\n(Eth/IPv4/UDP + 'A'/'E'/'X')"]
    PARSER --> BOOK["O(1) Hardware Order Book\n(1024 Order Store +\n64-Tick Priority-Tree BBO)"]
    BOOK --> STRAT["Strategy & 5-Rule Risk\n(Kill-Switch / Fat-Finger /\nPosCap / Collar / RateLimit)"]
    STRAT --> TX["OUCH/UDP TX MAC\n(Live IPv4 CSUM +\nIEEE 802.3 CRC-32)"]
    TX --> PRE
    PRE --> BRIDGE
    BRIDGE --> PHY_TX["RTL8211E RGMII TX\n(4b DDR @ 125 MHz)"]
```

## What's New in `v1.1`
- **Xilinx Artix-7 `IDDR`/`ODDR` RGMII Bridge (`rtl/phy/rgmii_to_gmii_bridge.sv`)**: Native `IDDR` (`SAME_EDGE_PIPELINED`) + `ODDR` (`SAME_EDGE`) + `BUFG` under `` `ifdef SYNTHESIS ``, cycle-accurate dual-edge behavioral DDR model in simulation, plus `>= 10 ms` `eth_rst_no` hardware reset timer for `RTL8211E`.
- **IEEE 802.3 Preamble & SFD Framer (`rtl/phy/eth_preamble_framer.sv`)**: Cut-through `0xD5` SFD stripping on RX and automatic `7× 0x55 + 0xD5` prepending on TX (standards-compliant 72-byte physical wire frames).
- **DaVinci Board Top (`rtl/top/artixhft_davinci_top.sv`) & XDC (`constraints/davinci_xc7a35t_rgmii.xdc`)**: Physical active-low Kill-Switch button (`key_kill_ni`), 4 status LEDs, full 125 MHz center-aligned RGMII DDR `set_input_delay` / `set_output_delay` constraints, and pin-binding template.
- **PC Host Live Benchmark (`host/hft_live_bench.py`)**: Sends real ITCH UDP packets to the FPGA, captures OUCH `'O'` responses on UDP port 7000, reports `min/p50/p99/max` RTT, and includes a `--self-test` loopback verifier.

## Verified Simulation Results (Verilator 5.006 + cocotb 1.9.2)

All 10 SystemVerilog RTL modules pass Verilator `-Wall` lint with **0 Errors, 0 Warnings**, and **4/4** `cocotb` suites pass:

| Test Suite | Target DUT | Verified Coverage & Metrics | Status |
| :--- | :--- | :--- | :---: |
| `test_itch_parser` | `eth_udp_itch_parser` | Cut-through ITCH `'A'`/`'E'`/`'X'` decode + wrong port / TCP / wrong symbol filtering | **PASS** |
| `test_order_book` | `hardware_order_book` | Top-of-book wipeout recovery + 120 randomized Add/Exec/Cancel ops bit-exact vs `RefOrderBook` | **PASS** |
| `test_tick_to_trade_e2e` | `artixhft_top` | RFC 1071 IPv4 CSUM + `zlib.crc32` FCS + 5-rule Risk Firewall; **Core Latency = `6 cycles` (`48 ns @ 125 MHz`)** | **PASS** |
| `test_rgmii_board_e2e` | `artixhft_davinci_top` | Real 4-bit DDR RGMII RX/TX waveforms, `eth_rst_no` release, 72B wire frame (`7×0x55+0xD5` + 64B Eth + CRC-32), physical `key_kill_ni` button & LEDs | **PASS** |

## Quick Start (Simulation & PC Live Bring-Up)

```bash
# 1. Lint + 4/4 Verilator/cocotb simulations + host script self-test
make all

# 2. Live PC <-> DaVinci Gigabit Ethernet test (after flashing bitstream)
sudo ip addr add 192.168.1.10/24 dev eth0
sudo arp -s 192.168.1.100 00:11:22:33:44:55
python3 host/hft_live_bench.py --fpga-ip 192.168.1.100 --count 5
```
