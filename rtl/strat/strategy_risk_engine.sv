// =============================================================================
// ArtixHFT-TickToTrade — 1-Cycle Strategy Trigger + 5-Rule Pre-Trade Risk Firewall
//
// Strategy Logic (evaluated in 1 cycle upon BBO update):
//   - BUY trigger : bid_valid && ask_valid && (
//                       (best_ask_price <= cfg_buy_thresh_i) ||
//                       (spread <= cfg_max_spread_i && best_bid_qty >= (best_ask_qty << 2))
//                     )
//   - SELL trigger: bid_valid && ask_valid && (
//                       (best_bid_price >= cfg_sell_thresh_i) ||
//                       (spread <= cfg_max_spread_i && best_ask_qty >= (best_bid_qty << 2))
//                     )
//
// Hardware Pre-Trade Risk Firewall (SEC Rule 15c3-5 / Exchange Compliance):
//   [Bit 0] Kill-Switch       : Immediate hardware halt (`kill_switch_i == 1`)
//   [Bit 1] Fat-Finger Cap    : `cfg_order_qty_i == 0` or `cfg_order_qty_i > cfg_max_order_qty_i`
//   [Bit 2] Net Position Cap  : `|net_pos + signed_qty| > cfg_max_position_i`
//   [Bit 3] Price Collar      : `order_price < cfg_min_price_i || order_price > cfg_max_price_i`
//   [Bit 4] Rate Limiter      : `cooldown_cnt_q != 0` (min cycles between orders)
// =============================================================================
module strategy_risk_engine
    import hft_pkg::*;
(
    input  logic               clk_i,
    input  logic               rst_ni,

    // Strategy configuration
    input  logic               cfg_strat_en_i,
    input  logic [31:0]        cfg_buy_thresh_i,
    input  logic [31:0]        cfg_sell_thresh_i,
    input  logic [31:0]        cfg_max_spread_i,
    input  logic [31:0]        cfg_order_qty_i,

    // Pre-Trade Risk Firewall configuration
    input  logic               kill_switch_i,
    input  logic [31:0]        cfg_max_order_qty_i,
    input  logic signed [31:0] cfg_max_position_i,
    input  logic [31:0]        cfg_min_price_i,
    input  logic [31:0]        cfg_max_price_i,
    input  logic [31:0]        cfg_min_gap_cycles_i,

    // Input BBO snapshot
    input  logic               bbo_valid_i,
    input  bbo_update_t        bbo_update_i,

    // Backpressure from TX MAC
    input  logic               tx_ready_i,

    // Approved outgoing order (1-cycle pulse)
    output logic               order_valid_o,
    output order_req_t         order_req_o,

    // Risk & position telemetry
    output logic signed [31:0] net_position_o,
    output logic [31:0]        orders_sent_cnt_o,
    output logic [31:0]        risk_reject_cnt_o,
    output logic [4:0]         last_reject_mask_o
);

    logic [31:0]        token_cnt_q;
    logic [31:0]        cooldown_cnt_q;
    logic signed [31:0] net_pos_q;

    // Combinational strategy & risk evaluation
    logic        both_valid;
    logic [31:0] spread;
    logic        buy_signal;
    logic        sell_signal;
    logic        fire_any;
    logic        fire_side;
    logic [31:0] fire_price;

    logic [4:0]         reject_mask;
    logic signed [31:0] signed_qty;
    logic signed [31:0] next_pos;
    logic               pos_violation;

    always_comb begin
        both_valid = bbo_update_i.bid_valid && bbo_update_i.ask_valid;
        spread     = (bbo_update_i.best_ask_price >= bbo_update_i.best_bid_price)
                     ? (bbo_update_i.best_ask_price - bbo_update_i.best_bid_price)
                     : 32'd0;

        buy_signal = cfg_strat_en_i && bbo_valid_i && both_valid && (
            (bbo_update_i.best_ask_price <= cfg_buy_thresh_i) ||
            ((spread <= cfg_max_spread_i) && (bbo_update_i.best_bid_qty >= (bbo_update_i.best_ask_qty << 2)))
        );

        sell_signal = cfg_strat_en_i && bbo_valid_i && both_valid && !buy_signal && (
            (bbo_update_i.best_bid_price >= cfg_sell_thresh_i) ||
            ((spread <= cfg_max_spread_i) && (bbo_update_i.best_ask_qty >= (bbo_update_i.best_bid_qty << 2)))
        );

        fire_any   = buy_signal || sell_signal;
        fire_side  = sell_signal ? SIDE_ASK : SIDE_BID;
        fire_price = sell_signal ? bbo_update_i.best_bid_price : bbo_update_i.best_ask_price;

        signed_qty = $signed(cfg_order_qty_i);
        next_pos   = (fire_side == SIDE_BID) ? (net_pos_q + signed_qty) : (net_pos_q - signed_qty);
        pos_violation = (next_pos > cfg_max_position_i) || (next_pos < -cfg_max_position_i);

        reject_mask = 5'b00000;
        if (kill_switch_i)
            reject_mask[RISK_BIT_KILL_SWITCH] = 1'b1;
        if ((cfg_order_qty_i == 32'd0) || (cfg_order_qty_i > cfg_max_order_qty_i))
            reject_mask[RISK_BIT_FAT_FINGER] = 1'b1;
        if (pos_violation)
            reject_mask[RISK_BIT_POS_LIMIT] = 1'b1;
        if ((fire_price < cfg_min_price_i) || (fire_price > cfg_max_price_i))
            reject_mask[RISK_BIT_PRICE_COLLAR] = 1'b1;
        if (cooldown_cnt_q != 32'd0)
            reject_mask[RISK_BIT_RATE_LIMIT] = 1'b1;
    end

    assign net_position_o = net_pos_q;

    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            token_cnt_q        <= 32'd1;
            cooldown_cnt_q     <= 32'd0;
            net_pos_q          <= 32'sd0;
            order_valid_o      <= 1'b0;
            order_req_o        <= '0;
            orders_sent_cnt_o  <= 32'd0;
            risk_reject_cnt_o  <= 32'd0;
            last_reject_mask_o <= 5'd0;
        end else begin
            order_valid_o <= 1'b0;

            if (cooldown_cnt_q != 32'd0) begin
                cooldown_cnt_q <= cooldown_cnt_q - 32'd1;
            end

            if (fire_any) begin
                if (reject_mask != 5'd0) begin
                    risk_reject_cnt_o  <= risk_reject_cnt_o + 32'd1;
                    last_reject_mask_o <= reject_mask;
                end else if (tx_ready_i) begin
                    order_valid_o           <= 1'b1;
                    order_req_o.order_token <= token_cnt_q;
                    order_req_o.side        <= fire_side;
                    order_req_o.symbol_id   <= bbo_update_i.symbol_id;
                    order_req_o.price       <= fire_price;
                    order_req_o.qty         <= cfg_order_qty_i;
                    order_req_o.rx_ts       <= bbo_update_i.rx_ts;

                    token_cnt_q       <= token_cnt_q + 32'd1;
                    net_pos_q         <= next_pos;
                    cooldown_cnt_q    <= cfg_min_gap_cycles_i;
                    orders_sent_cnt_o <= orders_sent_cnt_o + 32'd1;
                end
            end
        end
    end

endmodule
