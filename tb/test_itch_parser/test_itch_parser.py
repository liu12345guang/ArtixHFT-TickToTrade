"""
cocotb testbench for eth_udp_itch_parser:
Verifies cut-through parsing of ITCH 'A'/'E'/'X' frames and filtering of invalid packets.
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
    build_itch_cancel,
    build_itch_exec,
    unpack_itch_event,
)


async def send_frame(dut, frame: bytes):
    captured = []
    for b in frame:
        dut.rx_dv_i.value = 1
        dut.rx_data_i.value = b
        await RisingEdge(dut.clk_i)
        if int(dut.itch_valid_o.value):
            captured.append(unpack_itch_event(int(dut.itch_event_o.value)))
    dut.rx_dv_i.value = 0
    dut.rx_data_i.value = 0
    for _ in range(4):
        await RisingEdge(dut.clk_i)
        if int(dut.itch_valid_o.value):
            captured.append(unpack_itch_event(int(dut.itch_event_o.value)))
    return captured


@cocotb.test()
async def test_itch_parser_cut_through_and_filter(dut):
    cocotb.start_soon(Clock(dut.clk_i, 8, units="ns").start())  # 125 MHz

    dut.rst_ni.value = 0
    dut.rx_dv_i.value = 0
    dut.rx_data_i.value = 0
    dut.cfg_udp_port_i.value = 5000
    dut.cfg_symbol_id_i.value = 0x1001
    dut.cycle_cnt_i.value = 100

    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_ni.value = 1
    await RisingEdge(dut.clk_i)

    # 1. Valid ITCH Add Order ('A')
    pkt_add = build_eth_ipv4_udp(
        build_itch_add(order_id=0x0000_0001_0000_002A, side="B", qty=500, symbol_id=0x1001, price=10025),
        dst_port=5000,
    )
    evts = await send_frame(dut, pkt_add)
    assert len(evts) == 1, f"Expected 1 event, got {len(evts)}"
    e = evts[0]
    assert e["msg_type"] == ord("A")
    assert e["order_id"] == 0x0000_0001_0000_002A
    assert e["side"] == 0
    assert e["qty"] == 500
    assert e["symbol_id"] == 0x1001
    assert e["price"] == 10025

    # 2. Valid ITCH Execute ('E')
    pkt_exec = build_eth_ipv4_udp(build_itch_exec(order_id=0x0000_0001_0000_002A, exec_qty=200), dst_port=5000)
    evts = await send_frame(dut, pkt_exec)
    assert len(evts) == 1
    assert evts[0]["msg_type"] == ord("E")
    assert evts[0]["order_id"] == 0x0000_0001_0000_002A
    assert evts[0]["qty"] == 200

    # 3. Valid ITCH Cancel ('X')
    pkt_cancel = build_eth_ipv4_udp(build_itch_cancel(order_id=0x0000_0001_0000_002A, cancel_qty=300), dst_port=5000)
    evts = await send_frame(dut, pkt_cancel)
    assert len(evts) == 1
    assert evts[0]["msg_type"] == ord("X")
    assert evts[0]["qty"] == 300

    # 4. Wrong UDP port -> must drop
    pkt_bad_port = build_eth_ipv4_udp(
        build_itch_add(order_id=99, side="S", qty=10, symbol_id=0x1001, price=10030),
        dst_port=9999,
    )
    evts = await send_frame(dut, pkt_bad_port)
    assert len(evts) == 0

    # 5. Non-UDP (TCP proto=6) -> must drop
    pkt_tcp = build_eth_ipv4_udp(
        build_itch_add(order_id=100, side="B", qty=10, symbol_id=0x1001, price=10030),
        dst_port=5000,
        proto=6,
    )
    evts = await send_frame(dut, pkt_tcp)
    assert len(evts) == 0

    # 6. Wrong Symbol ID -> must drop
    pkt_bad_sym = build_eth_ipv4_udp(
        build_itch_add(order_id=101, side="B", qty=10, symbol_id=0x2222, price=10030),
        dst_port=5000,
    )
    evts = await send_frame(dut, pkt_bad_sym)
    assert len(evts) == 0

    assert int(dut.rx_pkt_cnt_o.value) == 6
    assert int(dut.itch_msg_cnt_o.value) == 3
    assert int(dut.drop_pkt_cnt_o.value) == 3
    dut._log.info("test_itch_parser_cut_through_and_filter PASSED (3 valid ITCH, 3 filtered drops)")
