"""
Full Wire-to-Wire Tick-to-Trade End-to-End cocotb testbench for artixhft_top:
  1. Feeds real Ethernet/IPv4/UDP/ITCH market data frames into GMII RX @ 125 MHz.
  2. Captures outgoing Ethernet/IPv4/UDP/OUCH/CRC32 frames on GMII TX.
  3. Verifies RFC 1071 IPv4 checksum, IEEE 802.3 CRC-32 FCS (zlib.crc32), and OUCH payload.
  4. Profiles exact hardware wire-to-wire tick-to-trade latency (cycles & ns).
  5. Verifies all 5 Hardware Pre-Trade Risk Firewall rules.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
from pkt_utils import (
    build_eth_ipv4_udp,
    build_itch_add,
    parse_and_verify_ouch_frame,
)


async def send_rx_and_capture_tx(dut, rx_frame: bytes, post_cycles: int = 90) -> list:
    tx_frames = []
    cur_tx = bytearray()
    in_tx = False

    def sample_tx():
        nonlocal in_tx, cur_tx
        if int(dut.tx_en_o.value):
            in_tx = True
            cur_tx.append(int(dut.tx_data_o.value))
        elif in_tx:
            tx_frames.append(bytes(cur_tx))
            cur_tx = bytearray()
            in_tx = False

    for b in rx_frame:
        dut.rx_dv_i.value = 1
        dut.rx_data_i.value = b
        await RisingEdge(dut.clk_i)
        sample_tx()

    dut.rx_dv_i.value = 0
    dut.rx_data_i.value = 0
    for _ in range(post_cycles):
        await RisingEdge(dut.clk_i)
        sample_tx()

    return tx_frames


@cocotb.test()
async def test_tick_to_trade_e2e_and_risk_firewall(dut):
    cocotb.start_soon(Clock(dut.clk_i, 8, units="ns").start())  # 125 MHz (8 ns/cycle)

    # Reset & CSR config
    dut.rst_ni.value = 0
    dut.rx_dv_i.value = 0
    dut.rx_data_i.value = 0
    dut.cfg_itch_udp_port_i.value = 5000
    dut.cfg_symbol_id_i.value = 0x1001
    dut.cfg_base_price_i.value = 10000
    dut.clear_book_i.value = 0
    dut.cfg_src_mac_i.value = 0x001122334455
    dut.cfg_dst_mac_i.value = 0xAABBCCDDEEFF
    dut.cfg_src_ip_i.value = 0xC0A80164   # 192.168.1.100
    dut.cfg_dst_ip_i.value = 0xC0A80101   # 192.168.1.1
    dut.cfg_src_port_i.value = 6000
    dut.cfg_dst_port_i.value = 7000

    # Strategy: BUY when best_ask <= 10015 (or 4x bid imbalance), SELL when best_bid >= 10045
    dut.cfg_strat_en_i.value = 1
    dut.cfg_buy_thresh_i.value = 10015
    dut.cfg_sell_thresh_i.value = 10045
    dut.cfg_max_spread_i.value = 5
    dut.cfg_order_qty_i.value = 100

    # Pre-Trade Risk Firewall
    dut.kill_switch_i.value = 0
    dut.cfg_max_order_qty_i.value = 200
    dut.cfg_max_position_i.value = 250
    dut.cfg_min_price_i.value = 10005
    dut.cfg_max_price_i.value = 10055
    dut.cfg_min_gap_cycles_i.value = 10

    for _ in range(5):
        await RisingEdge(dut.clk_i)
    dut.rst_ni.value = 1
    await RisingEdge(dut.clk_i)

    # 1. Seed Bid @ 10010 (qty 500) -> no Ask yet, no trade
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(1, "B", 500, 0x1001, 10010), dst_port=5000),
        post_cycles=20,
    )
    assert len(tx) == 0

    # 2. Aggressive Ask arrives @ 10014 (<= buy_thresh 10015) -> MUST fire BUY OUCH order!
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(2, "S", 100, 0x1001, 10014), dst_port=5000),
        post_cycles=90,
    )
    assert len(tx) == 1, f"Expected 1 OUCH order frame, got {len(tx)}"
    parsed = parse_and_verify_ouch_frame(tx[0])
    assert parsed["side"] == "B"
    assert parsed["price"] == 10014
    assert parsed["qty"] == 100
    assert parsed["symbol_id"] == 0x1001
    assert parsed["token"] == 1
    assert parsed["dst_port"] == 7000

    lat_cycles = int(dut.last_latency_cycles_o.value)
    lat_ns = lat_cycles * 8
    dut._log.info(f"Verified Wire-to-Wire Tick-to-Trade Latency: {lat_cycles} cycles ({lat_ns} ns @ 125 MHz)")
    assert lat_cycles <= 8, f"Latency too high: {lat_cycles} cycles"
    assert int(dut.net_position_o.value.signed_integer) == 100

    # 3. Risk Firewall Rule 0: Kill-Switch blocks order
    dut.kill_switch_i.value = 1
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(3, "S", 50, 0x1001, 10013), dst_port=5000),
        post_cycles=30,
    )
    assert len(tx) == 0
    assert int(dut.last_reject_mask_o.value) & (1 << 0)
    dut.kill_switch_i.value = 0

    # 4. Risk Firewall Rule 1: Fat-Finger Cap (order_qty 300 > max_order_qty 200)
    dut.cfg_order_qty_i.value = 300
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(4, "S", 50, 0x1001, 10012), dst_port=5000),
        post_cycles=30,
    )
    assert len(tx) == 0
    assert int(dut.last_reject_mask_o.value) & (1 << 1)
    dut.cfg_order_qty_i.value = 100

    # 5. Risk Firewall Rule 3: Price Collar (Ask @ 10002 < min_price 10005)
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(5, "S", 50, 0x1001, 10002), dst_port=5000),
        post_cycles=30,
    )
    assert len(tx) == 0
    assert int(dut.last_reject_mask_o.value) & (1 << 3)

    # Restore valid collar so next orders pass into position & rate checks
    dut.cfg_min_price_i.value = 10000

    # 6. Second valid BUY (net_pos: 100 -> 200 <= 250) + immediate Rate-Limit check
    dut.cfg_min_gap_cycles_i.value = 200
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(6, "B", 100, 0x1001, 10001), dst_port=5000),
        post_cycles=10,
    )
    assert int(dut.net_position_o.value.signed_integer) == 200

    # Send immediately within 200-cycle cooldown -> Rate Limit (bit 4) AND Position Limit (bit 2, 200+100=300 > 250)!
    tx = await send_rx_and_capture_tx(
        dut,
        build_eth_ipv4_udp(build_itch_add(7, "B", 100, 0x1001, 10001), dst_port=5000),
        post_cycles=90,
    )
    reject_mask = int(dut.last_reject_mask_o.value)
    assert (reject_mask & (1 << 2)) and (reject_mask & (1 << 4)), f"Expected pos+rate reject, got 0b{reject_mask:05b}"

    assert int(dut.orders_sent_cnt_o.value) == 2
    assert int(dut.risk_reject_cnt_o.value) == 4
    dut._log.info(
        f"test_tick_to_trade_e2e_and_risk_firewall PASSED! "
        f"Orders={int(dut.orders_sent_cnt_o.value)}, RiskRejects={int(dut.risk_reject_cnt_o.value)}, "
        f"MinLat={int(dut.min_latency_cycles_o.value)}cyc ({int(dut.min_latency_cycles_o.value)*8}ns)"
    )
