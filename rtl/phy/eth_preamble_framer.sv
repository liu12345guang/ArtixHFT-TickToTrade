// =============================================================================
// ArtixHFT-TickToTrade v1.1 — IEEE 802.3 Preamble (7x 0x55) + SFD (0xD5) Framer
//
// RX Path (0-cycle cut-through strip):
//   Detects SFD (0xD5) on incoming GMII stream and forwards DstMAC..FCS cleanly
//   to `eth_udp_itch_parser`.
//
// TX Path (8-byte shift pipeline prepend):
//   Prepends 7 bytes of 0x55 + 1 byte of 0xD5 ahead of every outgoing 64-byte
//   Ethernet frame from `eth_udp_ouch_tx`, delaying the frame body by 8 cycles
//   so the wire carries a fully compliant 72-byte IEEE 802.3 physical frame.
// =============================================================================
module eth_preamble_framer (
    input  logic       clk_i,
    input  logic       rst_ni,

    // PHY-side GMII RX (includes 0x55...0xD5 preamble)
    input  logic       phy_rx_dv_i,
    input  logic [7:0] phy_rx_data_i,

    // Core-side RX (starts cleanly at DstMAC[0])
    output logic       core_rx_dv_o,
    output logic [7:0] core_rx_data_o,

    // Core-side TX (starts at DstMAC[0])
    input  logic       core_tx_en_i,
    input  logic [7:0] core_tx_data_i,

    // PHY-side GMII TX (prepended with 7x 0x55 + 0xD5)
    output logic       phy_tx_en_o,
    output logic [7:0] phy_tx_data_o
);

    // -------------------------------------------------------------------------
    // RX: Cut-Through SFD Detector & Stripper
    // -------------------------------------------------------------------------
    logic rx_in_payload_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_in_payload_q <= 1'b0;
            core_rx_dv_o    <= 1'b0;
            core_rx_data_o  <= 8'd0;
        end else begin
            if (!phy_rx_dv_i) begin
                rx_in_payload_q <= 1'b0;
                core_rx_dv_o    <= 1'b0;
                core_rx_data_o  <= 8'd0;
            end else if (!rx_in_payload_q) begin
                core_rx_dv_o   <= 1'b0;
                core_rx_data_o <= 8'd0;
                if (phy_rx_data_i == 8'hD5) begin
                    rx_in_payload_q <= 1'b1;
                end
            end else begin
                core_rx_dv_o   <= 1'b1;
                core_rx_data_o <= phy_rx_data_i;
            end
        end
    end

    // -------------------------------------------------------------------------
    // TX: 8-Stage Shift Pipeline with Automatic 7x 0x55 + 0xD5 Prepend
    // -------------------------------------------------------------------------
    logic [7:0] tx_en_pipe_q;
    logic [7:0] tx_data_pipe_q [0:7];
    logic       core_tx_en_d_q;
    logic [3:0] pre_cnt_q;
    logic       pre_active_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            tx_en_pipe_q   <= 8'd0;
            for (int i = 0; i < 8; i++) tx_data_pipe_q[i] <= 8'd0;
            core_tx_en_d_q <= 1'b0;
            pre_cnt_q      <= 4'd0;
            pre_active_q   <= 1'b0;
            phy_tx_en_o    <= 1'b0;
            phy_tx_data_o  <= 8'd0;
        end else begin
            core_tx_en_d_q <= core_tx_en_i;

            // Shift incoming core TX bytes by 8 cycles
            tx_en_pipe_q      <= {tx_en_pipe_q[6:0], core_tx_en_i};
            tx_data_pipe_q[0] <= core_tx_data_i;
            for (int i = 1; i < 8; i++) begin
                tx_data_pipe_q[i] <= tx_data_pipe_q[i - 1];
            end

            // Trigger 8-byte Preamble+SFD on rising edge of core_tx_en_i
            if (core_tx_en_i && !core_tx_en_d_q) begin
                pre_active_q  <= 1'b1;
                pre_cnt_q     <= 4'd1;
                phy_tx_en_o   <= 1'b1;
                phy_tx_data_o <= 8'h55;
            end else if (pre_active_q) begin
                phy_tx_en_o   <= 1'b1;
                phy_tx_data_o <= (pre_cnt_q == 4'd7) ? 8'hD5 : 8'h55;
                if (pre_cnt_q == 4'd7) begin
                    pre_active_q <= 1'b0;
                    pre_cnt_q    <= 4'd0;
                end else begin
                    pre_cnt_q <= pre_cnt_q + 4'd1;
                end
            end else if (tx_en_pipe_q[7]) begin
                phy_tx_en_o   <= 1'b1;
                phy_tx_data_o <= tx_data_pipe_q[7];
            end else begin
                phy_tx_en_o   <= 1'b0;
                phy_tx_data_o <= 8'd0;
            end
        end
    end

endmodule
