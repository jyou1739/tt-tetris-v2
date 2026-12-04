// ----------------------------------------------------------------
// Constants
// ----------------------------------------------------------------
`define PIXEL_WIDTH  640
`define PIXEL_HEIGHT 480

// Tetris board dimensions
`define BLOCK_SIZE   20
`define BLOCKS_WIDE  10
`define BLOCKS_HIGH  22
`define BOARD_WIDTH  (`BLOCKS_WIDE * `BLOCK_SIZE)
`define BOARD_HEIGHT (`BLOCKS_HIGH * `BLOCK_SIZE)
`define BOARD_X (((`PIXEL_WIDTH  - `BOARD_WIDTH)  / 2) - 1)
`define BOARD_Y (((`PIXEL_HEIGHT - `BOARD_HEIGHT) / 2) - 1)

// Bit widths
`define BITS_BLK_POS   8
`define BITS_X_POS     4
`define BITS_Y_POS     5
`define BITS_ROT       2
`define BITS_PER_BLOCK 3

// Piece types
`define EMPTY_BLOCK 3'b000
`define I_BLOCK     3'b001
`define O_BLOCK     3'b010
`define T_BLOCK     3'b011
`define S_BLOCK     3'b100
`define Z_BLOCK     3'b101
`define J_BLOCK     3'b110
`define L_BLOCK     3'b111

// Colors
`define WHITE  6'b111111
`define BLACK  6'b000000
`define GRAY   6'b101010
`define CYAN   6'b001111
`define YELLOW 6'b111100
`define PURPLE 6'b110011
`define GREEN  6'b001100
`define RED    6'b110000
`define BLUE   6'b000011
`define ORANGE 6'b111000

// Modes (Idle = game over, drop = hard drop, shift = clearing row)
`define MODE_BITS  3
`define MODE_PLAY  0
`define MODE_DROP  1
`define MODE_PAUSE 2
`define MODE_IDLE  3
`define MODE_SHIFT 4

`define DROP_TIMER_MAX 10000

// ----------------------------------------------------------------
// Top level taken from Workshop
// ----------------------------------------------------------------
module tt_um_jyou1739_tetris_v2(
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);

// Color of the current pixle being drawn
reg [5:0] rgb;   // RGB222

// Buttons and pause switch
wire btn_left   = ui_in[0];
wire btn_right  = ui_in[1];
wire btn_rotate = ui_in[2];
wire btn_down   = ui_in[3];
wire btn_drop   = ui_in[4];
wire sw_pause   = ui_in[5];

// VGA timing
wire hsync, vsync, display_on;
wire [9:0] vga_x, vga_y;

hvsync_generator hvsync_gen (
    .clk(clk),
    .reset(~rst_n),
    .hsync(hsync),
    .vsync(vsync),
    .display_on(display_on),
    .hpos(vga_x),
    .vpos(vga_y)
);

// Forces black during blanking
wire [5:0] pixel_rgb = display_on ? rgb : 6'b000000;

assign uo_out = {
    hsync,
    pixel_rgb[1], pixel_rgb[3], pixel_rgb[5],
    vsync,
    pixel_rgb[0], pixel_rgb[2], pixel_rgb[4]
};

assign uio_out = 8'h00;
assign uio_oe  = 8'h00;

wire _unused_ok = &{ena, uio_in, ui_in[7:6]};

// ----------------------------------------------------------------
// Drop timer: must reach its max before the user may hard-drop.
// ----------------------------------------------------------------
reg [13:0] drop_timer;

// ----------------------------------------------------------------
// Piece selection: cycling counter 1..7
// ----------------------------------------------------------------
reg [`BITS_PER_BLOCK-1:0] random_piece;
always @(posedge clk) begin
    if (random_piece == 7) random_piece <= 1;
    else                   random_piece <= random_piece + 1;
end

// ----------------------------------------------------------------
// Input edge detect - Holding a button gives 1 action rater than
// one per clock
// ----------------------------------------------------------------
reg btn_drop_p, btn_rotate_p, btn_left_p, btn_right_p, btn_down_p, sw_pause_p;
always @(posedge clk) begin
    btn_drop_p   <= btn_drop;
    btn_rotate_p <= btn_rotate;
    btn_left_p   <= btn_left;
    btn_right_p  <= btn_right;
    btn_down_p   <= btn_down;
    sw_pause_p   <= sw_pause;
