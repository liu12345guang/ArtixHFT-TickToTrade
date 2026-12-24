// =============================================================================
// ArtixHFT-TickToTrade — Single-Cycle 8-bit IEEE 802.3 Ethernet CRC-32 (FCS)
// Polynomial: 0xEDB88320 (reflected 0x04C11DB7), LSB-first byte processing
// Output FCS bytes are bitwise inverted (~crc_reg) sent LSB-byte first.
// =============================================================================
module crc32_eth (
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        init_i,      // Reset CRC to 0xFFFFFFFF
    input  logic        data_valid_i,
    input  logic [7:0]  data_i,
    output logic [31:0] crc_o        // Final XORed FCS (ready for wire TX)
);
    logic [31:0] crc_q;
    logic [31:0] crc_next;

    // Combinational 8-bit reflected CRC-32 step (unrolls cleanly into ~40 LUTs)
    always_comb begin
        logic [31:0] c;
        c = init_i ? 32'hFFFF_FFFF : crc_q;
        if (data_valid_i) begin
            c = c ^ {24'd0, data_i};
            for (int i = 0; i < 8; i++) begin
                if (c[0])
                    c = (c >> 1) ^ 32'hEDB8_8320;
                else
                    c = (c >> 1);
            end
        end
        crc_next = c;
    end

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            crc_q <= 32'hFFFF_FFFF;
        end else if (init_i || data_valid_i) begin
            crc_q <= crc_next;
        end
    end

    assign crc_o = ~crc_q;

endmodule
