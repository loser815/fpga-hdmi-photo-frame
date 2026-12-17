//=============================================================================
//  scaler_2line_v2.v  --  arbitrary resolution -> 640x480 bilinear scaler
//
//  Frame protocol (sd_card_clk domain):
//    s_sync   1-clock pulse at the start of a new source frame (load_start)
//    s_valid  1-clock pulse per source pixel, s_data = {R,G,B}
//
//  s_sync comes before the BMP header is parsed, so the divider is started by
//  the first s_valid of the frame, when s_w / s_h are already valid:
//      step_x = (s_w << 16) / OW ,  step_y = (s_h << 16) / OH   (16.16)
//
//  Two line buffers keep the last two source rows (lb0 = even rows,
//  lb1 = odd rows).  The buffers use the canonical simple-dual-port template
//  (one write port and one registered read port per array) so the synthesizer
//  maps them to block RAM instead of registers.
//
//  Output pipeline (7 clocks per pixel):
//    S_A  issue read x0
//    S_B  latch x0 neighbours, issue read x1
//    S_C  latch x1 neighbours
//    S_W1 bilinear stage 1 (weights)
//    S_W2 bilinear stage 2 (products)
//    S_W3 bilinear stage 3 (sum)
//    S_OUT emit pixel
//
//  The right and bottom edges are clamped to the last valid column / row.
//  Output: 640x480 stream, o_valid = 1 clock.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module scaler_2line_v2 #(
    parameter integer MAXW = 2048,
    parameter integer OW   = 640,
    parameter integer OH   = 480
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        s_sync,
    input  wire        s_valid,
    input  wire [23:0] s_data,
    input  wire [15:0] s_w,
    input  wire [15:0] s_h,
    output reg         o_valid,
    output reg  [23:0] o_data,
    output reg         o_done
);

    //------------------------------------------------------------------
    // line buffers (inferred block RAM, simple dual port)
    //------------------------------------------------------------------
    reg [23:0] lb0 [0:MAXW-1];  /* fehdl force_ram=1, ram_style="bram" */
    reg [23:0] lb1 [0:MAXW-1];  /* fehdl force_ram=1, ram_style="bram" */

    reg [15:0] sx, srow;
    wire       row_done = s_valid && ((sx + 16'd1) >= s_w);

    always @(posedge clk) begin
        if (s_valid && (srow[0] == 1'b0)) lb0[sx[10:0]] <= s_data;
    end

    always @(posedge clk) begin
        if (s_valid && (srow[0] == 1'b1)) lb1[sx[10:0]] <= s_data;
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            sx   <= 16'd0;
            srow <= 16'd0;
        end else if (s_sync) begin
            sx   <= 16'd0;
            srow <= 16'd0;
        end else if (s_valid) begin
            if (row_done) begin
                sx   <= 16'd0;
                srow <= srow + 16'd1;
            end else begin
                sx <= sx + 16'd1;
            end
        end
    end

    //------------------------------------------------------------------
    // divider: quotient = (dim << 16) / (OW or OH), 32 restoring steps
    //------------------------------------------------------------------
    reg  [31:0] dv_num;
    reg  [32:0] dv_rem;
    reg  [31:0] dv_quo;
    reg  [31:0] dv_den;
    reg  [5:0]  dv_cnt;
    reg  [1:0]  dv_phase;        // 0 idle, 1 x, 2 y, 3 done
    reg  [31:0] step_x, step_y;

    wire [32:0] dv_rem_sh = {dv_rem[31:0], dv_num[31]};
    wire        dv_qbit   = (dv_rem_sh >= {1'b0, dv_den});
    wire [31:0] dv_quo_n  = {dv_quo[30:0], dv_qbit};
    wire [32:0] dv_rem_n  = dv_qbit ? (dv_rem_sh - {1'b0, dv_den}) : dv_rem_sh;

    reg         frm_arm;         // waiting for the first pixel of the frame
    reg  [15:0] sw_lat, sh_lat;
    reg  [15:0] sw_m1;          // sw_lat - 1, precomputed to shorten the clamp path
    wire        frm_kick = frm_arm && s_valid;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            dv_num   <= 32'd0;
            dv_rem   <= 33'd0;
            dv_quo   <= 32'd0;
            dv_den   <= OW;
            dv_cnt   <= 6'd0;
            dv_phase <= 2'd0;
            step_x   <= 32'd65536;
            step_y   <= 32'd65536;
            frm_arm  <= 1'b0;
            sw_lat   <= 16'd0;
            sh_lat   <= 16'd0;
            sw_m1    <= 16'd0;
        end else if (s_sync) begin
            dv_phase <= 2'd0;
            dv_cnt   <= 6'd0;
            dv_num   <= 32'd0;
            dv_rem   <= 33'd0;
            dv_quo   <= 32'd0;
            frm_arm  <= 1'b1;
        end else begin
            if (frm_kick) begin
                frm_arm <= 1'b0;
                sw_lat  <= s_w;
                sh_lat  <= s_h;
                sw_m1   <= s_w - 16'd1;
            end

            case (dv_phase)
            2'd0: begin
                if (frm_kick) begin
                    dv_num   <= {16'd0, s_w} << 16;
                    dv_rem   <= 33'd0;
                    dv_quo   <= 32'd0;
                    dv_den   <= OW;
                    dv_cnt   <= 6'd0;
                    dv_phase <= 2'd1;
                end
            end
            2'd1, 2'd2: begin
                dv_quo <= dv_quo_n;
                dv_rem <= dv_rem_n;
                dv_num <= {dv_num[30:0], 1'b0};
                if (dv_cnt == 6'd31) begin
                    dv_cnt <= 6'd0;
                    if (dv_phase == 2'd1) begin
                        step_x   <= dv_quo_n;
                        dv_num   <= {16'd0, s_h} << 16;
                        dv_rem   <= 33'd0;
                        dv_quo   <= 32'd0;
                        dv_den   <= OH;
                        dv_phase <= 2'd2;
                    end else begin
                        step_y   <= dv_quo_n;
                        dv_phase <= 2'd3;
                    end
                end else begin
                    dv_cnt <= dv_cnt + 6'd1;
                end
            end
            2'd3: dv_phase <= 2'd3;   // done: hold until the next s_sync
            default: dv_phase <= 2'd0;
            endcase
        end
    end

    //------------------------------------------------------------------
    // output geometry (running accumulators instead of multipliers so the
    // 100 MHz path has no 16x32 multiply in it)
    //------------------------------------------------------------------
    reg  [15:0] ox, oy;
    reg  [31:0] u_acc, v_acc;

    wire [31:0] u  = u_acc;
    wire [31:0] v  = v_acc;
    wire [15:0] y0 = v_acc[31:16];

    wire        ycl_c = ((y0 + 16'd1) >= sh_lat);
    wire [15:0] y1    = ycl_c ? y0 : (y0 + 16'd1);

    wire [15:0] xr    = u[31:16];
    wire [15:0] x0c   = (xr >= sw_lat) ? sw_m1 : xr;
    wire        xcl_c = ((x0c + 16'd1) >= sw_lat);
    wire [15:0] x1c   = xcl_c ? x0c : (x0c + 16'd1);
    wire [15:0] fxc   = xcl_c ? 16'd0 : u[15:0];
    wire [15:0] fyc   = ycl_c ? 16'd0 : v[15:0];

    //------------------------------------------------------------------
    // output pipeline
    //------------------------------------------------------------------
    localparam [2:0] S_IDLE = 3'd0, S_A = 3'd1, S_B = 3'd2, S_C = 3'd3,
                     S_W1   = 3'd4, S_W2 = 3'd5, S_W3 = 3'd6, S_OUT = 3'd7;

    reg [2:0]  os;
    reg [15:0] x0, x1;
    reg [15:0] fx, fy;
    reg        par, ycl;
    reg [23:0] pa, pb, pc, pd;

    // line buffer read port (registered output, one read per array per clock)
    reg  [15:0] rd_addr;
    reg         rd_en;
    reg  [23:0] rd0, rd1;

    always @(*) begin
        if (os == S_B) rd_addr = x1;
        else           rd_addr = x0c;
    end

    always @(*) begin
        rd_en = (os == S_A) || (os == S_B);
    end

    always @(posedge clk) begin
        if (rd_en) begin
            rd0 <= lb0[rd_addr[10:0]];
            rd1 <= lb1[rd_addr[10:0]];
        end
    end

    // upper/lower row select + bottom edge clamp
    wire [23:0] UL = par ? pb : pa;
    wire [23:0] UR = par ? pd : pc;
    wire [23:0] LL = ycl ? UL : (par ? pa : pb);
    wire [23:0] LR = ycl ? UR : (par ? pc : pd);

    wire [7:0] out_r, out_g, out_b;
    wire       vr, vg, vb;

    bilinear_core u_bl_r (.clk(clk), .rst(rst), .ce(os == S_W1),
                          .fx(fx), .fy(fy),
                          .p00(UL[23:16]), .p10(UR[23:16]),
                          .p01(LL[23:16]), .p11(LR[23:16]),
                          .dout(out_r), .dvalid(vr));
    bilinear_core u_bl_g (.clk(clk), .rst(rst), .ce(os == S_W1),
                          .fx(fx), .fy(fy),
                          .p00(UL[15:8]), .p10(UR[15:8]),
                          .p01(LL[15:8]), .p11(LR[15:8]),
                          .dout(out_g), .dvalid(vg));
    bilinear_core u_bl_b (.clk(clk), .rst(rst), .ce(os == S_W1),
                          .fx(fx), .fy(fy),
                          .p00(UL[7:0]), .p10(UR[7:0]),
                          .p01(LL[7:0]), .p11(LR[7:0]),
                          .dout(out_b), .dvalid(vb));

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            os      <= S_IDLE;
            ox      <= 16'd0;
            oy      <= 16'd0;
            u_acc   <= 32'd0;
            v_acc   <= 32'd0;
            o_valid <= 1'b0;
            o_data  <= 24'd0;
            o_done  <= 1'b0;
            x0      <= 16'd0;
            x1      <= 16'd0;
            fx      <= 16'd0;
            fy      <= 16'd0;
            par     <= 1'b0;
            ycl     <= 1'b0;
            pa      <= 24'd0;
            pb      <= 24'd0;
            pc      <= 24'd0;
            pd      <= 24'd0;
        end else if (s_sync) begin
            os      <= S_IDLE;
            ox      <= 16'd0;
            oy      <= 16'd0;
            u_acc   <= 32'd0;
            v_acc   <= 32'd0;
            o_valid <= 1'b0;
            o_done  <= 1'b0;
            pa      <= 24'd0;
            pb      <= 24'd0;
            pc      <= 24'd0;
            pd      <= 24'd0;
        end else begin
            o_valid <= 1'b0;
            o_done  <= 1'b0;

            case (os)
            S_IDLE: begin
                if ((dv_phase == 2'd3) && (oy < OH) &&
                    (sw_lat != 16'd0) && (srow > y1)) begin
                    ox <= 16'd0;
                    os <= S_A;
                end
            end

            S_A: begin
                x0  <= x0c;
                x1  <= x1c;
                fx  <= fxc;
                fy  <= fyc;
                par <= y0[0];
                ycl <= ycl_c;
                os  <= S_B;
            end

            S_B: begin
                if (par == 1'b0) begin
                    pa <= rd0;
                    pb <= ycl_c ? rd0 : rd1;
                end else begin
                    pa <= rd1;
                    pb <= ycl_c ? rd1 : rd0;
                end
                os <= S_C;
            end

            S_C: begin
                if (par == 1'b0) begin
                    pc <= rd0;
                    pd <= ycl ? rd0 : rd1;
                end else begin
                    pc <= rd1;
                    pd <= ycl ? rd1 : rd0;
                end
                os <= S_W1;
            end

            S_W1: os <= S_W2;      // bilinear stage 1 (weights)
            S_W2: os <= S_W3;      // bilinear stage 2 (products)
            S_W3: os <= S_OUT;     // bilinear stage 3 -> dout valid in S_OUT
            S_OUT: begin
                o_data  <= {out_r, out_g, out_b};
                o_valid <= 1'b1;
                if ((ox + 16'd1) >= OW) begin
                    ox    <= 16'd0;
                    oy    <= oy + 16'd1;
                    u_acc <= 32'd0;
                    v_acc <= v_acc + step_y;
                    if ((oy + 16'd1) >= OH) o_done <= 1'b1;
                    os <= S_IDLE;
                end else begin
                    ox    <= ox + 16'd1;
                    u_acc <= u_acc + step_x;
                    os <= S_A;
                end
            end

            default: os <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