end
wire btn_drop_en     = btn_drop   & ~btn_drop_p;
wire btn_rotate_en   = btn_rotate & ~btn_rotate_p;
wire btn_left_en     = btn_left   & ~btn_left_p;
wire btn_right_en    = btn_right  & ~btn_right_p;
wire btn_down_en     = btn_down   & ~btn_down_p;
wire sw_pause_toggle = sw_pause   ^  sw_pause_p;   // either edge

// ----------------------------------------------------------------
// Mode state and game clock - Remembers what to retrn to after
// pause and internal game clock which reset per piece running
// when its play mode
// ----------------------------------------------------------------
reg [`MODE_BITS-1:0] mode, old_mode;

wire game_clk;
reg  game_clk_rst;
game_clock game_clock_ (
    .clk(clk),
    .rst(game_clk_rst),
    .pause(mode != `MODE_PLAY),
    .game_clk(game_clk)
);

// ----------------------------------------------------------------
// Board storage: row-major, one 10-bit word per row
// ----------------------------------------------------------------
// board[y][x] is the cell at column x of row y. Keeping a whole row in one
// word lets a row be tested, cleared or shifted as a SINGLE operation, with
// no loop over ten 220-way reads and no wide packed vector.
// Every board write is BLOCKING: a tetromino often has two cells in the same
// row, and sequential blocking read-modify-writes to that row accumulate them
// correctly (and it keeps the array free of mixed blocking/non-blocking).
reg [9:0] board [0:21];
integer i;

// ----------------------------------------------------------------
// Falling-piece state
// ----------------------------------------------------------------
// Current pieces position and rotation
reg [`BITS_PER_BLOCK-1:0] cur_piece;
reg [`BITS_X_POS-1:0]     cur_pos_x;
reg [`BITS_Y_POS-1:0]     cur_pos_y;
reg [`BITS_ROT-1:0]       cur_rot;

