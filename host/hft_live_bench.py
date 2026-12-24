#!/usr/bin/env python3
"""
ArtixHFT-TickToTrade v1.1 — PC Host Live Gigabit Ethernet Benchmark Tool

Sends real ITCH binary UDP market-data packets to the Alientek DaVinci FPGA
(default 192.168.1.100:5000), captures the FPGA's hardware OUCH ('O') order
response on UDP port 7000, validates payload integrity, and reports host-to-FPGA
RTT percentiles (min / p50 / p99 / max in microseconds) alongside the FPGA's
deterministic 48 ns (6 cycles @ 125 MHz) internal Tick-to-Trade latency.

Usage:
  1. Direct PC <-> DaVinci Gigabit Ethernet live test:
       sudo ip addr add 192.168.1.10/24 dev eth0
       sudo arp -s 192.168.1.100 00:11:22:33:44:55
       python3 host/hft_live_bench.py --fpga-ip 192.168.1.100 --count 5

  2. Built-in local loopback self-test (no FPGA hardware needed):
       python3 host/hft_live_bench.py --self-test
"""
import argparse
import socket
import statistics
import struct
import threading
import time


def encode_itch_add(order_id: int, side: str, qty: int, symbol_id: int, price: int) -> bytes:
    assert side in ("B", "S")
    return struct.pack("!BQcIHI", ord("A"), order_id, side.encode("ascii"), qty, symbol_id, price)


def encode_itch_cancel(order_id: int, cancel_qty: int) -> bytes:
    return struct.pack("!BQI", ord("X"), order_id, cancel_qty)


def decode_ouch_order(payload: bytes) -> dict:
    if len(payload) < 16:
        raise ValueError(f"OUCH payload too short: {len(payload)} bytes")
    msg_type, token, side_b, qty, sym, price = struct.unpack("!BIcIHI", payload[:16])
    if msg_type != ord("O"):
        raise ValueError(f"Unexpected OUCH msg_type: 0x{msg_type:02X}")
    return {
        "msg_type": "O",
        "token": token,
        "side": side_b.decode("ascii"),
        "qty": qty,
        "symbol_id": sym,
        "price": price,
    }


def _mock_fpga_responder(listen_port: int, reply_port: int, stop_evt: threading.Event):
    """Local UDP mock of ArtixHFT-TickToTrade for --self-test verification."""
    rx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    rx.bind(("127.0.0.1", listen_port))
    rx.settimeout(0.05)
    tx = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    token = 1
    while not stop_evt.is_set():
        try:
            data, _ = rx.recvfrom(2048)
        except socket.timeout:
            continue
        if len(data) >= 20 and data[0] == ord("A"):
            _, _oid, side_b, _qty, sym, price = struct.unpack("!BQcIHI", data[:20])
            if side_b == b"S" and price <= 10015:
                ouch = struct.pack("!BIcIHIH", ord("O"), token, b"B", 100, sym, price, 0)
                tx.sendto(ouch, ("127.0.0.1", reply_port))
                token += 1
    rx.close()
    tx.close()


