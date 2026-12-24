# ArtixHFT-TickToTrade — Top-level Build & Verification Makefile
# Target: Alientek DaVinci Artix-7 XC7A35T-2FGG484I (125 MHz Gigabit Ethernet)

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
	rtl/top/artixhft_top.sv

.PHONY: all lint sim bitstream clean help

all: lint sim

lint:
	@echo "=== Running Verilator Strict Lint ==="
	$(VERILATOR) --lint-only -Wall \
		-Wno-UNUSEDSIGNAL -Wno-UNUSEDPARAM -Wno-DECLFILENAME \
		--sv $(RTL_SRCS) --top-module artixhft_top
	@echo "Lint PASSED (0 errors)."

sim:
	@echo "=== Running Full Verilator + cocotb Regression ==="
	$(PYTHON) tb/run_all_sims.py

bitstream:
	@echo "=== Running Vivado Non-Project Mode Build (125 MHz) ==="
	$(VIVADO) -mode batch -source scripts/vivado/build_bitstream.tcl

clean:
	rm -rf tb/sim_build tb/__pycache__ tb/*/__pycache__ __pycache__ \
		build/ *.jou *.log *.str .Xil

help:
	@echo "Targets:"
	@echo "  make lint       - Run Verilator strict SystemVerilog lint"
	@echo "  make sim        - Run all 3 Verilator + cocotb verification suites"
	@echo "  make bitstream  - Run Vivado 125 MHz batch build for xc7a35tfgg484-2"
	@echo "  make clean      - Remove build and simulation artifacts"