// Candidate placement for the pending action
reg [`BITS_X_POS-1:0] test_pos_x;
reg [`BITS_Y_POS-1:0] test_pos_y;
reg [`BITS_ROT-1:0]   test_rot;

always @(*) begin
    test_pos_x = cur_pos_x;
    test_pos_y = cur_pos_y;
    test_rot   = cur_rot;
    if (mode == `MODE_PLAY) begin
        if (game_clk || btn_down_en) test_pos_y = cur_pos_y + 1;
        else if (btn_left_en)        test_pos_x = cur_pos_x - 1;
        else if (btn_right_en)       test_pos_x = cur_pos_x + 1;
        else if (btn_rotate_en)      test_rot   = cur_rot + 1;
    end else if (mode == `MODE_DROP && !game_clk_rst) begin
        test_pos_y = cur_pos_y + 1;
    end
end

// ----------------------------------------------------------------
// Geometry
// ----------------------------------------------------------------
wire [7:0] cur_off_1, cur_off_2, cur_off_3, cur_off_4;
wire [2:0] cur_width, cur_height;
calc_cur_blk calc_cur_blk_ (
    .piece(cur_piece), .rot(cur_rot),
    .off_1(cur_off_1), .off_2(cur_off_2), .off_3(cur_off_3), .off_4(cur_off_4),
    .width(cur_width), .height(cur_height)
);

wire [7:0] t_off_1, t_off_2, t_off_3, t_off_4;
wire [2:0] t_width, t_height;
calc_cur_blk calc_test_blk_ (
    .piece(cur_piece), .rot(test_rot),
    .off_1(t_off_1), .off_2(t_off_2), .off_3(t_off_3), .off_4(t_off_4),
    .width(t_width), .height(t_height)
);

wire [7:0] base_cur  = cur_pos_y  * `BLOCKS_WIDE + cur_pos_x;
wire [7:0] base_test = test_pos_y * `BLOCKS_WIDE + test_pos_x;

wire [`BITS_BLK_POS-1:0] cur_blk_1 = base_cur + cur_off_1;
wire [`BITS_BLK_POS-1:0] cur_blk_2 = base_cur + cur_off_2;
wire [`BITS_BLK_POS-1:0] cur_blk_3 = base_cur + cur_off_3;
wire [`BITS_BLK_POS-1:0] cur_blk_4 = base_cur + cur_off_4;

wire [`BITS_BLK_POS-1:0] test_blk_1 = base_test + t_off_1;
wire [`BITS_BLK_POS-1:0] test_blk_2 = base_test + t_off_2;
wire [`BITS_BLK_POS-1:0] test_blk_3 = base_test + t_off_3;
wire [`BITS_BLK_POS-1:0] test_blk_4 = base_test + t_off_4;

// ----------------------------------------------------------------
// Collision
// ----------------------------------------------------------------
// Returns a 1 if any of the four cells is occupied.
// The board memory is read directly here (not via a function) because
// Yosys does not synthesise array reads hidden inside a function/task.
reg test_intersects;   // previewed placement collides
reg game_over;         // spawned piece overlaps the stack at the top row

always @(*) begin
    test_intersects = 1'b0;
    if (test_blk_1 < 8'd220) test_intersects = test_intersects | board[test_blk_1 / `BLOCKS_WIDE][test_blk_1 % `BLOCKS_WIDE];
    if (test_blk_2 < 8'd220) test_intersects = test_intersects | board[test_blk_2 / `BLOCKS_WIDE][test_blk_2 % `BLOCKS_WIDE];
    if (test_blk_3 < 8'd220) test_intersects = test_intersects | board[test_blk_3 / `BLOCKS_WIDE][test_blk_3 % `BLOCKS_WIDE];
    if (test_blk_4 < 8'd220) test_intersects = test_intersects | board[test_blk_4 / `BLOCKS_WIDE][test_blk_4 % `BLOCKS_WIDE];

    game_over = 1'b0;
    if (cur_pos_y == 0) begin
        if (cur_blk_1 < 8'd220) game_over = game_over | board[cur_blk_1 / `BLOCKS_WIDE][cur_blk_1 % `BLOCKS_WIDE];
        if (cur_blk_2 < 8'd220) game_over = game_over | board[cur_blk_2 / `BLOCKS_WIDE][cur_blk_2 % `BLOCKS_WIDE];
        if (cur_blk_3 < 8'd220) game_over = game_over | board[cur_blk_3 / `BLOCKS_WIDE][cur_blk_3 % `BLOCKS_WIDE];
        if (cur_blk_4 < 8'd220) game_over = game_over | board[cur_blk_4 / `BLOCKS_WIDE][cur_blk_4 % `BLOCKS_WIDE];
    end
end

// ----------------------------------------------------------------
// Actions
// ----------------------------------------------------------------
// Move the piece down as long as its over the floor and preview doesn't collide. Otherwise lock the piece in place and spawn the next block
task move_down;
    begin
        if (cur_pos_y + cur_height < `BLOCKS_HIGH && !test_intersects) begin
            cur_pos_y <= cur_pos_y + 1;
        end else begin
            // Lock the piece into the board. Blocking read-modify-write on the
            // ROW word so two cells sharing a row both take effect.
            board[cur_blk_1 / `BLOCKS_WIDE] = board[cur_blk_1 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_1 % `BLOCKS_WIDE));
            board[cur_blk_2 / `BLOCKS_WIDE] = board[cur_blk_2 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_2 % `BLOCKS_WIDE));
            board[cur_blk_3 / `BLOCKS_WIDE] = board[cur_blk_3 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_3 % `BLOCKS_WIDE));
            board[cur_blk_4 / `BLOCKS_WIDE] = board[cur_blk_4 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_4 % `BLOCKS_WIDE));
            // spawn next piece
            drop_timer   <= 0;
            cur_piece    <= random_piece;
            cur_pos_x    <= (`BLOCKS_WIDE / 2) - 1;
            cur_pos_y    <= 0;
            cur_rot      <= 0;
            game_clk_rst <= 1;
        end
    end
endtask

// ----------------------------------------------------------------
// Row-complete scan - Can sweeps through the rows per clock
// remove triggers when AND of all 10 cells is 1
// ----------------------------------------------------------------
reg [`BITS_Y_POS-1:0] scan_row, shifting_row;
reg remove_row_en;

