# ArtixHFT-TickToTrade

**Ultra-Low-Latency Gigabit Ethernet ITCH Market-Data Parser + O(1) Hardware Limit Order Book + 5-Rule Pre-Trade Risk Firewall + Wire-Speed OUCH/UDP Order Engine**  
Target FPGA: **Alientek DaVinci (正点原子达芬奇) — Xilinx Artix-7 `XC7A35T-2FGG484I` (125 MHz GMII/RGMII)**

[![CI](https://img.shields.io/badge/Verilator_5.006_+_cocotb_1.9.2-3%2F3_PASS-brightgreen)]()
[![Latency](https://img.shields.io/badge/Wire--to--Wire_Tick--to--Trade-6_cycles_(48_ns_@_125_MHz)-blue)]()
[![Target](https://img.shields.io/badge/FPGA-XC7A35T--2FGG484I-orange)]()

## Architecture Overview

`ArtixHFT-TickToTrade` is an end-to-end synthesizable SystemVerilog **FPGA Low-Latency Trading & SmartNIC Acceleration** engine. It eliminates OS kernel networking, PCIe DMA, and software order-book traversal by executing the complete **Tick-to-Trade** loop directly in deterministic hardware pipelines at Gigabit Ethernet line rate (`125 MHz`, `8 ns/byte`).

```mermaid
flowchart LR
    RX["GMII/RGMII RX\n(8b @ 125 MHz)"] --> PARSER["Cut-Through ITCH Parser\n(Eth/IPv4/UDP + 'A'/'E'/'X'\n0-Buffer Decode)"]
    PARSER -->|"itch_event_t\n(1 cycle)"| BOOK["O(1) Hardware Order Book\n(1024-Entry Order Store\n+ 64-Tick Bid/Ask Bank\n+ 1-Cycle Priority-Tree BBO)"]
    BOOK -->|"bbo_update_t\n(2 cycles)"| STRAT["Strategy & 5-Rule Risk Firewall\n(Spread/Imbalance Trigger\n+ Kill-Switch/Fat-Finger/\nPosCap/Collar/RateLimit)"]
    STRAT -->|"order_req_t\n(1 cycle)"| TX["Wire-Speed OUCH TX MAC\n(Eth/IPv4 Live Checksum\n+ UDP + OUCH 'O'\n+ IEEE 802.3 CRC-32)"]
    TX --> WIRE["GMII/RGMII TX\n(64B Frame + 12B IFG)"]
```

## Key Engineering Highlights

1. **Zero-Buffer Cut-Through Ethernet/IPv4/UDP/ITCH Parser (`rtl/net/eth_udp_itch_parser.sv`)**
   - Parses Ethernet II (`0x0800`), IPv4 (`IHL=5`, `Proto=0x11`), UDP destination port filter, Symbol ID filter, and NASDAQ ITCH-style binary messages (`'A'` Add Order, `'E'` Execute, `'X'` Cancel) on-the-fly without buffering the full frame.
   - Emits `itch_event_t` on the exact clock cycle the final payload byte arrives on the wire, stamping `cycle_cnt_i` for cycle-accurate latency profiling.
2. **Deterministic O(1) Hardware Limit Order Book (`rtl/book/hardware_order_book.sv`)**
   - **BRAM-Friendly 1024-Entry Order Store** paired with a 1024-bit packed valid bitmap (`order_valid_q`) so single-cycle reset/clear never breaks Vivado BRAM inference.
   - **64-Tick Bid/Ask Aggregated Quantity Bank + 1-Cycle Binary Priority-Encoder BBO Tree**: even when the top-of-book price level is completely wiped out by a Cancel (`'X'`) or Execute (`'E'`), the true next-best Bid/Ask level is recovered deterministically in **1 clock cycle** with zero pipeline bubbles.
3. **1-Cycle Strategy Trigger + 5-Rule Hardware Pre-Trade Risk Firewall (`rtl/strat/strategy_risk_engine.sv`)**
   - Evaluates threshold crossing and `4:1` top-of-book order-book imbalance in a single clock cycle.
   - Enforces 5 mandatory exchange compliance / SEC Rule 15c3-5 hardware checks before any packet reaches the TX wire:
     - **Bit 0 — Hardware Kill-Switch** (`kill_switch_i`)
     - **Bit 1 — Fat-Finger Quantity Cap** (`qty == 0 || qty > cfg_max_order_qty_i`)
     - **Bit 2 — Real-Time Net Position Cap** (`|net_pos + signed_qty| > cfg_max_position_i`)
     - **Bit 3 — Price Collar** (`price < cfg_min_price_i || price > cfg_max_price_i`)
     - **Bit 4 — Order Rate Limiter** (hardware cooldown throttle `cfg_min_gap_cycles_i`)
4. **Wire-Speed OUCH/UDP Order Packetizer + IEEE 802.3 CRC-32 (`rtl/net/eth_udp_ouch_tx.sv`, `crc32_eth.sv`)**
   - Generates a standards-compliant 64-byte Ethernet II frame with live RFC 1071 IPv4 header checksum, UDP header, OUCH Enter-Order (`'O'`) payload, single-cycle reflected IEEE 802.3 CRC-32 FCS (`0xEDB88320`), and 12-byte Inter-Frame Gap (IFG).

## Verified Simulation Results (Verilator 5.006 + cocotb 1.9.2)

All 7 SystemVerilog RTL modules pass strict Verilator `-Wall` lint with **0 Errors, 0 Warnings**, and 3/3 `cocotb` verification suites pass:

| Test Suite | Target DUT | Verified Coverage & Metrics | Status |
| :--- | :--- | :--- | :---: |
| `test_itch_parser` | `eth_udp_itch_parser` | Cut-through decode of ITCH `'A'`/`'E'`/`'X'` frames + filtering of wrong UDP port, TCP (`proto=6`), and wrong symbol ID (3 valid, 3 filtered drops) | **PASS** |
| `test_order_book` | `hardware_order_book` | Directed top-of-book wipeout & instant next-best BBO recovery + 120 randomized Add/Execute/Cancel ops (126 total) bit-exact vs Python golden `RefOrderBook` | **PASS** |
| `test_tick_to_trade_e2e` | `artixhft_top` | Full wire-to-wire RX→TX flow: RFC 1071 IPv4 checksum & IEEE 802.3 CRC-32 verified vs `zlib.crc32`; all 5 Risk Firewall rules verified (`Orders=2, RiskRejects=4`); **Measured Tick-to-Trade Latency = `6 cycles` (`48 ns @ 125 MHz`)** | **PASS** |

## Quick Start

```bash
# 1. Run Verilator strict lint (0 errors, 0 warnings)
make lint

# 2. Run all 3 Verilator + cocotb verification suites
make sim

# 3. Run Vivado 125 MHz Non-Project Mode build (requires Vivado)
make bitstream
```
