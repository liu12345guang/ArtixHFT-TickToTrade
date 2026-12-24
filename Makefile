# ArtixHFT-TickToTrade v1.1 — Top-level Build & Verification Makefile
# Target: Alientek DaVinci Artix-7 XC7A35T-2FGG484I (RTL8211E 125 MHz RGMII)

PYTHON ?= python3
VERILATOR ?= verilator
VIVADO ?= vivado

RTL_SRCS := \
	rtl/pkg/hft_pkg.sv \
	rtl/net/crc32_eth.sv \
	rtl/net/eth_udp_itch_parser.sv \
	rtl/book/hardware_order_book.sv \
	rtl/strat/strategy_risk_engine.sv \
	rtl/net/eth_udp_ouch_tx.sv \
	rtl/top/artixhft_top.sv \
	rtl/phy/rgmii_to_gmii_bridge.sv \
	rtl/phy/eth_preamble_framer.sv \
	rtl/top/artixhft_davinci_top.sv

.PHONY: all lint sim host-test bitstream clean help

all: lint sim host-test

lint:
	@echo "=== Running Verilator Strict Lint (Board Top) ==="
	$(VERILATOR) --lint-only -Wall \
		-Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		--sv $(RTL_SRCS) --top-module artixhft_davinci_top
	@echo "Lint PASSED (0 errors, 0 warnings)."

sim:
	@echo "=== Running Full Verilator + cocotb Regression (4/4 Suites) ==="
	$(PYTHON) tb/run_all_sims.py

host-test:
	@echo "=== Running PC Host Benchmark Loopback Self-Test ==="
	$(PYTHON) host/hft_live_bench.py --self-test --count 5

bitstream:
	@echo "=== Running Vivado Non-Project Mode Build (125 MHz RGMII) ==="
	$(VIVADO) -mode batch -source scripts/vivado/build_bitstream.tcl

clean:
	rm -rf tb/sim_build tb/__pycache__ tb/*/__pycache__ host/__pycache__ __pycache__ \
		build/ *.jou *.log *.str .Xil

help:
	@echo "Targets:"
	@echo "  make lint       - Run Verilator strict SystemVerilog lint on board top"
	@echo "  make sim        - Run all 4 Verilator + cocotb verification suites"
	@echo "  make host-test  - Run PC host ITCH/OUCH benchmark loopback self-test"
	@echo "  make bitstream  - Run Vivado 125 MHz batch build for xc7a35tfgg484-2"
	@echo "  make clean      - Remove build and simulation artifacts"
