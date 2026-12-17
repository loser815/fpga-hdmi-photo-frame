//=============================================================================
//  scaler_2line.v  --  arbitrary-resolution BMP -> 640x480 bilinear scaler
//
//  Input : source pixel stream (24-bit RGB, row major), source width/height
//  Output: 640x480 pixel stream, one pixel per two clocks
//
//  Method:
//    step_x = (s_w << 16) / 640      (16.16 fixed point)
//    step_y = (s_h << 16) / 480
//    for each output pixel (ox,oy):
//        u = ox*step_x ; x0 = u[31:16] ; fx = u[15:0]
//        v = oy*step_y ; y0 = v[31:16] ; fy = v[15:0]
//        out = bilinear( p[y0][x0], p[y0][x0+1], p[y0+1][x0], p[y0+1][x0+1] )
//
//  Two line buffers (ping-pong) hold the two source rows needed by y0/y0+1.
//  After source row r is complete, all output rows whose floor(oy*step_y)==r-1
//  are emitted - no full-frame buffer required.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module scaler_2line #(
    parameter integer MAXW = 2048,
    parameter integer OW   = 640,
    parameter integer OH   = 480
)(
    input  wire        clk,
    input  wire        rst,
    // source stream
    input  wire        s_sync,       // pulse before first pixel of a frame
    input  wire        s_valid,
    input  wire [23:0] s_data,
    input  wire [15:0] s_w,
    input  wire [15:0] s_h,
    // output stream
    output reg         o_valid,
    output reg  [23:0] o_data,
    output reg         o_done        // pulse after last output pixel
);

    //------------------------------------------------------------------
    // line buffers (ping-pong), 24-bit pixels
    //------------------------------------------------------------------
    reg [23:0] lb0 [0:MAXW-1];
    reg [23:0] lb1 [0:MAXW-1];

    //------------------------------------------------------------------
    // 16.16 step registers
    //------------------------------------------------------------------
    reg [31:0] step_x, step_y;

    //------------------------------------------------------------------
    // divider: (v << 16) / d, iterative, 20 bits
    //------------------------------------------------------------------
    reg  [35:0] dv_rem;
    reg  [31:0] dv_quo;
    reg  [5:0]  dv_cnt;
    reg  [1:0]  dv_sel;          // 0 idle, 1 x, 2 y
    reg  [31:0] div_result;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            dv_rem  <= 36'd0;
            dv_quo  <= 32'd0;
            dv_cnt  <= 6'd0;
            dv_sel  <= 2'd0;
            step_x  <= 32'd65536;      // 1.0 default
            step_y  <= 32'd65536;
        end else if (dv_sel == 2'd0) begin
            step_x <= 32'd65536;
            step_y <= 32'd65536;
        end
    end

    //------------------------------------------------------------------
    // source row tracking
    //------------------------------------------------------------------
    reg [15:0] sx;               // write column
    reg [15:0] srow;             // completed source rows
    reg [15:0] oy;               // next output row to emit

    wire        row_done = s_valid && (sx + 16'd1 >= s_w);
    wire [15:0] wr_row   = srow[0];
    wire [15:0] rd_prev  = ~srow[0];     // the row buffered just before

    always @(posedge clk) begin
        if (s_valid) begin
            if (srow[0] == 1'b0) lb0[sx] <= s_data;
            else                 lb1[sx] <= s_data;
        end
    end

    //------------------------------------------------------------------
    // output generation
    //------------------------------------------------------------------
    localparam [2:0] O_IDLE = 3'd0, O_RA = 3'd1, O_RB = 3'd2, O_CALC = 3'd3, O_NEXT = 3'd4;

    reg [2:0]  os;
    reg [15:0] ox;
    reg [15:0] x0, x1;
    reg [15:0] fx, fy;
    reg [23:0] pa, pb;           // upper-left, lower-left (first read)
    reg [23:0] pc, pd;           // upper-right, lower-right (second read)

    wire [31:0] u = ox * step_x;
    wire [31:0] v = oy * step_y;

    wire [7:0] p00 = pa[23:16], p10 = pc[23:16], p01 = pb[23:16], p11 = pd[23:16];
    wire [7:0] q00 = pa[15:8],  q10 = pc[15:8],  q01 = pb[15:8],  q11 = pd[15:8];
    wire [7:0] r00 = pa[7:0],   r10 = pc[7:0],   r01 = pb[7:0],   r11 = pd[7:0];

    wire [7:0] out_r, out_g, out_b;
    wire       bl_r_valid, bl_g_valid, bl_b_valid;

    bilinear_core u_bl_r (.clk(clk), .rst(rst), .ce(os == O_CALC),
                          .fx(fx), .fy(fy),
                          .p00(p00), .p10(p10), .p01(p01), .p11(p11),
                          .dout(out_r), .dvalid(bl_r_valid));
    bilinear_core u_bl_g (.clk(clk), .rst(rst), .ce(os == O_CALC),
                          .fx(fx), .fy(fy),
                          .p00(q00), .p10(q10), .p01(q01), .p11(q11),
                          .dout(out_g), .dvalid(bl_g_valid));
    bilinear_core u_bl_b (.clk(clk), .rst(rst), .ce(os == O_CALC),
                          .fx(fx), .fy(fy),
                          .p00(r00), .p10(r10), .p01(r01), .p11(r11),
                          .dout(out_b), .dvalid(bl_b_valid));

    // which buffers hold row y0 and y0+1
    wire [15:0] y0 = v[31:16];
    wire        y0_par = y0[0];

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            os <= O_IDLE; ox <= 16'd0; oy <= 16'd0; sx <= 16'd0; srow <= 16'd0;
            o_valid <= 1'b0; o_data <= 24'd0; o_done <= 1'b0;
            x0 <= 16'd0; x1 <= 16'd0; fx <= 16'd0; fy <= 16'd0;
            pa <= 24'd0; pb <= 24'd0; pc <= 24'd0; pd <= 24'd0;
        end else begin
            o_valid <= 1'b0;
            o_done  <= 1'b0;

            // ---- source write side ----
            if (s_valid) begin
                if (row_done) begin
                    sx   <= 16'd0;
                    srow <= srow + 16'd1;
                end else begin
                    sx <= sx + 16'd1;
                end
            end

            // ---- output side ----
            case (os)
            O_IDLE: begin
                if ((srow >= 16'd2) && (oy < OH) && (y0 + 16'd1 < srow)) begin
                    ox <= 16'd0;
                    os <= O_RA;
                end
            end

            O_RA: begin
                x0 <= u[31:16];
                x1 <= u[31:16] + 16'd1;
                fx <= u[15:0];
                fy <= v[15:0];
                if (y0_par == 1'b0) begin
                    pa <= lb0[u[31:16]];
                    pb <= lb1[u[31:16]];
                end else begin
                    pa <= lb1[u[31:16]];
                    pb <= lb0[u[31:16]];
                end
                os <= O_RB;
            end

            O_RB: begin
                if (y0_par == 1'b0) begin
                    pc <= lb0[x1];
                    pd <= lb1[x1];
                end else begin
                    pc <= lb1[x1];
                    pd <= lb0[x1];
                end
                os <= O_CALC;
            end

            O_CALC: begin
                // bilinear_core needs fx/fy valid here; they were latched in O_RA
                o_data  <= {out_r, out_g, out_b};
                o_valid <= 1'b1;
                if (ox + 16'd1 >= OW) begin
                    ox <= 16'd0;
                    oy <= oy + 16'd1;
                    if (oy + 16'd1 >= OH) o_done <= 1'b1;
                    os <= O_IDLE;
                end else begin
                    ox <= ox + 16'd1;
                    os <= O_RA;
                end
            end

            default: os <= O_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
