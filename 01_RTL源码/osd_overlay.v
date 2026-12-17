//=============================================================================
//  osd_overlay.v -- small 2-line status overlay on the 640x480 video stream
//
//    line 1 : "<idx>/<total>"
//    line 2 : "<w>x<h>"      (leading zeros blanked)
//
//  8x8 font drawn at 2x (16x16 per character) in the top-left corner,
//  white text on a black box.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module osd_overlay (
    input  wire        clk,
    input  wire        rst,
    input  wire        de,
    input  wire        hs,
    input  wire        vs,
    input  wire [15:0] img_w,
    input  wire [15:0] img_h,
    input  wire [2:0]  img_idx,
    input  wire [3:0]  img_total,
    output wire        osd_on,
    output wire [23:0] osd_rgb
);

    localparam integer X0    = 16;
    localparam integer Y0    = 16;
    localparam integer CW    = 16;        // character cell (8x8 font at 2x)
    localparam integer L1_Y  = 24;        // second line offset inside the box
    localparam integer BOX_W = 9 * CW;    // 144
    localparam integer BOX_H = 40;

    //------------------------------------------------------------------
    // pixel coordinates (hs/vs/de are already aligned with the video data)
    //------------------------------------------------------------------
    reg [9:0] x, y;
    reg       de_d, vs_d;
    wire      de_fall = de_d & ~de;
    wire      vs_fall = vs_d & ~vs;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            x <= 10'd0; y <= 10'd0; de_d <= 1'b0; vs_d <= 1'b0;
        end else begin
            de_d <= de;
            vs_d <= vs;
            if (!de)          x <= 10'd0;
            else if (x < 639) x <= x + 10'd1;
            if (vs_fall)      y <= 10'd0;
            else if (de_fall) y <= y + 10'd1;
        end
    end

    //------------------------------------------------------------------
    // decimal digits (constant divisions are folded by synthesis)
    //------------------------------------------------------------------
    wire [3:0] w3 = img_w / 1000;
    wire [3:0] w2 = (img_w / 100) % 10;
    wire [3:0] w1 = (img_w / 10) % 10;
    wire [3:0] w0 = img_w % 10;
    wire [3:0] h3 = img_h / 1000;
    wire [3:0] h2 = (img_h / 100) % 10;
    wire [3:0] h1 = (img_h / 10) % 10;
    wire [3:0] h0 = img_h % 10;

    wire wb3 = (w3 == 4'd0);
    wire wb2 = wb3 && (w2 == 4'd0);
    wire wb1 = wb2 && (w1 == 4'd0);
    wire hb3 = (h3 == 4'd0);
    wire hb2 = hb3 && (h2 == 4'd0);
    wire hb1 = hb2 && (h1 == 4'd0);

    wire [3:0] idx1  = {1'b0, img_idx} + 4'd1;
    wire [3:0] total = (img_total == 4'd0) ? 4'd0 : img_total;

    //------------------------------------------------------------------
    // character cell lookup
    //------------------------------------------------------------------
    wire        in_box = de && (x >= X0) && (x < X0 + BOX_W) &&
                             (y >= Y0) && (y < Y0 + BOX_H);
    wire [9:0]  lx     = x - X0;
    wire [9:0]  ly     = y - Y0;
    wire        line2  = (ly >= L1_Y);
    wire [9:0]  lyy    = line2 ? (ly - L1_Y) : ly;
    wire        in_gap = (ly >= 10'd16) && (ly < L1_Y);
    wire [3:0]  col    = lx[7:4];

    reg [3:0] ch;
    always @(*) begin
        if (!line2) begin
            case (col)
                4'd0:    ch = idx1;
                4'd1:    ch = 4'd11;          // '/'
                4'd2:    ch = total;
                default: ch = 4'd12;          // blank
            endcase
        end else begin
            case (col)
                4'd0:    ch = wb3 ? 4'd12 : w3;
                4'd1:    ch = wb2 ? 4'd12 : w2;
                4'd2:    ch = wb1 ? 4'd12 : w1;
                4'd3:    ch = w0;
                4'd4:    ch = 4'd10;          // 'x'
                4'd5:    ch = hb3 ? 4'd12 : h3;
                4'd6:    ch = hb2 ? 4'd12 : h2;
                4'd7:    ch = hb1 ? 4'd12 : h1;
                4'd8:    ch = h0;
                default: ch = 4'd12;
            endcase
        end
    end

    //------------------------------------------------------------------
    // 8x8 font: 0..9 digits, 10 'x', 11 '/', 12 blank
    //------------------------------------------------------------------
    function [7:0] glyph;
        input [3:0] c;
        input [2:0] r;
        reg [63:0] g;
        begin
            case (c)
                4'd0:  g = {8'h3C,8'h66,8'h6E,8'h76,8'h66,8'h66,8'h3C,8'h00};
                4'd1:  g = {8'h18,8'h38,8'h18,8'h18,8'h18,8'h18,8'h7E,8'h00};
                4'd2:  g = {8'h3C,8'h66,8'h06,8'h0C,8'h30,8'h60,8'h7E,8'h00};
                4'd3:  g = {8'h3C,8'h66,8'h06,8'h1C,8'h06,8'h66,8'h3C,8'h00};
                4'd4:  g = {8'h0C,8'h1C,8'h3C,8'h6C,8'h7E,8'h0C,8'h0C,8'h00};
                4'd5:  g = {8'h7E,8'h60,8'h7C,8'h06,8'h06,8'h66,8'h3C,8'h00};
                4'd6:  g = {8'h3C,8'h66,8'h60,8'h7C,8'h66,8'h66,8'h3C,8'h00};
                4'd7:  g = {8'h7E,8'h06,8'h0C,8'h18,8'h18,8'h30,8'h30,8'h00};
                4'd8:  g = {8'h3C,8'h66,8'h66,8'h3C,8'h66,8'h66,8'h3C,8'h00};
                4'd9:  g = {8'h3C,8'h66,8'h66,8'h3E,8'h06,8'h66,8'h3C,8'h00};
                4'd10: g = {8'h00,8'h00,8'h66,8'h3C,8'h18,8'h3C,8'h66,8'h00};
                4'd11: g = {8'h00,8'h06,8'h0C,8'h18,8'h30,8'h60,8'h00,8'h00};
                default: g = 64'h0;
            endcase
            glyph = g[(7 - r) * 8 +: 8];
        end
    endfunction

    wire [2:0] frow = lyy[3:1];
    wire [2:0] fcol = lx[3:1];
    wire [7:0] bits = glyph(ch, frow);
    wire       pix  = in_box && !in_gap && bits[7 - fcol];

    assign osd_on  = in_box;
    assign osd_rgb = pix ? 24'hFFFFFF : 24'h000000;

endmodule

`default_nettype wire
