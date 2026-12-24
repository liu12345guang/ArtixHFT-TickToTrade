// =============================================================================
// ArtixHFT-TickToTrade — Common Package
// Defines ITCH/OUCH protocol constants, internal pipeline structs, and Risk flags
// =============================================================================
package hft_pkg;

    // ITCH 5.0-style binary message types (1-byte ASCII tag)
    localparam logic [7:0] ITCH_ADD_ORDER    = 8'h41; // 'A'
    localparam logic [7:0] ITCH_EXEC_ORDER   = 8'h45; // 'E'
    localparam logic [7:0] ITCH_CANCEL_ORDER = 8'h58; // 'X'

    // OUCH 4.2-style outgoing order message type
    localparam logic [7:0] OUCH_ENTER_ORDER  = 8'h4F; // 'O'

    // Side encoding
    localparam logic [7:0] SIDE_BUY_ASCII    = 8'h42; // 'B'
    localparam logic [7:0] SIDE_SELL_ASCII   = 8'h53; // 'S'
    localparam logic       SIDE_BID          = 1'b0;
    localparam logic       SIDE_ASK          = 1'b1;

    // Order book geometry (tuned for XC7A35T BRAM + 1-cycle BBO priority tree)
    localparam int unsigned ORDER_TABLE_DEPTH = 1024;
    localparam int unsigned ORDER_IDX_W       = $clog2(ORDER_TABLE_DEPTH); // 10 bits
    localparam int unsigned NUM_PRICE_LEVELS  = 64;
    localparam int unsigned PRICE_IDX_W       = $clog2(NUM_PRICE_LEVELS);  // 6 bits

    // Risk rejection reason bitmask
    localparam int unsigned RISK_BIT_KILL_SWITCH = 0;
    localparam int unsigned RISK_BIT_FAT_FINGER  = 1;
    localparam int unsigned RISK_BIT_POS_LIMIT   = 2;
    localparam int unsigned RISK_BIT_PRICE_COLLAR = 3;
    localparam int unsigned RISK_BIT_RATE_LIMIT  = 4;

    // Parsed ITCH event struct (emitted by eth_udp_itch_parser)
    typedef struct packed {
        logic [7:0]  msg_type;
        logic [63:0] order_id;
        logic        side;       // 0 = BID/BUY, 1 = ASK/SELL
        logic [15:0] symbol_id;
        logic [31:0] price;
        logic [31:0] qty;
        logic [31:0] rx_ts;      // Cycle counter captured at trigger point
    } itch_event_t;

    // Top-of-Book snapshot struct (emitted by hardware_order_book)
    typedef struct packed {
        logic        bid_valid;
        logic [31:0] best_bid_price;
        logic [31:0] best_bid_qty;
        logic        ask_valid;
        logic [31:0] best_ask_price;
        logic [31:0] best_ask_qty;
        logic [15:0] symbol_id;
        logic [31:0] rx_ts;
    } bbo_update_t;

    // Outgoing order request struct (emitted by strategy_risk_engine)
    typedef struct packed {
        logic [31:0] order_token;
        logic        side;       // 0 = BUY, 1 = SELL
        logic [15:0] symbol_id;
        logic [31:0] price;
        logic [31:0] qty;
        logic [31:0] rx_ts;
    } order_req_t;

endpackage