def run_benchmark(
    fpga_ip: str,
    itch_port: int,
    ouch_port: int,
    symbol_id: int,
    count: int,
    timeout_s: float,
    bind_ip: str = "0.0.0.0",
):
    rx_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    rx_sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    rx_sock.bind((bind_ip, ouch_port))
    rx_sock.settimeout(timeout_s)

    tx_sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    # Seed resting Bid @ 10010 so book is two-sided
    seed_bid = encode_itch_add(order_id=1, side="B", qty=500, symbol_id=symbol_id, price=10010)
    tx_sock.sendto(seed_bid, (fpga_ip, itch_port))
    time.sleep(0.005)

    rtts_us = []
    received = 0
    print(f"=== ArtixHFT-TickToTrade Live Bench -> {fpga_ip}:{itch_port} (listen OUCH UDP/{ouch_port}) ===")

    for i in range(count):
        oid = 100 + i
        ask_price = 10014 - (i % 3)  # <= buy_thresh (10015) -> triggers FPGA BUY
        pkt = encode_itch_add(order_id=oid, side="S", qty=100, symbol_id=symbol_id, price=ask_price)

        t0 = time.perf_counter_ns()
        tx_sock.sendto(pkt, (fpga_ip, itch_port))
        try:
            resp, addr = rx_sock.recvfrom(2048)
            t1 = time.perf_counter_ns()
            order = decode_ouch_order(resp)
            rtt_us = (t1 - t0) / 1000.0
            rtts_us.append(rtt_us)
            received += 1
            print(
                f"  [{i+1:02d}/{count:02d}] OUCH RX from {addr[0]} | "
                f"Token={order['token']} Side={order['side']} Qty={order['qty']} "
                f"Sym=0x{order['symbol_id']:04X} Px={order['price']} | Host RTT={rtt_us:.1f} us"
            )
        except socket.timeout:
            print(f"  [{i+1:02d}/{count:02d}] TIMEOUT waiting for OUCH response (check static ARP / Kill-Switch / position limit)")

        # Cancel the ask to keep book clean for next probe
        tx_sock.sendto(encode_itch_cancel(order_id=oid, cancel_qty=100), (fpga_ip, itch_port))
        time.sleep(0.002)

    rx_sock.close()
    tx_sock.close()

    print("\n=== Benchmark Summary ===")
    print(f"  Sent Triggers : {count}")
    print(f"  OUCH Received : {received}/{count}")
    if rtts_us:
        rtts_sorted = sorted(rtts_us)
        p50 = statistics.median(rtts_sorted)
        p99 = rtts_sorted[min(len(rtts_sorted) - 1, int(0.99 * len(rtts_sorted)))]
        print(f"  Host NIC+OS RTT : min={min(rtts_sorted):.1f} us | p50={p50:.1f} us | p99={p99:.1f} us | max={max(rtts_sorted):.1f} us")
        print("  FPGA Core Wire-to-Wire Latency (verified in RTL): 6 cycles = 48.0 ns @ 125 MHz")
    return received == count


def main():
    parser = argparse.ArgumentParser(description="ArtixHFT-TickToTrade PC Host ITCH/OUCH Benchmark")
    parser.add_argument("--fpga-ip", default="192.168.1.100", help="DaVinci FPGA IPv4 address")
    parser.add_argument("--itch-port", type=int, default=5000, help="FPGA ITCH RX UDP port")
    parser.add_argument("--ouch-port", type=int, default=7000, help="Host OUCH RX UDP port")
    parser.add_argument("--symbol", type=lambda x: int(x, 0), default=0x1001, help="Target 16-bit symbol ID")
    parser.add_argument("--count", type=int, default=5, help="Number of trigger probes (<=5 under default 500 pos cap)")
    parser.add_argument("--timeout", type=float, default=1.0, help="UDP receive timeout (s)")
    parser.add_argument("--self-test", action="store_true", help="Run local loopback self-test without FPGA hardware")
    args = parser.parse_args()

    if args.self_test:
        stop_evt = threading.Event()
        t = threading.Thread(target=_mock_fpga_responder, args=(15000, 17000, stop_evt), daemon=True)
        t.start()
        time.sleep(0.05)
        ok = run_benchmark("127.0.0.1", 15000, 17000, args.symbol, args.count, 0.5, bind_ip="127.0.0.1")
        stop_evt.set()
        t.join(timeout=1.0)
        if not ok:
            raise SystemExit(1)
        print("SELF-TEST PASSED!")
    else:
        ok = run_benchmark(args.fpga_ip, args.itch_port, args.ouch_port, args.symbol, args.count, args.timeout)
        if not ok:
            raise SystemExit(1)


if __name__ == "__main__":
    main()