always @(posedge clk) begin
    if (mode == `MODE_PLAY) begin
        if (scan_row == `BLOCKS_HIGH - 1) scan_row <= 0;
        else                              scan_row <= scan_row + 1;
    end
end

always @(*) begin
    // A row is full when all ten of its bits are set - one word compare.
    remove_row_en = (board[scan_row] == 10'h3ff);
end

// ----------------------------------------------------------------
// VGA drawing 
// ----------------------------------------------------------------
// 8 bits, matching cur_blk_1..4: the largest valid index is 21*10+9 = 219.
wire [`BITS_BLK_POS-1:0] cur_blk_index =
    ((vga_x - `BOARD_X) / `BLOCK_SIZE) +
    (((vga_y - `BOARD_Y) / `BLOCK_SIZE) * `BLOCKS_WIDE);

always @(*) begin
    if (vga_x >= `BOARD_X && vga_y >= `BOARD_Y &&
        vga_x <= `BOARD_X + `BOARD_WIDTH &&
        vga_y <= `BOARD_Y + `BOARD_HEIGHT) begin

        if (vga_x == `BOARD_X || vga_x == `BOARD_X + `BOARD_WIDTH ||
            vga_y == `BOARD_Y || vga_y == `BOARD_Y + `BOARD_HEIGHT) begin
            rgb = `WHITE;
        end else if (cur_blk_index == cur_blk_1 || cur_blk_index == cur_blk_2 ||
                     cur_blk_index == cur_blk_3 || cur_blk_index == cur_blk_4) begin
            case (cur_piece)
                `I_BLOCK: rgb = `CYAN;
                `O_BLOCK: rgb = `YELLOW;
                `T_BLOCK: rgb = `PURPLE;
                `S_BLOCK: rgb = `GREEN;
                `Z_BLOCK: rgb = `RED;
                `J_BLOCK: rgb = `BLUE;
                `L_BLOCK: rgb = `ORANGE;
                default:  rgb = `GRAY;
            endcase
        end else if (cur_blk_index < 8'd220) begin
            rgb = board[cur_blk_index / `BLOCKS_WIDE]
                      [cur_blk_index % `BLOCKS_WIDE] ? `WHITE : `GRAY;
        end else begin
            rgb = `GRAY;
        end
    end else begin
        rgb = `BLACK;
    end
end

// ----------------------------------------------------------------
// Main game FSM - houskeeping, then it checks the game modes, 
// ----------------------------------------------------------------
always @(posedge clk) begin
    if (drop_timer < `DROP_TIMER_MAX) drop_timer <= drop_timer + 1;
    game_clk_rst <= 0;

    if (game_over) begin
        mode      <= `MODE_IDLE;
        board[cur_blk_1 / `BLOCKS_WIDE] = board[cur_blk_1 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_1 % `BLOCKS_WIDE));
        board[cur_blk_2 / `BLOCKS_WIDE] = board[cur_blk_2 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_2 % `BLOCKS_WIDE));
        board[cur_blk_3 / `BLOCKS_WIDE] = board[cur_blk_3 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_3 % `BLOCKS_WIDE));
        board[cur_blk_4 / `BLOCKS_WIDE] = board[cur_blk_4 / `BLOCKS_WIDE] | (10'd1 << (cur_blk_4 % `BLOCKS_WIDE));
        cur_piece <= `EMPTY_BLOCK;
    end else if (sw_pause_toggle && mode == `MODE_PLAY) begin
        mode     <= `MODE_PAUSE;
        old_mode <= mode;
    end else if (sw_pause_toggle && mode == `MODE_PAUSE) begin
        mode <= old_mode;
    end else if (mode == `MODE_PLAY) begin
        if (game_clk || btn_down_en) begin
            move_down();
        end else if (btn_left_en) begin
            if (cur_pos_x > 0 && !test_intersects)
                cur_pos_x <= cur_pos_x - 1;
        end else if (btn_right_en) begin
            if (cur_pos_x + cur_width < `BLOCKS_WIDE && !test_intersects)
                cur_pos_x <= cur_pos_x + 1;
        end else if (btn_rotate_en) begin
            if (cur_pos_x + t_width  <= `BLOCKS_WIDE &&
                cur_pos_y + t_height <= `BLOCKS_HIGH &&
                !test_intersects)
                cur_rot <= cur_rot + 1;
        end else if (btn_drop_en && drop_timer == `DROP_TIMER_MAX) begin
            mode <= `MODE_DROP;
        end else if (remove_row_en) begin
            mode         <= `MODE_SHIFT;
            shifting_row <= scan_row;
        end
    end else if (mode == `MODE_DROP) begin
        if (game_clk_rst && !sw_pause_toggle) mode <= `MODE_PLAY;
        else                                  move_down();
    end else if (mode == `MODE_SHIFT) begin
        if (shifting_row == 0) begin
            // Top row cleared in one word.
            board[0] = 10'd0;
            mode <= `MODE_PLAY;
        end else begin
            // Collapse the stack DOWNWARD: row n takes the old row n-1.
            // Exactly one row word is written per clock, and it reads a
            // different row, so there is no ordering hazard within a pass.
            board[shifting_row] = board[shifting_row - 1];
            shifting_row <= shifting_row - 1;
        end
    end
end

// ----------------------------------------------------------------
// Initial state 
// ----------------------------------------------------------------
initial begin
    drop_timer   = 0;
    random_piece = 1;
    scan_row     = 0;
    shifting_row = 0;
    mode         = `MODE_PLAY;
    old_mode     = `MODE_PLAY;
    cur_piece    = `I_BLOCK;
    cur_pos_x    = (`BLOCKS_WIDE / 2) - 1;
    cur_pos_y    = 0;
    cur_rot      = 0;
    game_clk_rst = 1'b1;
    btn_drop_p = 0; btn_rotate_p = 0; btn_left_p = 0;
    btn_right_p = 0; btn_down_p = 0; sw_pause_p = 0;
    for (i = 0; i < `BLOCKS_HIGH; i = i + 1)
        board[i] = 0;
