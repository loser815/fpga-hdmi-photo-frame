//=============================================================================
//  bilinear_core.v  --  single-channel bilinear interpolation core
//
//  Weights (16.16 fixed point):
//      w00 = (1-fx)*(1-fy)   w10 = fx*(1-fy)
//      w01 = (1-fx)*fy       w11 = fx*fy
//  Output:
//      out = (p00*w00 + p10*w10 + p01*w01 + p11*w11) >> 32
//
//  (1-fx) needs 17 bits (65536 = 1.0), so the 16.16 weights are kept in
//  33 bits: 17x17 product, maximum 65536*65536 = 2^32.
//  fx/fy are 16-bit fractions (0..65535 = 0.0 .. 0.99998).
//
//  3-stage pipeline, one pixel per ce strobe.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module bilinear_core (
    input  wire        clk,
    input  wire        rst,
    input  wire        ce,          // advance one pixel
    input  wire [15:0] fx,          // horizontal fraction
    input  wire [15:0] fy,          // vertical fraction
    input  wire [7:0]  p00, p10,    // upper row: left, right
    input  wire [7:0]  p01, p11,    // lower row: left, right
    output reg  [7:0]  dout,
    output reg         dvalid
);

    // ---------------- stage 1 : weights ----------------
    reg [32:0] w00, w10, w01, w11;
    reg        v1;

    wire [16:0] nx = 17'd65536 - {1'b0, fx};
    wire [16:0] ny = 17'd65536 - {1'b0, fy};

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            w00 <= 33'd0; w10 <= 33'd0; w01 <= 33'd0; w11 <= 33'd0; v1 <= 1'b0;
        end else if (ce) begin
            w00 <= nx * ny;
            w10 <= {1'b0, fx} * ny;
            w01 <= nx * {1'b0, fy};
            w11 <= {1'b0, fx} * {1'b0, fy};
            v1  <= 1'b1;
        end else begin
            v1  <= 1'b0;
        end
    end

    // ---------------- stage 2 : weighted pixels ----------------
    reg [31:0] a00, a10, a01, a11;
    reg        v2;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            a00 <= 32'd0; a10 <= 32'd0; a01 <= 32'd0; a11 <= 32'd0; v2 <= 1'b0;
        end else if (ce) begin
            // wxx[32:16] is the 16.16 weight (0..65536)
            a00 <= p00 * w00[32:16];
            a10 <= p10 * w10[32:16];
            a01 <= p01 * w01[32:16];
            a11 <= p11 * w11[32:16];
            v2  <= v1;
        end else begin
            v2  <= 1'b0;
        end
    end

    // ---------------- stage 3 : sum + shift + clamp ----------------
    wire [33:0] sum = a00 + a10 + a01 + a11;
    wire [17:0] sh  = sum[33:16];

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            dout   <= 8'd0;
            dvalid <= 1'b0;
        end else if (ce) begin
            dout   <= (sh > 18'd255) ? 8'd255 : sh[7:0];
            dvalid <= v2;
        end else begin
            dvalid <= 1'b0;
        end
    end

endmodule

`default_nettype wire
