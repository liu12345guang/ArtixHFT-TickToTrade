// =============================================================================
// ArtixHFT-TickToTrade — Wire-Speed Ethernet/IPv4/UDP/OUCH Order Packetizer
//
// Serializes an approved `order_req_t` directly into a complete 64-byte
// Ethernet II frame (including 4-byte IEEE 802.3 CRC-32 FCS) on 8-bit GMII TX:
//   Bytes  0..13 : Ethernet II Header (Dst MAC, Src MAC, EtherType 0x0800)
//   Bytes 14..33 : IPv4 Header (20B, TotalLen=46B, Proto=0x11, Live Checksum)
//   Bytes 34..41 : UDP Header (8B, Len=26B, Checksum=0x0000 optional in IPv4)
//   Bytes 42..59 : OUCH Enter-Order Payload (18B, padded to 60B frame body):
//                    [42]     'O' (0x4F)
//                    [43..46] order_token (32-bit BE)
//                    [47]     side ('B'=0x42 or 'S'=0x53)
//                    [48..51] qty (32-bit BE)
//                    [52..53] symbol_id (16-bit BE)
//                    [54..57] price (32-bit BE)
//                    [58..59] reserved padding (0x0000)
//   Bytes 60..63 : IEEE 802.3 CRC-32 FCS (LSB byte first)
//
// Includes 12-byte Inter-Frame Gap (IFG) after FCS per IEEE 802.3 standard.
// =============================================================================
module eth_udp_ouch_tx
    import hft_pkg::*;
