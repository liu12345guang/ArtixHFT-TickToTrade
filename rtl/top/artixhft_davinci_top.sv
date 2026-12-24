// =============================================================================
// ArtixHFT-TickToTrade v1.1 — Alientek DaVinci (XC7A35T-2FGG484I) Board Top
//
// Connects the Realtek RTL8211E Gigabit Ethernet PHY directly to `artixhft_top`
// via `rgmii_to_gmii_bridge` (Artix-7 IDDR/ODDR) + `eth_preamble_framer`.
// Runs the entire Tick-to-Trade pipeline synchronously in the 125 MHz RX clock
// domain to eliminate async-FIFO CDC latency on the critical trading path.
//
// On-Board Controls & Indicators:
//   - key_kill_ni : Active-low board push-button -> instant hardware Kill-Switch
//   - led_o[0]    : 125 MHz PHY clock heartbeat (~1 Hz)
//   - led_o[1]    : Latched/blinking valid ITCH packet activity
//   - led_o[2]    : Latched/blinking OUCH order fired
//   - led_o[3]    : Risk Firewall reject / Kill-Switch active indicator
// =============================================================================
module artixhft_davinci_top #(
    parameter int unsigned PHY_RST_CYCLES = 1_250_000, // 10 ms @ 125 MHz
    parameter logic [47:0] BOARD_MAC      = 48'h00_11_22_33_44_55,
    parameter logic [47:0] HOST_MAC       = 48'hFF_FF_FF_FF_FF_FF, // Broadcast default for plug-and-play bench
    parameter logic [31:0] BOARD_IP       = 32'hC0_A8_01_64,       // 192.168.1.100
    parameter logic [31:0] HOST_IP        = 32'hC0_A8_01_0A,       // 192.168.1.10
    parameter logic [15:0] ITCH_UDP_PORT  = 16'd5000,
    parameter logic [15:0] OUCH_SRC_PORT  = 16'd6000,
    parameter logic [15:0] OUCH_DST_PORT  = 16'd7000,
    parameter logic [15:0] TARGET_SYMBOL  = 16'h1001,
    parameter logic [31:0] BASE_PRICE     = 32'd10000
) (
    input  logic       sys_clk_i,      // 50 MHz on-board crystal (reserved for future UART/CSR)
    input  logic       sys_rst_ni,     // Active-low board reset button
    input  logic       key_kill_ni,    // Active-low physical Kill-Switch button

    // Realtek RTL8211E RGMII pins
    input  logic       eth_rxc_i,
    input  logic       eth_rx_ctl_i,
    input  logic [3:0] eth_rxd_i,
    output logic       eth_txc_o,
    output logic       eth_tx_ctl_o,
    output logic [3:0] eth_txd_o,
    output logic       eth_rst_no,

    // On-board status LEDs
    output logic [3:0] led_o
);

    logic       gmii_clk;
    logic       gmii_rst_n;
    logic       phy_rx_dv;
    logic       phy_rx_er;
    logic [7:0] phy_rxd;
    logic       phy_tx_en;
    logic [7:0] phy_txd;

    logic       core_rx_dv;
    logic [7:0] core_rxd;
    logic       core_tx_en;
    logic [7:0] core_txd;

    // 1. Artix-7 IDDR/ODDR RGMII <-> GMII Bridge
    rgmii_to_gmii_bridge #(
        .PHY_RST_CYCLES (PHY_RST_CYCLES)
    ) u_rgmii_bridge (
        .sys_rst_ni     (sys_rst_ni),
        .rgmii_rxc_i    (eth_rxc_i),
        .rgmii_rx_ctl_i (eth_rx_ctl_i),
        .rgmii_rxd_i    (eth_rxd_i),
        .rgmii_txc_o    (eth_txc_o),
        .rgmii_tx_ctl_o (eth_tx_ctl_o),
        .rgmii_txd_o    (eth_txd_o),
        .eth_rst_no     (eth_rst_no),
        .gmii_clk_o     (gmii_clk),
        .gmii_rst_no    (gmii_rst_n),
        .gmii_rx_dv_o   (phy_rx_dv),
        .gmii_rx_er_o   (phy_rx_er),
        .gmii_rxd_o     (phy_rxd),
        .gmii_tx_en_i   (phy_tx_en),
        .gmii_tx_er_i   (1'b0),
        .gmii_txd_i     (phy_txd)
    );

    // 2. IEEE 802.3 Preamble (7x 0x55) + SFD (0xD5) Framer
    eth_preamble_framer u_preamble_framer (
        .clk_i          (gmii_clk),
        .rst_ni         (gmii_rst_n),
        .phy_rx_dv_i    (phy_rx_dv && !phy_rx_er),
        .phy_rx_data_i  (phy_rxd),
        .core_rx_dv_o   (core_rx_dv),
        .core_rx_data_o (core_rxd),
        .core_tx_en_i   (core_tx_en),
        .core_tx_data_i (core_txd),
        .phy_tx_en_o    (phy_tx_en),
        .phy_tx_data_o  (phy_txd)
    );

    // 2-FF synchronizer for physical Kill-Switch button (active-low -> active-high)
    logic [1:0] kill_sync_q;
    always_ff @(posedge gmii_clk or negedge gmii_rst_n) begin
        if (!gmii_rst_n)
            kill_sync_q <= 2'b00;
        else
            kill_sync_q <= {kill_sync_q[0], ~key_kill_ni};
    end

    // Telemetry wires
    logic [31:0]        rx_pkt_cnt;
    logic [31:0]        itch_msg_cnt;
    logic [31:0]        drop_pkt_cnt;
    logic [31:0]        active_orders;
    logic [31:0]        book_updates;
    logic signed [31:0] net_position;
    logic [31:0]        orders_sent_cnt;
    logic [31:0]        risk_reject_cnt;
    logic [4:0]         last_reject_mask;
    logic [31:0]        last_latency_cycles;
    logic [31:0]        min_latency_cycles;
    logic [31:0]        max_latency_cycles;

    // 3. Core Ultra-Low-Latency Tick-to-Trade Engine
    artixhft_top u_hft_core (
        .clk_i                 (gmii_clk),
        .rst_ni                (gmii_rst_n),
        .rx_dv_i               (core_rx_dv),
        .rx_data_i             (core_rxd),
        .tx_en_o               (core_tx_en),
        .tx_data_o             (core_txd),
        .cfg_itch_udp_port_i   (ITCH_UDP_PORT),
        .cfg_symbol_id_i       (TARGET_SYMBOL),
        .cfg_base_price_i      (BASE_PRICE),
        .clear_book_i          (1'b0),
        .cfg_src_mac_i         (BOARD_MAC),
        .cfg_dst_mac_i         (HOST_MAC),
        .cfg_src_ip_i          (BOARD_IP),
        .cfg_dst_ip_i          (HOST_IP),
        .cfg_src_port_i        (OUCH_SRC_PORT),
        .cfg_dst_port_i        (OUCH_DST_PORT),
        .cfg_strat_en_i        (1'b1),
        .cfg_buy_thresh_i      (BASE_PRICE + 32'd15),
        .cfg_sell_thresh_i     (BASE_PRICE + 32'd45),
        .cfg_max_spread_i      (32'd5),
        .cfg_order_qty_i       (32'd100),
        .kill_switch_i         (kill_sync_q[1]),
        .cfg_max_order_qty_i   (32'd200),
        .cfg_max_position_i    (32'sd500),
        .cfg_min_price_i       (BASE_PRICE + 32'd1),
        .cfg_max_price_i       (BASE_PRICE + 32'd60),
        .cfg_min_gap_cycles_i  (32'd10),
        .rx_pkt_cnt_o          (rx_pkt_cnt),
        .itch_msg_cnt_o        (itch_msg_cnt),
        .drop_pkt_cnt_o        (drop_pkt_cnt),
        .active_orders_o       (active_orders),
        .book_updates_o        (book_updates),
        .net_position_o        (net_position),
        .orders_sent_cnt_o     (orders_sent_cnt),
        .risk_reject_cnt_o     (risk_reject_cnt),
        .last_reject_mask_o    (last_reject_mask),
        .last_latency_cycles_o (last_latency_cycles),
        .min_latency_cycles_o  (min_latency_cycles),
        .max_latency_cycles_o  (max_latency_cycles)
    );

    // 4. Status LEDs
    logic [26:0] hb_cnt_q;
    always_ff @(posedge gmii_clk or negedge gmii_rst_n) begin
        if (!gmii_rst_n)
            hb_cnt_q <= 27'd0;
        else
            hb_cnt_q <= hb_cnt_q + 27'd1;
    end

    assign led_o[0] = hb_cnt_q[26];
    assign led_o[1] = (itch_msg_cnt != 32'd0);
    assign led_o[2] = (orders_sent_cnt != 32'd0);
    assign led_o[3] = kill_sync_q[1] || (risk_reject_cnt != 32'd0);

endmodule
