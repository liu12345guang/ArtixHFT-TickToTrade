"""
cocotb 4-bit DDR RGMII Board-Level End-to-End Testbench for artixhft_davinci_top:
  - Drives real 125 MHz 4-bit DDR RGMII RX waveforms (7x 0x55 + 0xD5 + Eth/IPv4/UDP/ITCH)
  - Captures real 125 MHz 4-bit DDR RGMII TX waveforms (eth_txc_o, eth_tx_ctl_o, eth_txd_o)
  - Verifies RTL8211E reset release (eth_rst_no), 7x 0x55 + 0xD5 preamble prepend,
    RFC 1071 IPv4 checksum, IEEE 802.3 CRC-32 FCS (zlib.crc32), OUCH payload,
    and physical board Kill-Switch button (key_kill_ni) + status LEDs.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer
from pkt_utils import (
    build_eth_ipv4_udp,
    build_itch_add,
    parse_and_verify_ouch_frame,
)

PREAMBLE_SFD = b"\x55\x55\x55\x55\x55\x55\x55\xD5"


async def rgmii_tx_monitor(dut, captured_frames: list, stop_flag: dict):
    """Samples 4-bit DDR RGMII TX on both edges of eth_txc_o and reassembles 8-bit frames."""
    cur_frame = bytearray()
    in_frame = False
    while not stop_flag["stop"]:
        await RisingEdge(dut.eth_txc_o)
        await Timer(1, units="ns")  # sample after ODDR combinational settle
        ctl_lo = int(dut.eth_tx_ctl_o.value)
        nibble_lo = int(dut.eth_txd_o.value) & 0xF

        await FallingEdge(dut.eth_txc_o)
        await Timer(1, units="ns")
        ctl_hi = int(dut.eth_tx_ctl_o.value)
        nibble_hi = int(dut.eth_txd_o.value) & 0xF

        if ctl_lo and ctl_hi:
            in_frame = True
            cur_frame.append((nibble_hi << 4) | nibble_lo)
        elif in_frame:
            captured_frames.append(bytes(cur_frame))
            cur_frame = bytearray()
            in_frame = False


async def drive_rgmii_rx_frame(dut, l2_frame: bytes, post_cycles: int = 110):
    """Drives Preamble+SFD + L2 frame onto 4-bit DDR RGMII RX pins."""
    wire_bytes = PREAMBLE_SFD + l2_frame
    for b in wire_bytes:
        # Drive low nibble for RisingEdge capture
        dut.eth_rx_ctl_i.value = 1
        dut.eth_rxd_i.value = b & 0xF
        await RisingEdge(dut.eth_rxc_i)
        await Timer(1, units="ns")
        # Drive high nibble for FallingEdge capture
        dut.eth_rx_ctl_i.value = 1
        dut.eth_rxd_i.value = (b >> 4) & 0xF
        await FallingEdge(dut.eth_rxc_i)
        await Timer(1, units="ns")

    dut.eth_rx_ctl_i.value = 0
    dut.eth_rxd_i.value = 0
    for _ in range(post_cycles):
        await RisingEdge(dut.eth_rxc_i)


@cocotb.test()
async def test_rgmii_board_top_ddr_and_kill_switch(dut):
    cocotb.start_soon(Clock(dut.sys_clk_i, 20, units="ns").start())  # 50 MHz crystal
    cocotb.start_soon(Clock(dut.eth_rxc_i, 8, units="ns").start())   # 125 MHz RGMII RXC

    dut.sys_rst_ni.value = 0
    dut.key_kill_ni.value = 1  # Active-low button released
    dut.eth_rx_ctl_i.value = 0
    dut.eth_rxd_i.value = 0

    for _ in range(5):
        await RisingEdge(dut.eth_rxc_i)
    assert int(dut.eth_rst_no.value) == 0, "eth_rst_no must be held low during reset"

    dut.sys_rst_ni.value = 1
    # Wait for PHY_RST_CYCLES (overridden to 8 in sim)
    for _ in range(15):
        await RisingEdge(dut.eth_rxc_i)
    assert int(dut.eth_rst_no.value) == 1, "eth_rst_no did not release after PHY reset timer"

    captured_frames = []
    stop_flag = {"stop": False}
    mon_task = cocotb.start_soon(rgmii_tx_monitor(dut, captured_frames, stop_flag))

    # 1. Seed Bid @ 10010 (qty 500) over 4-bit DDR RGMII
    await drive_rgmii_rx_frame(
        dut,
        build_eth_ipv4_udp(build_itch_add(1, "B", 500, 0x1001, 10010), dst_port=5000),
        post_cycles=20,
    )
    assert len(captured_frames) == 0
    assert (int(dut.led_o.value) >> 1) & 1 == 1, "LED1 (ITCH RX activity) should light up"

    # 2. Aggressive Ask @ 10014 (<= buy_thresh 10015) -> MUST emit 72B DDR RGMII TX frame!
    await drive_rgmii_rx_frame(
        dut,
        build_eth_ipv4_udp(build_itch_add(2, "S", 100, 0x1001, 10014), dst_port=5000),
        post_cycles=110,
    )
    assert len(captured_frames) == 1, f"Expected 1 RGMII TX frame, got {len(captured_frames)}"
    raw_wire = captured_frames[0]
    assert len(raw_wire) == 72, f"Expected 72B wire frame (8B preamble + 64B Eth), got {len(raw_wire)}"
    assert raw_wire[:8] == PREAMBLE_SFD, f"Bad Preamble+SFD: {raw_wire[:8].hex()}"

    parsed = parse_and_verify_ouch_frame(raw_wire[8:])
    assert parsed["side"] == "B"
    assert parsed["price"] == 10014
    assert parsed["qty"] == 100
    assert parsed["symbol_id"] == 0x1001
    assert parsed["token"] == 1
    assert parsed["dst_port"] == 7000
    assert (int(dut.led_o.value) >> 2) & 1 == 1, "LED2 (OUCH order fired) should light up"

    # 3. Press physical board Kill-Switch button (active-low) -> MUST block order & light LED3!
    dut.key_kill_ni.value = 0
    for _ in range(4):
        await RisingEdge(dut.eth_rxc_i)
    await drive_rgmii_rx_frame(
        dut,
        build_eth_ipv4_udp(build_itch_add(3, "S", 100, 0x1001, 10012), dst_port=5000),
        post_cycles=40,
    )
    assert len(captured_frames) == 1, "Physical Kill-Switch failed to block outgoing order!"
    assert (int(dut.led_o.value) >> 3) & 1 == 1, "LED3 (Kill-Switch / Risk active) should light up"

    stop_flag["stop"] = True
    await RisingEdge(dut.eth_rxc_i)
    mon_task.kill()
    dut._log.info("test_rgmii_board_top_ddr_and_kill_switch PASSED (72B DDR RGMII TX + CRC32 + Kill-Switch verified)")