end

endmodule

// ----------------------------------------------------------------
// VGA sync generator
// ----------------------------------------------------------------
module hvsync_generator (
    input  wire       clk,
    input  wire       reset,
    output reg        hsync,
    output reg        vsync,
    output wire       display_on,
    output reg  [9:0] hpos,
    output reg  [9:0] vpos
);
    localparam H_VISIBLE = 640;
    localparam H_FRONT   = 16;
    localparam H_SYNC    = 96;
    localparam H_BACK    = 48;

    localparam V_VISIBLE = 480;
    localparam V_FRONT   = 10;
    localparam V_SYNC    = 2;
    localparam V_BACK    = 33;

    localparam H_SYNC_START = H_VISIBLE + H_FRONT;
    localparam H_SYNC_END   = H_SYNC_START + H_SYNC - 1;
    localparam H_LAST       = H_VISIBLE + H_FRONT + H_SYNC + H_BACK - 1;

    localparam V_SYNC_START = V_VISIBLE + V_FRONT;
    localparam V_SYNC_END   = V_SYNC_START + V_SYNC - 1;
    localparam V_LAST       = V_VISIBLE + V_FRONT + V_SYNC + V_BACK - 1;

    wire line_end  = (hpos == H_LAST);
    wire frame_end = (vpos == V_LAST);

    always @(posedge clk) begin
        if (reset || line_end) hpos <= 10'd0;
        else                   hpos <= hpos + 10'd1;
    end

    always @(posedge clk) begin
        if (reset)         vpos <= 10'd0;
        else if (line_end) vpos <= frame_end ? 10'd0 : vpos + 10'd1;
    end

    always @(posedge clk) begin
        if (reset) begin
            hsync <= 1'b1;
            vsync <= 1'b1;
        end else begin
            hsync <= ~(hpos >= H_SYNC_START && hpos <= H_SYNC_END);
            vsync <= ~(vpos >= V_SYNC_START && vpos <= V_SYNC_END);
        end
    end

    assign display_on = (hpos < H_VISIBLE) && (vpos < V_VISIBLE);
