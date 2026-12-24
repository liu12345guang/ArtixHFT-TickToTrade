#!/usr/bin/env python3
"""
Unified Verilator 5.006 + cocotb 1.9.2 regression runner for ArtixHFT-TickToTrade v1.1.
"""
import os
import sys
from pathlib import Path
from cocotb.runner import get_runner

ROOT = Path(__file__).resolve().parent.parent

SUITES = [
    {
        "name": "test_itch_parser",
        "toplevel": "eth_udp_itch_parser",
        "sources": [
            ROOT / "rtl/pkg/hft_pkg.sv",
            ROOT / "rtl/net/eth_udp_itch_parser.sv",
        ],
        "test_module": "test_itch_parser",
        "test_dir": ROOT / "tb/test_itch_parser",
        "extra_build_args": [],
    },
    {
        "name": "test_order_book",
        "toplevel": "hardware_order_book",
        "sources": [
            ROOT / "rtl/pkg/hft_pkg.sv",
            ROOT / "rtl/book/hardware_order_book.sv",
        ],
        "test_module": "test_order_book",
        "test_dir": ROOT / "tb/test_order_book",
        "extra_build_args": [],
    },
    {
        "name": "test_tick_to_trade_e2e",
        "toplevel": "artixhft_top",
        "sources": [
            ROOT / "rtl/pkg/hft_pkg.sv",
            ROOT / "rtl/net/crc32_eth.sv",
            ROOT / "rtl/net/eth_udp_itch_parser.sv",
            ROOT / "rtl/book/hardware_order_book.sv",
            ROOT / "rtl/strat/strategy_risk_engine.sv",
            ROOT / "rtl/net/eth_udp_ouch_tx.sv",
            ROOT / "rtl/top/artixhft_top.sv",
        ],
        "test_module": "test_tick_to_trade_e2e",
        "test_dir": ROOT / "tb/test_tick_to_trade_e2e",
        "extra_build_args": [],
    },
    {
        "name": "test_rgmii_board_e2e",
        "toplevel": "artixhft_davinci_top",
        "sources": [
            ROOT / "rtl/pkg/hft_pkg.sv",
            ROOT / "rtl/net/crc32_eth.sv",
            ROOT / "rtl/net/eth_udp_itch_parser.sv",
            ROOT / "rtl/book/hardware_order_book.sv",
            ROOT / "rtl/strat/strategy_risk_engine.sv",
            ROOT / "rtl/net/eth_udp_ouch_tx.sv",
            ROOT / "rtl/top/artixhft_top.sv",
            ROOT / "rtl/phy/rgmii_to_gmii_bridge.sv",
            ROOT / "rtl/phy/eth_preamble_framer.sv",
            ROOT / "rtl/top/artixhft_davinci_top.sv",
        ],
        "test_module": "test_rgmii_board_e2e",
        "test_dir": ROOT / "tb/test_rgmii_board_e2e",
        "extra_build_args": ["-GPHY_RST_CYCLES=8"],
    },
]


def main():
    runner = get_runner("verilator")
    for s in SUITES:
        print(f"\n================ RUNNING {s['name']} ================")
        build_dir = ROOT / "tb/sim_build" / s["name"]
        runner.build(
            verilog_sources=[str(p) for p in s["sources"]],
            hdl_toplevel=s["toplevel"],
            build_dir=str(build_dir),
            always=True,
            build_args=[
                "--sv",
                "-Wno-UNUSEDSIGNAL",
                "-Wno-UNUSEDPARAM",
                "-Wno-DECLFILENAME",
            ] + s["extra_build_args"],
        )
        sys.path.insert(0, str(s["test_dir"]))
        os.environ["PYTHONPATH"] = f"{s['test_dir']}:{ROOT / 'tb'}:{os.environ.get('PYTHONPATH', '')}"
        runner.test(
            hdl_toplevel=s["toplevel"],
            test_module=s["test_module"],
            build_dir=str(build_dir),
            test_dir=str(build_dir),
        )
    print("\nALL 4/4 ArtixHFT-TickToTrade v1.1 VERILATOR + COCOTB SUITES PASSED!")


if __name__ == "__main__":
    main()
