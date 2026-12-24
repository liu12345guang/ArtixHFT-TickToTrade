// =============================================================================
// ArtixHFT-TickToTrade — Deterministic O(1) Hardware Limit Order Book Engine
//
// Architecture:
//   1. BRAM-Friendly Direct-Mapped Order Store (1024 entries indexed by
//      order_id[9:0]) paired with a 1024-bit packed `order_valid_q` bitmap for
//      single-cycle reset/clear without breaking Vivado BRAM inference.
//   2. 64-Tick Bid & Ask Aggregated Quantity Arrays (`bid_level_qty[0..63]`,
//      `ask_level_qty[0..63]`) around `cfg_base_price_i`.
//   3. Single-Cycle Hardware Priority-Encoder BBO Finder:
//      - Best Bid = highest index `i` where `bid_level_qty[i] != 0`
//      - Best Ask = lowest  index `i` where `ask_level_qty[i] != 0`
//      Even if the top-of-book level is completely wiped out by a Cancel or
//      Execute, the true next-best level is recovered in 1 clock cycle!
//
// Latency: 2 clock cycles (Stage 1: Order Store + Level Qty Update,
//                          Stage 2: Priority-Encoder BBO Snapshot Emit).
// =============================================================================
module hardware_order_book
    import hft_pkg::*;
