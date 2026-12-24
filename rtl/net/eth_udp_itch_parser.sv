// =============================================================================
// ArtixHFT-TickToTrade — Cut-Through Wire-Speed Ethernet/IPv4/UDP/ITCH Parser
//
// Operates directly on 8-bit GMII/RGMII RX stream at 125 MHz (1 Gbps).
// Zero packet-buffer latency: emits parsed `itch_event_t` on the exact cycle
// the final payload byte arrives on the wire.
//
// Supported Frame Layout (starting after SFD, i.e., first byte = DST MAC[0]):
//   Bytes  0..13 : Ethernet II Header (EtherType at 12..13 must be 0x0800)
//   Bytes 14..33 : IPv4 Header (20B, IHL=5, Protocol at byte 23 must be 0x11)
//   Bytes 34..41 : UDP Header (Dst Port at 36..37 must match cfg_udp_port_i)
//   Bytes 42..   : ITCH Binary Payload (Big-Endian network byte order):
//     - Add Order ('A', 20 bytes total, bytes 42..61):
//         [42]     msg_type = 'A' (0x41)
//         [43..50] order_id (64-bit BE)
//         [51]     side     ('B'=0x42, 'S'=0x53)
//         [52..55] qty      (32-bit BE)
//         [56..57] symbol   (16-bit BE)
//         [58..61] price    (32-bit BE)
//     - Order Executed ('E', 13 bytes total, bytes 42..54):
//         [42]     msg_type = 'E' (0x45)
//         [43..50] order_id (64-bit BE)
//         [51..54] exec_qty (32-bit BE)
//     - Order Cancel ('X', 13 bytes total, bytes 42..54):
//         [42]     msg_type = 'X' (0x58)
//         [43..50] order_id (64-bit BE)
//         [51..54] cancel_qty (32-bit BE)
// =============================================================================
module eth_udp_itch_parser
    import hft_pkg::*;
