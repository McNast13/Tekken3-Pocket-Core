// GPL-2.0-or-later. Tekken 3 frame-rate counter, drawn over the game's picture (menu setting "FPS counter").
// Counts game frames: the MIPS leaving Tekken 3's vsync wait loop (PC 0x801BBC78, the same event the on-Pocket probes and
// tests/icache count), over every 60 video frames, so it reads 60 at full arcade speed and 30 when every game frame takes two
// refreshes. Scenes that wait elsewhere (logos, some menus) read lower; fights and attract use this loop.
// Two decimal digits (3x5 font, each font pixel SCALE_X pixels wide and SCALE_Y lines of the field high), white on a
// black box in the top-left corner (kept small: the chip is ~95% full). The overlay only changes rgb; timing signals pass through untouched.
`default_nettype none
module t3_fps_overlay #(
    parameter [31:0] FRAME_PC = 32'h801BBC78,
    parameter integer SCALE_X = 4,
    parameter integer SCALE_Y = 4                // powers of two: the font lookup divides by them
) (
    input  wire        clk1x,
    input  wire [31:0] pc,          // live MIPS PC (clk1x domain)
    input  wire        clk_vid,
    input  wire        enable,      // clk_vid domain (menu setting)
    input  wire        ce, hs, vs, hbl, vbl,
    input  wire [23:0] rgb_in,
    output wire [23:0] rgb_out
);
    // ---------------- count (clk1x) ----------------
    reg pc_hit_d = 1'b0;
    reg [2:0] vs_s = 3'b000;                     // video vsync into clk1x (pulse is many lines long)
    reg [5:0] vcount = 6'd0;                     // video frames in the window, 0..59
    reg [3:0] c_tens = 4'd0, c_ones = 4'd0;      // game frames in the window, BCD
    reg [7:0] shown = 8'd0;                      // last window's result, BCD
    wire pc_hit = pc == FRAME_PC;
    wire frame_tick = pc_hit && !pc_hit_d;       // one game frame
    wire win_end = vs_s[1] && !vs_s[2] && vcount == 6'd59;
    always @(posedge clk1x) begin
        pc_hit_d <= pc_hit;
        vs_s <= {vs_s[1:0], vs};
        if (vs_s[1] && !vs_s[2]) vcount <= win_end ? 6'd0 : vcount + 1'b1;
        if (win_end) begin
            shown <= {c_tens, c_ones};
            c_tens <= 4'd0; c_ones <= {3'd0, frame_tick};          // a frame on the boundary clock counts in the new window
        end else if (frame_tick && !(c_tens == 4'd9 && c_ones == 4'd9)) begin
            if (c_ones == 4'd9) begin c_ones <= 4'd0; c_tens <= c_tens + 1'b1; end
            else c_ones <= c_ones + 1'b1;
        end
    end

    // ---------------- draw (clk_vid) ----------------
    reg [7:0] shown_v1 = 8'd0, shown_v = 8'd0;   // changes once a second; two flops are enough for a display value
    always @(posedge clk_vid) begin shown_v1 <= shown; shown_v <= shown_v1; end

    // position fixed at the top-left, so only small saturating counters are needed (no line-width measurement)
    reg [5:0] x = 6'd63, y = 6'd63;               // pixel in the line / line in the field, both stop at 63
    reg hbl_d = 1'b1;
    always @(posedge clk_vid) begin
        if (ce) begin
            hbl_d <= hbl;
            if (hbl) x <= 6'd0; else if (x != 6'd63) x <= x + 1'b1;
            if (vbl) y <= 6'd0; else if (hbl && !hbl_d && y != 6'd63) y <= y + 1'b1;
        end
    end

    localparam integer DW = 3 * SCALE_X;          // digit width
    localparam integer GAP = SCALE_X;
    localparam integer BOX_W = 2 * DW + GAP + 2 * SCALE_X;
    localparam integer BOX_H = 5 * SCALE_Y + 2 * SCALE_Y;
    localparam integer MARGIN = 8;                // MARGIN + BOX_W/H must stay below 63
    wire [5:0] rx = x - MARGIN;                   // x inside the box
    wire [5:0] ry = y - MARGIN;                   // y inside the box
    wire in_box = enable && !hbl && !vbl && x >= MARGIN && rx < BOX_W && y >= MARGIN && ry < BOX_H;
    // digit area: one font pixel of border all round
    wire [5:0] dx = rx - SCALE_X;
    wire [5:0] dy = ry - SCALE_Y;
    wire in_digits = rx >= SCALE_X && dx < (2 * DW + GAP) && ry >= SCALE_Y && dy < 5 * SCALE_Y;
    wire second = dx >= DW + GAP;
    wire [5:0] gx = second ? dx - (DW + GAP) : dx;
    wire in_glyph = second || dx < DW;
    wire [1:0] fx = gx / SCALE_X;                 // 0..2
    wire [2:0] fy = dy / SCALE_Y;                 // 0..4
    wire [3:0] digit = second ? shown_v[3:0] : shown_v[7:4];
    reg [14:0] glyph;                             // rows top..bottom, 3 bits each, MSB = left
    always @* begin
        case (digit)
            4'd0: glyph = 15'b111_101_101_101_111;
            4'd1: glyph = 15'b010_110_010_010_111;
            4'd2: glyph = 15'b111_001_111_100_111;
            4'd3: glyph = 15'b111_001_111_001_111;
            4'd4: glyph = 15'b101_101_111_001_001;
            4'd5: glyph = 15'b111_100_111_001_111;
            4'd6: glyph = 15'b111_100_111_101_111;
            4'd7: glyph = 15'b111_001_010_010_010;
            4'd8: glyph = 15'b111_101_111_101_111;
            4'd9: glyph = 15'b111_101_111_001_111;
            default: glyph = 15'd0;
        endcase
    end
    wire lit = in_digits && in_glyph && fx < 2'd3 && glyph[14 - (fy * 3 + fx)];
    assign rgb_out = !in_box ? rgb_in : lit ? 24'hFFFFFF : 24'h000000;   // white digits on black
endmodule
`default_nettype wire
