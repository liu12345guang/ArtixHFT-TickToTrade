// =============================================================================
// ArtixHFT-TickToTrade v1.1 — Xilinx Artix-7 RGMII <-> GMII Physical Bridge
// Target PHY : Realtek RTL8211E (1000BASE-T RGMII, 125 MHz DDR)
// Target FPGA: Alientek DaVinci XC7A35T-2FGG484I
//
// Synthesis (`ifdef SYNTHESIS):
//   Instantiates native Xilinx 7-Series IDDR (SAME_EDGE_PIPELINED) and
//   ODDR (SAME_EDGE) primitives for timing-closed 125 MHz DDR I/O.
// Simulation (`ifndef SYNTHESIS):
//   Cycle-accurate behavioral dual-edge DDR model for Verilator + cocotb.
// =============================================================================
module rgmii_to_gmii_bridge #(
    parameter int unsigned PHY_RST_CYCLES = 1_250_000 // 10 ms @ 125 MHz (override small in sim)
) (
    input  logic       sys_rst_ni,      // Asynchronous board reset (active-low)

    // RGMII PHY pins (125 MHz DDR, 4-bit)
    input  logic       rgmii_rxc_i,
    input  logic       rgmii_rx_ctl_i,
    input  logic [3:0] rgmii_rxd_i,

    output logic       rgmii_txc_o,
    output logic       rgmii_tx_ctl_o,
    output logic [3:0] rgmii_txd_o,
    output logic       eth_rst_no,      // RTL8211E hardware reset (active-low, >=10ms)

    // Internal 125 MHz SDR GMII interface (8-bit, synchronous to gmii_clk_o)
    output logic       gmii_clk_o,
    output logic       gmii_rst_no,
    output logic       gmii_rx_dv_o,
    output logic       gmii_rx_er_o,
    output logic [7:0] gmii_rxd_o,

    input  logic       gmii_tx_en_i,
    input  logic       gmii_tx_er_i,
    input  logic [7:0] gmii_txd_i
);

    // -------------------------------------------------------------------------
    // 1. Global Clock Buffer & Synchronized Reset + RTL8211E Reset Timer
    // -------------------------------------------------------------------------
`ifdef SYNTHESIS
    BUFG u_bufg_rxc (
        .I (rgmii_rxc_i),
        .O (gmii_clk_o)
    );
`else
    assign gmii_clk_o = rgmii_rxc_i;