(
    input  logic        clk_i,
    input  logic        rst_ni,

    // Network configuration
    input  logic [47:0] cfg_src_mac_i,
    input  logic [47:0] cfg_dst_mac_i,
    input  logic [31:0] cfg_src_ip_i,
    input  logic [31:0] cfg_dst_ip_i,
    input  logic [15:0] cfg_src_port_i,
    input  logic [15:0] cfg_dst_port_i,

    // Order request input
    input  logic        order_valid_i,
    input  order_req_t  order_req_i,
    output logic        tx_ready_o,

    // 8-bit GMII/RGMII TX stream
    output logic        tx_en_o,
    output logic [7:0]  tx_data_o,

    // Timestamp strobe on first TX byte (for exact wire-to-wire latency profiling)
    output logic        tx_sof_pulse_o,
    output logic [31:0] tx_sof_rx_ts_o
);

    localparam logic [15:0] IP_TOTAL_LEN = 16'd46; // 20B IP + 8B UDP + 18B OUCH
    localparam logic [15:0] UDP_LEN      = 16'd26; // 8B UDP + 18B OUCH

    typedef enum logic [1:0] {
        ST_IDLE = 2'd0,
        ST_BODY = 2'd1,
        ST_FCS  = 2'd2,
        ST_IFG  = 2'd3
    } tx_state_e;

    tx_state_e   state_q;
    logic [6:0]  byte_idx_q;
    order_req_t  req_q;
    logic [15:0] ip_id_q;
    logic [15:0] ip_csum_q;
    logic [31:0] fcs_latch_q;

    // Live RFC 1071 IPv4 Header Checksum computation for current config + ip_id_q
    logic [15:0] ip_csum_calc;
    always_comb begin
        logic [31:0] sum;
        sum = 32'h0000_4500                      // Ver/IHL/DSCP
            + {16'd0, IP_TOTAL_LEN}              // Total Length (46)
            + {16'd0, ip_id_q}                   // Identification
            + 32'h0000_4000                      // Flags (DF) + Frag Offset
            + 32'h0000_4011                      // TTL=64, Proto=UDP (17)
            + {16'd0, cfg_src_ip_i[31:16]}
            + {16'd0, cfg_src_ip_i[15:0]}
            + {16'd0, cfg_dst_ip_i[31:16]}
            + {16'd0, cfg_dst_ip_i[15:0]};
        // Fold 32-bit sum to 16-bit one's complement
        sum = (sum & 32'h0000_FFFF) + (sum >> 16);
        sum = (sum & 32'h0000_FFFF) + (sum >> 16);
        ip_csum_calc = ~sum[15:0];
    end

    // Combinational frame body byte mux (bytes 0..59)
    logic [7:0] body_byte;
    always_comb begin
        unique case (byte_idx_q)
            // Ethernet II Header (0..13)
            7'd0:  body_byte = cfg_dst_mac_i[47:40];
            7'd1:  body_byte = cfg_dst_mac_i[39:32];
            7'd2:  body_byte = cfg_dst_mac_i[31:24];
            7'd3:  body_byte = cfg_dst_mac_i[23:16];
            7'd4:  body_byte = cfg_dst_mac_i[15:8];
            7'd5:  body_byte = cfg_dst_mac_i[7:0];
            7'd6:  body_byte = cfg_src_mac_i[47:40];
            7'd7:  body_byte = cfg_src_mac_i[39:32];
            7'd8:  body_byte = cfg_src_mac_i[31:24];
            7'd9:  body_byte = cfg_src_mac_i[23:16];
            7'd10: body_byte = cfg_src_mac_i[15:8];
            7'd11: body_byte = cfg_src_mac_i[7:0];
            7'd12: body_byte = 8'h08;
            7'd13: body_byte = 8'h00;

            // IPv4 Header (14..33)
            7'd14: body_byte = 8'h45;
            7'd15: body_byte = 8'h00;
            7'd16: body_byte = IP_TOTAL_LEN[15:8];
            7'd17: body_byte = IP_TOTAL_LEN[7:0];
            7'd18: body_byte = ip_id_q[15:8];
            7'd19: body_byte = ip_id_q[7:0];
            7'd20: body_byte = 8'h40;
            7'd21: body_byte = 8'h00;
            7'd22: body_byte = 8'h40; // TTL = 64
            7'd23: body_byte = 8'h11; // UDP
            7'd24: body_byte = ip_csum_q[15:8];
            7'd25: body_byte = ip_csum_q[7:0];
            7'd26: body_byte = cfg_src_ip_i[31:24];
            7'd27: body_byte = cfg_src_ip_i[23:16];
            7'd28: body_byte = cfg_src_ip_i[15:8];
            7'd29: body_byte = cfg_src_ip_i[7:0];
            7'd30: body_byte = cfg_dst_ip_i[31:24];
            7'd31: body_byte = cfg_dst_ip_i[23:16];
            7'd32: body_byte = cfg_dst_ip_i[15:8];
            7'd33: body_byte = cfg_dst_ip_i[7:0];

            // UDP Header (34..41)
            7'd34: body_byte = cfg_src_port_i[15:8];
            7'd35: body_byte = cfg_src_port_i[7:0];
            7'd36: body_byte = cfg_dst_port_i[15:8];
            7'd37: body_byte = cfg_dst_port_i[7:0];
            7'd38: body_byte = UDP_LEN[15:8];
            7'd39: body_byte = UDP_LEN[7:0];
            7'd40: body_byte = 8'h00;
            7'd41: body_byte = 8'h00;

            // OUCH Enter-Order Payload (42..59)
            7'd42: body_byte = OUCH_ENTER_ORDER;
            7'd43: body_byte = req_q.order_token[31:24];
            7'd44: body_byte = req_q.order_token[23:16];
            7'd45: body_byte = req_q.order_token[15:8];
            7'd46: body_byte = req_q.order_token[7:0];
            7'd47: body_byte = (req_q.side == SIDE_BID) ? SIDE_BUY_ASCII : SIDE_SELL_ASCII;
            7'd48: body_byte = req_q.qty[31:24];
            7'd49: body_byte = req_q.qty[23:16];
            7'd50: body_byte = req_q.qty[15:8];
            7'd51: body_byte = req_q.qty[7:0];
            7'd52: body_byte = req_q.symbol_id[15:8];
            7'd53: body_byte = req_q.symbol_id[7:0];
            7'd54: body_byte = req_q.price[31:24];
            7'd55: body_byte = req_q.price[23:16];
            7'd56: body_byte = req_q.price[15:8];
            7'd57: body_byte = req_q.price[7:0];
            7'd58: body_byte = 8'h00;
            7'd59: body_byte = 8'h00;
            default: body_byte = 8'h00;
        endcase
    end

    // IEEE 802.3 CRC-32 instance
    logic        crc_init;
    logic        crc_valid;
    logic [31:0] crc_val;

    assign crc_init  = (state_q == ST_BODY) && (byte_idx_q == 7'd0);
    assign crc_valid = (state_q == ST_BODY);

    crc32_eth u_crc32 (
        .clk_i        (clk_i),
        .rst_ni       (rst_ni),
        .init_i       (crc_init),
        .data_valid_i (crc_valid),
        .data_i       (body_byte),
        .crc_o        (crc_val)
    );

    assign tx_ready_o = (state_q == ST_IDLE);

    // TX FSM
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q        <= ST_IDLE;
            byte_idx_q     <= 7'd0;
            req_q          <= '0;
            ip_id_q        <= 16'd1;
            ip_csum_q      <= 16'd0;
            fcs_latch_q    <= 32'd0;
            tx_en_o        <= 1'b0;
            tx_data_o      <= 8'd0;
            tx_sof_pulse_o <= 1'b0;
            tx_sof_rx_ts_o <= 32'd0;
        end else begin
            tx_sof_pulse_o <= 1'b0;

            unique case (state_q)
                ST_IDLE: begin
                    tx_en_o   <= 1'b0;
                    tx_data_o <= 8'd0;
                    if (order_valid_i) begin
                        req_q      <= order_req_i;
                        ip_csum_q  <= ip_csum_calc;
                        byte_idx_q <= 7'd0;
                        state_q    <= ST_BODY;
                    end
                end

                ST_BODY: begin
                    tx_en_o   <= 1'b1;
                    tx_data_o <= body_byte;
                    if (byte_idx_q == 7'd0) begin
                        tx_sof_pulse_o <= 1'b1;
                        tx_sof_rx_ts_o <= req_q.rx_ts;
                    end
                    if (byte_idx_q == 7'd59) begin
                        byte_idx_q <= 7'd0;
                        state_q    <= ST_FCS;
                    end else begin
                        byte_idx_q <= byte_idx_q + 7'd1;
                    end
                end

                ST_FCS: begin
                    tx_en_o <= 1'b1;
                    // On byte_idx_q==0, crc_val holds the completed FCS of bytes 0..59
                    unique case (byte_idx_q[1:0])
                        2'd0: begin
                            tx_data_o   <= crc_val[7:0];
                            fcs_latch_q <= crc_val;
                        end
                        2'd1: tx_data_o <= fcs_latch_q[15:8];
                        2'd2: tx_data_o <= fcs_latch_q[23:16];
                        2'd3: tx_data_o <= fcs_latch_q[31:24];
                    endcase

                    if (byte_idx_q == 7'd3) begin
                        byte_idx_q <= 7'd0;
                        ip_id_q    <= ip_id_q + 16'd1;
                        state_q    <= ST_IFG;
                    end else begin
                        byte_idx_q <= byte_idx_q + 7'd1;
                    end
                end

                ST_IFG: begin
                    tx_en_o   <= 1'b0;
                    tx_data_o <= 8'd0;
                    if (byte_idx_q == 7'd11) begin
                        byte_idx_q <= 7'd0;
                        state_q    <= ST_IDLE;
                    end else begin
                        byte_idx_q <= byte_idx_q + 7'd1;
                    end
                end
            endcase
        end
    end

endmodule
