"""
Ethernet / IPv4 / UDP / ITCH / OUCH packet utilities + IEEE 802.3 CRC-32 verifier.
"""
import struct
import zlib


def ipv4_checksum(header: bytes) -> int:
    assert len(header) == 20
    words = struct.unpack("!10H", header)
    s = sum(words)
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return (~s) & 0xFFFF


def build_eth_ipv4_udp(
    payload: bytes,
    dst_mac: bytes = b"\x00\x11\x22\x33\x44\x55",
    src_mac: bytes = b"\xAA\xBB\xCC\xDD\xEE\xFF",
    src_ip: bytes = b"\xC0\xA8\x01\x0A",
    dst_ip: bytes = b"\xC0\xA8\x01\x64",
    src_port: int = 12345,
    dst_port: int = 5000,
    proto: int = 17,
    eth_type: int = 0x0800,
) -> bytes:
    eth = dst_mac + src_mac + struct.pack("!H", eth_type)
    udp_len = 8 + len(payload)
    ip_total_len = 20 + udp_len
    ip_hdr_no_csum = struct.pack(
        "!BBHHHBBH4s4s",
        0x45, 0x00, ip_total_len, 0x0001, 0x4000, 64, proto, 0, src_ip, dst_ip
    )
    csum = ipv4_checksum(ip_hdr_no_csum)
    ip_hdr = struct.pack(
        "!BBHHHBBH4s4s",
        0x45, 0x00, ip_total_len, 0x0001, 0x4000, 64, proto, csum, src_ip, dst_ip
    )
    udp_hdr = struct.pack("!HHHH", src_port, dst_port, udp_len, 0)
    return eth + ip_hdr + udp_hdr + payload


def build_itch_add(order_id: int, side: str, qty: int, symbol_id: int, price: int) -> bytes:
    assert side in ("B", "S")
    return struct.pack("!BQcIHI", ord("A"), order_id, side.encode("ascii"), qty, symbol_id, price)


def build_itch_exec(order_id: int, exec_qty: int) -> bytes:
    return struct.pack("!BQI", ord("E"), order_id, exec_qty)


def build_itch_cancel(order_id: int, cancel_qty: int) -> bytes:
    return struct.pack("!BQI", ord("X"), order_id, cancel_qty)


def pack_itch_event(msg_type: int, order_id: int, side: int, symbol_id: int, price: int, qty: int, rx_ts: int) -> int:
    val = 0
    val = (val << 8) | (msg_type & 0xFF)
    val = (val << 64) | (order_id & 0xFFFFFFFFFFFFFFFF)
    val = (val << 1) | (side & 0x1)
    val = (val << 16) | (symbol_id & 0xFFFF)
    val = (val << 32) | (price & 0xFFFFFFFF)
    val = (val << 32) | (qty & 0xFFFFFFFF)
    val = (val << 32) | (rx_ts & 0xFFFFFFFF)
    return val


def unpack_itch_event(val: int) -> dict:
    rx_ts = val & 0xFFFFFFFF
    qty = (val >> 32) & 0xFFFFFFFF
    price = (val >> 64) & 0xFFFFFFFF
    symbol_id = (val >> 96) & 0xFFFF
    side = (val >> 112) & 0x1
    order_id = (val >> 113) & 0xFFFFFFFFFFFFFFFF
    msg_type = (val >> 177) & 0xFF
    return {
        "msg_type": msg_type,
        "order_id": order_id,
        "side": side,
        "symbol_id": symbol_id,
        "price": price,
        "qty": qty,
        "rx_ts": rx_ts,
    }


def unpack_bbo_update(val: int) -> dict:
    rx_ts = val & 0xFFFFFFFF
    symbol_id = (val >> 32) & 0xFFFF
    best_ask_qty = (val >> 48) & 0xFFFFFFFF
    best_ask_price = (val >> 80) & 0xFFFFFFFF
    ask_valid = (val >> 112) & 0x1
    best_bid_qty = (val >> 113) & 0xFFFFFFFF
    best_bid_price = (val >> 145) & 0xFFFFFFFF
    bid_valid = (val >> 177) & 0x1
    return {
        "bid_valid": bid_valid,
        "best_bid_price": best_bid_price,
        "best_bid_qty": best_bid_qty,
        "ask_valid": ask_valid,
        "best_ask_price": best_ask_price,
        "best_ask_qty": best_ask_qty,
        "symbol_id": symbol_id,
        "rx_ts": rx_ts,
    }


def parse_and_verify_ouch_frame(frame: bytes) -> dict:
    assert len(frame) == 64, f"Expected 64-byte Ethernet frame, got {len(frame)}"
    body = frame[:60]
    rx_fcs = struct.unpack("<I", frame[60:64])[0]
    exp_fcs = zlib.crc32(body) & 0xFFFFFFFF
    assert rx_fcs == exp_fcs, f"IEEE 802.3 CRC-32 mismatch: got 0x{rx_fcs:08X}, expected 0x{exp_fcs:08X}"

    dst_mac = body[0:6]
    src_mac = body[6:12]
    eth_type = struct.unpack("!H", body[12:14])[0]
    assert eth_type == 0x0800, f"Bad EtherType: 0x{eth_type:04X}"

    ip_hdr = body[14:34]
    assert ipv4_checksum(ip_hdr) == 0, "Invalid IPv4 header checksum"
    ver_ihl, _, total_len, ip_id, _, ttl, proto, _, src_ip, dst_ip = struct.unpack("!BBHHHBBH4s4s", ip_hdr)
    assert ver_ihl == 0x45 and proto == 17 and total_len == 46

    src_port, dst_port, udp_len, _ = struct.unpack("!HHHH", body[34:42])
    assert udp_len == 26

    msg_type, token, side_b, qty, sym, price = struct.unpack("!BIcIHI", body[42:58])
    assert msg_type == ord("O"), f"Expected OUCH 'O', got 0x{msg_type:02X}"

    return {
        "dst_mac": dst_mac,
        "src_mac": src_mac,
        "src_ip": src_ip,
        "dst_ip": dst_ip,
        "src_port": src_port,
        "dst_port": dst_port,
        "ip_id": ip_id,
        "token": token,
        "side": side_b.decode("ascii"),
        "qty": qty,
        "symbol_id": sym,
        "price": price,
        "fcs": rx_fcs,
    }