`endif

    // 2-FF reset synchronizer into gmii_clk_o domain
    logic [1:0] rst_sync_q;
    always_ff @(posedge gmii_clk_o or negedge sys_rst_ni) begin
        if (!sys_rst_ni)
            rst_sync_q <= 2'b00;
        else
            rst_sync_q <= {rst_sync_q[0], 1'b1};
    end
    assign gmii_rst_no = rst_sync_q[1];

    // Hold RTL8211E in reset for PHY_RST_CYCLES after power-up/reset
    logic [23:0] phy_rst_cnt_q;
    always_ff @(posedge gmii_clk_o or negedge gmii_rst_no) begin
        if (!gmii_rst_no) begin
            phy_rst_cnt_q <= 24'd0;
            eth_rst_no    <= 1'b0;
        end else if (phy_rst_cnt_q < PHY_RST_CYCLES[23:0]) begin
            phy_rst_cnt_q <= phy_rst_cnt_q + 24'd1;
            eth_rst_no    <= 1'b0;
        end else begin
            eth_rst_no    <= 1'b1;
        end
    end

    // -------------------------------------------------------------------------
    // 2. RGMII RX (4-bit DDR) -> GMII RX (8-bit SDR)
    //    RGMII spec: rising edge = rxd[3:0] & rx_dv;
    //                falling edge = rxd[7:4] & (rx_dv ^ rx_er)
    // -------------------------------------------------------------------------
    logic       rx_dv_raw;
    logic       rx_ctl_fall;
    logic [3:0] rxd_lo;
    logic [3:0] rxd_hi;

`ifdef SYNTHESIS
    IDDR #(
        .DDR_CLK_EDGE ("SAME_EDGE_PIPELINED"),
        .INIT_Q1      (1'b0),
        .INIT_Q2      (1'b0),
        .SRTYPE       ("SYNC")
    ) u_iddr_rx_ctl (
        .Q1 (rx_dv_raw),
        .Q2 (rx_ctl_fall),
        .C  (gmii_clk_o),
        .CE (1'b1),
        .D  (rgmii_rx_ctl_i),
        .R  (1'b0),
        .S  (1'b0)
    );

    genvar gi;
    generate
        for (gi = 0; gi < 4; gi++) begin : gen_iddr_rxd
            IDDR #(
                .DDR_CLK_EDGE ("SAME_EDGE_PIPELINED"),
                .INIT_Q1      (1'b0),
                .INIT_Q2      (1'b0),
                .SRTYPE       ("SYNC")
            ) u_iddr_rxd (
                .Q1 (rxd_lo[gi]),
                .Q2 (rxd_hi[gi]),
                .C  (gmii_clk_o),
                .CE (1'b1),
                .D  (rgmii_rxd_i[gi]),
                .R  (1'b0),
                .S  (1'b0)
            );
        end
    endgenerate
`else
    // Behavioral SAME_EDGE_PIPELINED model for simulation
    logic       sim_rx_ctl_pos, sim_rx_ctl_neg;
    logic [3:0] sim_rxd_pos, sim_rxd_neg;

    always_ff @(posedge gmii_clk_o or negedge gmii_rst_no) begin
        if (!gmii_rst_no) begin
            sim_rx_ctl_pos <= 1'b0;
            sim_rxd_pos    <= 4'd0;
            rx_dv_raw      <= 1'b0;
            rx_ctl_fall    <= 1'b0;
            rxd_lo         <= 4'd0;
            rxd_hi         <= 4'd0;
        end else begin
            sim_rx_ctl_pos <= rgmii_rx_ctl_i;
            sim_rxd_pos    <= rgmii_rxd_i;
            rx_dv_raw      <= sim_rx_ctl_pos;
            rx_ctl_fall    <= sim_rx_ctl_neg;
            rxd_lo         <= sim_rxd_pos;
            rxd_hi         <= sim_rxd_neg;
        end
    end

    always_ff @(negedge gmii_clk_o or negedge gmii_rst_no) begin
        if (!gmii_rst_no) begin
            sim_rx_ctl_neg <= 1'b0;
            sim_rxd_neg    <= 4'd0;
        end else begin
            sim_rx_ctl_neg <= rgmii_rx_ctl_i;
            sim_rxd_neg    <= rgmii_rxd_i;
        end
    end
`endif

    assign gmii_rx_dv_o = rx_dv_raw;
    assign gmii_rx_er_o = rx_dv_raw ^ rx_ctl_fall;
    assign gmii_rxd_o   = {rxd_hi, rxd_lo};

    // -------------------------------------------------------------------------
    // 3. GMII TX (8-bit SDR) -> RGMII TX (4-bit DDR)
    //    RGMII spec: rising edge = txd[3:0] & tx_en;
    //                falling edge = txd[7:4] & (tx_en ^ tx_er)
    //    RTL8211E TXC delay mode (TXDLY=1 on DaVinci) adds 2 ns internal skew,
    //    so ODDR forwards gmii_clk_o directly to rgmii_txc_o.
    // -------------------------------------------------------------------------
    logic tx_ctl_fall;
    assign tx_ctl_fall = gmii_tx_en_i ^ gmii_tx_er_i;

`ifdef SYNTHESIS
    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) u_oddr_txc (
        .Q  (rgmii_txc_o),
        .C  (gmii_clk_o),
        .CE (1'b1),
        .D1 (1'b1),
        .D2 (1'b0),
        .R  (1'b0),
        .S  (1'b0)
    );

    ODDR #(
        .DDR_CLK_EDGE ("SAME_EDGE"),
        .INIT         (1'b0),
        .SRTYPE       ("SYNC")
    ) u_oddr_tx_ctl (
        .Q  (rgmii_tx_ctl_o),
        .C  (gmii_clk_o),
        .CE (1'b1),
        .D1 (gmii_tx_en_i),
        .D2 (tx_ctl_fall),
        .R  (1'b0),
        .S  (1'b0)
    );

    genvar go;
    generate
        for (go = 0; go < 4; go++) begin : gen_oddr_txd
            ODDR #(
                .DDR_CLK_EDGE ("SAME_EDGE"),
                .INIT         (1'b0),
                .SRTYPE       ("SYNC")
            ) u_oddr_txd (
                .Q  (rgmii_txd_o[go]),
                .C  (gmii_clk_o),
                .CE (1'b1),
                .D1 (gmii_txd_i[go]),
                .D2 (gmii_txd_i[go + 4]),
                .R  (1'b0),
                .S  (1'b0)
            );
        end
    endgenerate
`else
    // Behavioral SAME_EDGE ODDR model for simulation
    logic       tx_en_pos_q, tx_ctl_neg_q;
    logic [3:0] txd_lo_q, txd_hi_q;

    always_ff @(posedge gmii_clk_o or negedge gmii_rst_no) begin
        if (!gmii_rst_no) begin
            tx_en_pos_q  <= 1'b0;
            tx_ctl_neg_q <= 1'b0;
            txd_lo_q     <= 4'd0;
            txd_hi_q     <= 4'd0;
        end else begin
            tx_en_pos_q  <= gmii_tx_en_i;
            tx_ctl_neg_q <= tx_ctl_fall;
            txd_lo_q     <= gmii_txd_i[3:0];
            txd_hi_q     <= gmii_txd_i[7:4];
        end
    end

    assign rgmii_txc_o    = gmii_clk_o;
    assign rgmii_tx_ctl_o = gmii_clk_o ? tx_en_pos_q : tx_ctl_neg_q;
    assign rgmii_txd_o    = gmii_clk_o ? txd_lo_q    : txd_hi_q;
`endif

endmodule