(
    input  logic        clk_i,
    input  logic        rst_ni,

    // Configuration
    input  logic [15:0] cfg_udp_port_i,
    input  logic [15:0] cfg_symbol_id_i,
    input  logic [31:0] cycle_cnt_i,

    // 8-bit GMII/RGMII RX stream
    input  logic        rx_dv_i,
    input  logic [7:0]  rx_data_i,

    // Parsed ITCH event output (1-cycle pulse)
    output logic        itch_valid_o,
    output itch_event_t itch_event_o,

    // Diagnostic counters
    output logic [31:0] rx_pkt_cnt_o,
    output logic [31:0] itch_msg_cnt_o,
    output logic [31:0] drop_pkt_cnt_o
);

    logic [10:0] byte_cnt_q;
    logic        rx_dv_d_q;
    logic        pkt_ok_q;

    // Header scratch fields
    logic [7:0]  eth_type_hi_q;
    logic [7:0]  udp_port_hi_q;

    // Payload shift/capture registers
    logic [7:0]  msg_type_q;
    logic [63:0] order_id_q;
    logic        side_q;
    logic [31:0] qty_q;
    logic [15:0] symbol_q;
    logic [31:0] price_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            byte_cnt_q     <= 11'd0;
            rx_dv_d_q      <= 1'b0;
            pkt_ok_q       <= 1'b1;
            eth_type_hi_q  <= 8'd0;
            udp_port_hi_q  <= 8'd0;
            msg_type_q     <= 8'd0;
            order_id_q     <= 64'd0;
            side_q         <= 1'b0;
            qty_q          <= 32'd0;
            symbol_q       <= 16'd0;
            price_q        <= 32'd0;
            itch_valid_o   <= 1'b0;
            itch_event_o   <= '0;
            rx_pkt_cnt_o   <= 32'd0;
            itch_msg_cnt_o <= 32'd0;
            drop_pkt_cnt_o <= 32'd0;
        end else begin
            itch_valid_o <= 1'b0;
            rx_dv_d_q    <= rx_dv_i;

            if (rx_dv_i) begin
                // Start of new frame
                if (!rx_dv_d_q) begin
                    byte_cnt_q   <= 11'd1;
                    pkt_ok_q     <= 1'b1;
                    rx_pkt_cnt_o <= rx_pkt_cnt_o + 32'd1;
                end else begin
                    byte_cnt_q <= byte_cnt_q + 11'd1;
                end

                // Byte index is 0 on first cycle (!rx_dv_d_q), else byte_cnt_q
                unique case (rx_dv_d_q ? byte_cnt_q : 11'd0)
                    // Ethernet II EtherType (0x0800 = IPv4)
                    11'd12: eth_type_hi_q <= rx_data_i;
                    11'd13: begin
                        if ({eth_type_hi_q, rx_data_i} != 16'h0800) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end

                    // IPv4 Version/IHL (0x45 = IPv4, 20-byte header)
                    11'd14: begin
                        if (rx_data_i != 8'h45) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end

                    // IPv4 Protocol (0x11 = UDP)
                    11'd23: begin
                        if (rx_data_i != 8'h11) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end

                    // UDP Destination Port
                    11'd36: udp_port_hi_q <= rx_data_i;
                    11'd37: begin
                        if ({udp_port_hi_q, rx_data_i} != cfg_udp_port_i) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end

                    // ITCH Payload Byte 0: Message Type
                    11'd42: begin
                        msg_type_q <= rx_data_i;
                        if (rx_data_i != ITCH_ADD_ORDER &&
                            rx_data_i != ITCH_EXEC_ORDER &&
                            rx_data_i != ITCH_CANCEL_ORDER) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end

                    // Order ID (64-bit big-endian, bytes 43..50)
                    11'd43: order_id_q[63:56] <= rx_data_i;
                    11'd44: order_id_q[55:48] <= rx_data_i;
                    11'd45: order_id_q[47:40] <= rx_data_i;
                    11'd46: order_id_q[39:32] <= rx_data_i;
                    11'd47: order_id_q[31:24] <= rx_data_i;
                    11'd48: order_id_q[23:16] <= rx_data_i;
                    11'd49: order_id_q[15:8]  <= rx_data_i;
                    11'd50: order_id_q[7:0]   <= rx_data_i;

                    // Byte 51: Side for 'A', or Qty[31:24] for 'E'/'X'
                    11'd51: begin
                        if (msg_type_q == ITCH_ADD_ORDER) begin
                            if (rx_data_i == SIDE_BUY_ASCII)
                                side_q <= SIDE_BID;
                            else if (rx_data_i == SIDE_SELL_ASCII)
                                side_q <= SIDE_ASK;
                            else
                                pkt_ok_q <= 1'b0;
                        end else begin
                            qty_q[31:24] <= rx_data_i;
                        end
                    end

                    // Byte 52: Qty[31:24] for 'A', Qty[23:16] for 'E'/'X'
                    11'd52: begin
                        if (msg_type_q == ITCH_ADD_ORDER)
                            qty_q[31:24] <= rx_data_i;
                        else
                            qty_q[23:16] <= rx_data_i;
                    end

                    // Byte 53: Qty[23:16] for 'A', Qty[15:8] for 'E'/'X'
                    11'd53: begin
                        if (msg_type_q == ITCH_ADD_ORDER)
                            qty_q[23:16] <= rx_data_i;
                        else
                            qty_q[15:8] <= rx_data_i;
                    end

                    // Byte 54: Qty[15:8] for 'A', Qty[7:0] (FINAL BYTE) for 'E'/'X'
                    11'd54: begin
                        if (msg_type_q == ITCH_ADD_ORDER) begin
                            qty_q[15:8] <= rx_data_i;
                        end else if (pkt_ok_q) begin
                            // Cut-through emit for 'E' / 'X' on exact final byte!
                            itch_valid_o          <= 1'b1;
                            itch_event_o.msg_type <= msg_type_q;
                            itch_event_o.order_id <= order_id_q;
                            itch_event_o.side     <= 1'b0;
                            itch_event_o.symbol_id <= cfg_symbol_id_i;
                            itch_event_o.price    <= 32'd0;
                            itch_event_o.qty      <= {qty_q[31:8], rx_data_i};
                            itch_event_o.rx_ts    <= cycle_cnt_i;
                            itch_msg_cnt_o        <= itch_msg_cnt_o + 32'd1;
                        end
                    end

                    // Add Order ('A') remaining fields: bytes 55..61
                    11'd55: qty_q[7:0]     <= rx_data_i;
                    11'd56: symbol_q[15:8] <= rx_data_i;
                    11'd57: begin
                        symbol_q[7:0] <= rx_data_i;
                        if (msg_type_q == ITCH_ADD_ORDER &&
                            {symbol_q[15:8], rx_data_i} != cfg_symbol_id_i) begin
                            pkt_ok_q <= 1'b0;
                        end
                    end
                    11'd58: price_q[31:24] <= rx_data_i;
                    11'd59: price_q[23:16] <= rx_data_i;
                    11'd60: price_q[15:8]  <= rx_data_i;
                    11'd61: begin
                        if (msg_type_q == ITCH_ADD_ORDER && pkt_ok_q) begin
                            // Cut-through emit for 'A' on exact final byte!
                            itch_valid_o           <= 1'b1;
                            itch_event_o.msg_type  <= ITCH_ADD_ORDER;
                            itch_event_o.order_id  <= order_id_q;
                            itch_event_o.side      <= side_q;
                            itch_event_o.symbol_id <= symbol_q;
                            itch_event_o.price     <= {price_q[31:8], rx_data_i};
                            itch_event_o.qty       <= qty_q;
                            itch_event_o.rx_ts     <= cycle_cnt_i;
                            itch_msg_cnt_o         <= itch_msg_cnt_o + 32'd1;
                        end
                    end

                    default: ;
                endcase
            end else begin
                // End of frame detection for drop stats
                if (rx_dv_d_q && !pkt_ok_q) begin
                    drop_pkt_cnt_o <= drop_pkt_cnt_o + 32'd1;
                end
                byte_cnt_q <= 11'd0;
            end
        end
    end

endmodule
