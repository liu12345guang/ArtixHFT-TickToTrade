"""
cocotb golden-model testbench for hardware_order_book:
Verifies 120+ randomized Add/Execute/Cancel operations and top-of-book wipeout recovery
against an exact Python reference limit order book.
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
from pkt_utils import pack_itch_event, unpack_bbo_update


class RefOrderBook:
    def __init__(self, base_price: int, num_levels: int = 64):
        self.base_price = base_price
        self.num_levels = num_levels
        self.orders = {}  # order_id -> [side, price, qty]
        self.bids = {}    # price -> total_qty
        self.asks = {}    # price -> total_qty

    def add(self, oid: int, side: int, price: int, qty: int):
        self.orders[oid] = [side, price, qty]
        book = self.bids if side == 0 else self.asks
        book[price] = book.get(price, 0) + qty

    def reduce(self, oid: int, dec: int):
        side, price, cur = self.orders[oid]
        actual = min(cur, dec)
        book = self.bids if side == 0 else self.asks
        book[price] -= actual
        if book[price] == 0:
            del book[price]
        if actual >= cur:
            del self.orders[oid]
        else:
            self.orders[oid][2] = cur - actual

    def bbo(self):
        bid_valid = 1 if self.bids else 0
        best_bid_p = max(self.bids.keys()) if bid_valid else self.base_price
        best_bid_q = self.bids[best_bid_p] if bid_valid else 0

        ask_valid = 1 if self.asks else 0
        best_ask_p = min(self.asks.keys()) if ask_valid else self.base_price
        best_ask_q = self.asks[best_ask_p] if ask_valid else 0
        return bid_valid, best_bid_p, best_bid_q, ask_valid, best_ask_p, best_ask_q


async def drive_event(dut, msg_type: int, oid: int, side: int, price: int, qty: int, ts: int):
    dut.itch_valid_i.value = 1
    dut.itch_event_i.value = pack_itch_event(msg_type, oid, side, 0x1001, price, qty, ts)
    await RisingEdge(dut.clk_i)
    dut.itch_valid_i.value = 0
    # 2-cycle latency: wait for bbo_valid_o
    for _ in range(4):
        await RisingEdge(dut.clk_i)
        if int(dut.bbo_valid_o.value):
            return unpack_bbo_update(int(dut.bbo_update_o.value))
    raise AssertionError("bbo_valid_o did not assert within 4 cycles")


@cocotb.test()
async def test_order_book_golden_and_bbo_wipeout(dut):
    cocotb.start_soon(Clock(dut.clk_i, 8, units="ns").start())

    base_price = 10000
    dut.rst_ni.value = 0
    dut.cfg_base_price_i.value = base_price
    dut.clear_book_i.value = 0
    dut.itch_valid_i.value = 0
    dut.itch_event_i.value = 0
    for _ in range(4):
        await RisingEdge(dut.clk_i)
    dut.rst_ni.value = 1
    await RisingEdge(dut.clk_i)

    ref = RefOrderBook(base_price)

    # Directed Top-of-Book Wipeout Test:
    # Add Bids at 10010 (qty 100) and 10020 (qty 50), then cancel 10020 -> BBO must instantly recover to 10010!
    for oid, side, price, qty in [
        (1, 0, 10010, 100),
        (2, 0, 10020, 50),
        (3, 1, 10030, 80),
        (4, 1, 10040, 120),
    ]:
        ref.add(oid, side, price, qty)
        bbo = await drive_event(dut, ord("A"), oid, side, price, qty, oid)
        assert (bbo["bid_valid"], bbo["best_bid_price"], bbo["best_bid_qty"],
                bbo["ask_valid"], bbo["best_ask_price"], bbo["best_ask_qty"]) == ref.bbo()

    # Wipe out best bid (10020) and best ask (10030)
    ref.reduce(2, 50)
    bbo = await drive_event(dut, ord("X"), 2, 0, 0, 50, 10)
    assert bbo["best_bid_price"] == 10010 and bbo["best_bid_qty"] == 100

    ref.reduce(3, 80)
    bbo = await drive_event(dut, ord("E"), 3, 0, 0, 80, 11)
    assert bbo["best_ask_price"] == 10040 and bbo["best_ask_qty"] == 120

    # Randomized 120-operation golden-model fuzzing
    rng = random.Random(2026)
    next_oid = 10
    for step in range(120):
        active_ids = list(ref.orders.keys())
        if not active_ids or (len(active_ids) < 30 and rng.random() < 0.65):
            oid = next_oid
            next_oid += 1
            side = rng.randint(0, 1)
            price = base_price + (rng.randint(0, 30) if side == 0 else rng.randint(31, 63))
            qty = rng.randint(10, 500)
            ref.add(oid, side, price, qty)
            bbo = await drive_event(dut, ord("A"), oid, side, price, qty, 100 + step)
        else:
            oid = rng.choice(active_ids)
            cur_qty = ref.orders[oid][2]
            dec = cur_qty if rng.random() < 0.5 else rng.randint(1, cur_qty)
            msg = ord("E") if rng.random() < 0.5 else ord("X")
            ref.reduce(oid, dec)
            bbo = await drive_event(dut, msg, oid, 0, 0, dec, 100 + step)

        exp = ref.bbo()
        got = (bbo["bid_valid"], bbo["best_bid_price"], bbo["best_bid_qty"],
               bbo["ask_valid"], bbo["best_ask_price"], bbo["best_ask_qty"])
        assert got == exp, f"Step {step} BBO mismatch: got={got}, exp={exp}"

    assert int(dut.active_orders_o.value) == len(ref.orders)
    dut._log.info(f"test_order_book_golden_and_bbo_wipeout PASSED (126 ops, active={len(ref.orders)})")