(
    input  logic        clk_i,
    input  logic        rst_ni,

    // Configuration
    input  logic [31:0] cfg_base_price_i, // Price corresponding to tick index 0
    input  logic        clear_book_i,     // Synchronous clear

    // Input ITCH event
    input  logic        itch_valid_i,
    input  itch_event_t itch_event_i,

    // Output BBO update (emitted 2 cycles after valid book-mutating event)
    output logic        bbo_valid_o,
    output bbo_update_t bbo_update_o,

    // Book statistics
    output logic [31:0] active_orders_o,
    output logic [31:0] book_updates_o
);

    // Order store payload (no reset on memory array -> clean Vivado BRAM inference)
    typedef struct packed {
        logic                   side;
        logic [PRICE_IDX_W-1:0] tick_idx;
        logic [31:0]            qty;
        logic [15:0]            tag; // Upper order_id check bits [25:10]
    } order_entry_t;

    order_entry_t                 order_mem [0:ORDER_TABLE_DEPTH-1];
    logic [ORDER_TABLE_DEPTH-1:0] order_valid_q;

    // 64-level aggregated quantities per side (packed arrays for 1-cycle clear)
    logic [NUM_PRICE_LEVELS-1:0][31:0] bid_level_qty;
    logic [NUM_PRICE_LEVELS-1:0][31:0] ask_level_qty;
    logic [NUM_PRICE_LEVELS-1:0]       bid_nonempty_mask;
    logic [NUM_PRICE_LEVELS-1:0]       ask_nonempty_mask;

    // Stage 1 -> Stage 2 pipeline registers
    logic        s1_valid_q;
    logic [15:0] s1_symbol_q;
    logic [31:0] s1_rx_ts_q;

    // Combinational decode for incoming event
    logic [ORDER_IDX_W-1:0] req_ord_idx;
    logic [15:0]            req_ord_tag;
    logic [31:0]            price_delta;
    logic                   price_in_range;
    logic [PRICE_IDX_W-1:0] req_tick_idx;

    assign req_ord_idx    = itch_event_i.order_id[ORDER_IDX_W-1:0];
    assign req_ord_tag    = itch_event_i.order_id[ORDER_IDX_W+15:ORDER_IDX_W];
    assign price_delta    = itch_event_i.price - cfg_base_price_i;
    assign price_in_range = (itch_event_i.price >= cfg_base_price_i) &&
                            (price_delta < NUM_PRICE_LEVELS);
    assign req_tick_idx   = price_delta[PRICE_IDX_W-1:0];

    // Build non-empty bitmasks for 1-cycle BBO priority encoders
    always_comb begin
        for (int i = 0; i < NUM_PRICE_LEVELS; i++) begin
            bid_nonempty_mask[i] = (bid_level_qty[i] != 32'd0);
            ask_nonempty_mask[i] = (ask_level_qty[i] != 32'd0);
        end
    end

    // Priority encoder: Best Bid = highest non-zero index; Best Ask = lowest non-zero index
    logic                   best_bid_found;
    logic [PRICE_IDX_W-1:0] best_bid_idx;
    logic                   best_ask_found;
    logic [PRICE_IDX_W-1:0] best_ask_idx;

    always_comb begin
        best_bid_found = 1'b0;
        best_bid_idx   = '0;
        for (int i = 0; i < NUM_PRICE_LEVELS; i++) begin
            if (bid_nonempty_mask[i]) begin
                best_bid_found = 1'b1;
                best_bid_idx   = i[PRICE_IDX_W-1:0];
            end
        end

        best_ask_found = 1'b0;
        best_ask_idx   = '0;
        for (int i = NUM_PRICE_LEVELS - 1; i >= 0; i--) begin
            if (ask_nonempty_mask[i]) begin
                best_ask_found = 1'b1;
                best_ask_idx   = i[PRICE_IDX_W-1:0];
            end
        end
    end

    // Stage 1: Order Table & Price Level Quantity Update
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            order_valid_q   <= '0;
            bid_level_qty   <= '0;
            ask_level_qty   <= '0;
            s1_valid_q      <= 1'b0;
            s1_symbol_q     <= 16'd0;
            s1_rx_ts_q      <= 32'd0;
            active_orders_o <= 32'd0;
            book_updates_o  <= 32'd0;
        end else if (clear_book_i) begin
            order_valid_q   <= '0;
            bid_level_qty   <= '0;
            ask_level_qty   <= '0;
            s1_valid_q      <= 1'b0;
            active_orders_o <= 32'd0;
        end else begin
            s1_valid_q <= 1'b0;

            if (itch_valid_i) begin
                s1_symbol_q <= itch_event_i.symbol_id;
                s1_rx_ts_q  <= itch_event_i.rx_ts;

                unique case (itch_event_i.msg_type)
                    ITCH_ADD_ORDER: begin
                        if (price_in_range && (itch_event_i.qty != 32'd0) &&
                            !order_valid_q[req_ord_idx]) begin
                            order_valid_q[req_ord_idx] <= 1'b1;
                            order_mem[req_ord_idx]     <= '{
                                side     : itch_event_i.side,
                                tick_idx : req_tick_idx,
                                qty      : itch_event_i.qty,
                                tag      : req_ord_tag
                            };

                            if (itch_event_i.side == SIDE_BID)
                                bid_level_qty[req_tick_idx] <= bid_level_qty[req_tick_idx] + itch_event_i.qty;
                            else
                                ask_level_qty[req_tick_idx] <= ask_level_qty[req_tick_idx] + itch_event_i.qty;

                            active_orders_o <= active_orders_o + 32'd1;
                            book_updates_o  <= book_updates_o + 32'd1;
                            s1_valid_q      <= 1'b1;
                        end
                    end

                    ITCH_EXEC_ORDER, ITCH_CANCEL_ORDER: begin
                        if (order_valid_q[req_ord_idx] &&
                            order_mem[req_ord_idx].tag == req_ord_tag) begin
                            logic [31:0] cur_qty;
                            logic [31:0] dec_qty;
                            logic [PRICE_IDX_W-1:0] cur_tick;
                            logic cur_side;

                            cur_qty  = order_mem[req_ord_idx].qty;
                            cur_tick = order_mem[req_ord_idx].tick_idx;
                            cur_side = order_mem[req_ord_idx].side;
                            dec_qty  = (itch_event_i.qty >= cur_qty) ? cur_qty : itch_event_i.qty;

                            if (dec_qty >= cur_qty) begin
                                order_valid_q[req_ord_idx] <= 1'b0;
                                order_mem[req_ord_idx].qty <= 32'd0;
                                active_orders_o <= active_orders_o - 32'd1;
                            end else begin
                                order_mem[req_ord_idx].qty <= cur_qty - dec_qty;
                            end

                            if (cur_side == SIDE_BID)
                                bid_level_qty[cur_tick] <= bid_level_qty[cur_tick] - dec_qty;
                            else
                                ask_level_qty[cur_tick] <= ask_level_qty[cur_tick] - dec_qty;

                            book_updates_o <= book_updates_o + 32'd1;
                            s1_valid_q     <= 1'b1;
                        end
                    end

                    default: ;
                endcase
            end
        end
    end

    // Stage 2: Priority-Encoder BBO Snapshot Emit (reads post-update arrays)
    always_ff @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            bbo_valid_o  <= 1'b0;
            bbo_update_o <= '0;
        end else begin
            bbo_valid_o <= s1_valid_q;
            if (s1_valid_q) begin
                bbo_update_o.bid_valid      <= best_bid_found;
                bbo_update_o.best_bid_price <= cfg_base_price_i + {26'd0, best_bid_idx};
                bbo_update_o.best_bid_qty   <= best_bid_found ? bid_level_qty[best_bid_idx] : 32'd0;
                bbo_update_o.ask_valid      <= best_ask_found;
                bbo_update_o.best_ask_price <= cfg_base_price_i + {26'd0, best_ask_idx};
                bbo_update_o.best_ask_qty   <= best_ask_found ? ask_level_qty[best_ask_idx] : 32'd0;
                bbo_update_o.symbol_id      <= s1_symbol_q;
                bbo_update_o.rx_ts          <= s1_rx_ts_q;
            end
        end
    end

endmodule