endmodule

// ----------------------------------------------------------------
// Game tick generator: ~1 tick per second
// ----------------------------------------------------------------
module game_clock(
    input  wire clk,
    input  wire rst,
    input  wire pause,
    output reg  game_clk
);
    reg [24:0] counter;

    initial begin
        counter  = 0;
        game_clk = 0;
    end

    always @(posedge clk) begin
        if (rst) begin
            counter  <= 0;
            game_clk <= 0;
        end else if (pause) begin
            game_clk <= 0;
        end else if (counter >= 25'd25174999)    begin
            counter  <= 0;
            game_clk <= 1;
        end else begin
            counter  <= counter + 1'b1;
            game_clk <= 0;
        end
    end
endmodule

// ----------------------------------------------------------------
// Piece geometry (offsets are flat board-index offsets)
// ----------------------------------------------------------------
module calc_cur_blk(
    input  wire [2:0] piece,
    input  wire [1:0] rot,
    output reg  [7:0] off_1,
    output reg  [7:0] off_2,
    output reg  [7:0] off_3,
    output reg  [7:0] off_4,
    output reg  [2:0] width,
    output reg  [2:0] height
);
    always @(*) begin
        // Defaults cover EMPTY_BLOCK and any unmatched case
        off_1 = 8'hff; off_2 = 8'hff; off_3 = 8'hff; off_4 = 8'hff;
        width = 0;     height = 0;

        case (piece)
            `I_BLOCK: begin
                if (rot[0] == 0) begin
                    off_1=0; off_2=10; off_3=20; off_4=30; width=1; height=4;
                end else begin
                    off_1=0; off_2=1;  off_3=2;  off_4=3;  width=4; height=1;
                end
            end

            `O_BLOCK: begin
                off_1=0; off_2=1; off_3=10; off_4=11; width=2; height=2;
            end

            `T_BLOCK: begin
                case (rot)
                    0: begin off_1=1; off_2=10; off_3=11; off_4=12; width=3; height=2; end
                    1: begin off_1=0; off_2=10; off_3=20; off_4=11; width=2; height=3; end
                    2: begin off_1=0; off_2=1;  off_3=2;  off_4=11; width=3; height=2; end
                    3: begin off_1=1; off_2=11; off_3=21; off_4=10; width=2; height=3; end
                endcase
            end

            `S_BLOCK: begin
                if (rot[0] == 0) begin
                    off_1=1; off_2=2;  off_3=10; off_4=11; width=3; height=2;
                end else begin
                    off_1=0; off_2=10; off_3=11; off_4=21; width=2; height=3;
                end
            end

            `Z_BLOCK: begin
                if (rot[0] == 0) begin
                    off_1=0; off_2=1;  off_3=11; off_4=12; width=3; height=2;
                end else begin
                    off_1=1; off_2=10; off_3=20; off_4=11; width=2; height=3;
                end
            end

            `J_BLOCK: begin
                case (rot)
                    0: begin off_1=1; off_2=11; off_3=21; off_4=20; width=2; height=3; end
                    1: begin off_1=0; off_2=10; off_3=11; off_4=12; width=3; height=2; end
                    2: begin off_1=0; off_2=10; off_3=20; off_4=1;  width=2; height=3; end
                    3: begin off_1=0; off_2=1;  off_3=2;  off_4=12; width=3; height=2; end
                endcase
            end

            `L_BLOCK: begin
                case (rot)
                    0: begin off_1=0;  off_2=10; off_3=20; off_4=21; width=2; height=3; end
                    1: begin off_1=10; off_2=0;  off_3=1;  off_4=2;  width=3; height=2; end
                    2: begin off_1=1;  off_2=11; off_3=21; off_4=0;  width=2; height=3; end
                    3: begin off_1=10; off_2=11; off_3=12; off_4=2;  width=3; height=2; end
                endcase
            end
        endcase
    end
endmodule
