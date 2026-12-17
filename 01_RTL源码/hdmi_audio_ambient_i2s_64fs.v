//=============================================================================
//  hdmi_audio_ambient_i2s_64fs.v
//
//  Ambient generator with the same 64fs I2S output as the tone generator
//  (MCLK 12.288 MHz, LRCK 48 kHz, 2 x 32 bit).
//
//  I_img_idx selects the sound:
//    0 : soft arpeggio       (logo page)
//    1 : sea waves           (low-passed noise + slow swell)
//    2 : sand                (band limited hiss)
//    3 : wind through leaves (continuous rustle, breath gaps, drifting timbre)
//    4 : water droplets      (muffled plop that resolves into a clear ring)
//
//  Sample rate is 48 kHz: every block below is updated once per LRCK frame.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module hdmi_audio_ambient_i2s_64fs #(
    parameter signed [23:0] AMP = 24'sd900000
)(
    input  wire        I_mclk,      // 12.288 MHz
    input  wire        I_rst,
    input  wire [2:0]  I_img_idx,
    output reg         O_i2s_BCLK,
    output reg         O_i2s_LRCK,
    output reg         O_i2s_DOUT
);

    reg  [5:0]  S_bit_cnt;
    reg  [63:0] S_shift_reg;
    reg signed [23:0] S_sample_word;

    //------------------------------------------------------------------
    // noise source: 32 bit maximal length LFSR, one step per sample
    //------------------------------------------------------------------
    reg  [31:0] lfsr;
    wire        lfsr_fb = lfsr[31] ^ lfsr[21] ^ lfsr[1] ^ lfsr[0];
    wire signed [23:0] nz = {lfsr[23:0]} ^ 24'h800000;   // centred white noise

    //------------------------------------------------------------------
    // one pole filters
    //   y += (x - y) >> k     fc ~= 48k * 2^-k / (2*pi)
    //   lp1 ~120Hz  lp2 ~955Hz  lp3 ~3.8kHz
    //------------------------------------------------------------------
    reg signed [23:0] lp1, lp2, lp3;
    wire signed [23:0] air = nz - lp3;      // > 3.8 kHz, chime background

    //------------------------------------------------------------------
    // slow modulators
    //------------------------------------------------------------------
    reg [18:0] lfo1;                        // ~11 s
    reg [16:0] lfo2;                        // ~2.7 s
    wire [7:0] wave_a = lfo1[18] ? ~lfo1[17:10] : lfo1[17:10];
    wire [7:0] wave_b = lfo2[16] ? ~lfo2[15:8]  : lfo2[15:8];

    //------------------------------------------------------------------
    // soft arpeggio for the logo page (img 0)
    //------------------------------------------------------------------
    function [31:0] tone_inc_lut;
        input [1:0] n;
        begin
            case (n)
                2'd0: tone_inc_lut = 32'd23409862;   // C4
                2'd1: tone_inc_lut = 32'd29494578;   // E4
                2'd2: tone_inc_lut = 32'd35075155;   // G4
                default: tone_inc_lut = 32'd46819716; // C5
            endcase
        end
    endfunction

    reg [31:0] tone_phase;
    reg [1:0]  note_sel;
    reg [15:0] note_cnt;
    wire signed [23:0] tone_sq = tone_phase[31] ? 24'sd2000000 : -24'sd2000000;

    //------------------------------------------------------------------
    // 64 entry sine table, amplitude +-127 (8 bit signed)
    //------------------------------------------------------------------
    function signed [7:0] sine8;
        input [5:0] idx;
        begin
            case (idx)
                6'd0 : sine8 = 8'sd0;    6'd1 : sine8 = 8'sd12;
                6'd2 : sine8 = 8'sd25;   6'd3 : sine8 = 8'sd37;
                6'd4 : sine8 = 8'sd49;   6'd5 : sine8 = 8'sd60;
                6'd6 : sine8 = 8'sd71;   6'd7 : sine8 = 8'sd81;
                6'd8 : sine8 = 8'sd90;   6'd9 : sine8 = 8'sd98;
                6'd10: sine8 = 8'sd106;  6'd11: sine8 = 8'sd112;
                6'd12: sine8 = 8'sd117;  6'd13: sine8 = 8'sd122;
                6'd14: sine8 = 8'sd125;  6'd15: sine8 = 8'sd126;
                6'd16: sine8 = 8'sd127;  6'd17: sine8 = 8'sd126;
                6'd18: sine8 = 8'sd125;  6'd19: sine8 = 8'sd122;
                6'd20: sine8 = 8'sd117;  6'd21: sine8 = 8'sd112;
                6'd22: sine8 = 8'sd106;  6'd23: sine8 = 8'sd98;
                6'd24: sine8 = 8'sd90;   6'd25: sine8 = 8'sd81;
                6'd26: sine8 = 8'sd71;   6'd27: sine8 = 8'sd60;
                6'd28: sine8 = 8'sd49;   6'd29: sine8 = 8'sd37;
                6'd30: sine8 = 8'sd25;   6'd31: sine8 = 8'sd12;
                6'd32: sine8 = 8'sd0;    6'd33: sine8 = -8'sd12;
                6'd34: sine8 = -8'sd25;  6'd35: sine8 = -8'sd37;
                6'd36: sine8 = -8'sd49;  6'd37: sine8 = -8'sd60;
                6'd38: sine8 = -8'sd71;  6'd39: sine8 = -8'sd81;
                6'd40: sine8 = -8'sd90;  6'd41: sine8 = -8'sd98;
                6'd42: sine8 = -8'sd106; 6'd43: sine8 = -8'sd112;
                6'd44: sine8 = -8'sd117; 6'd45: sine8 = -8'sd122;
                6'd46: sine8 = -8'sd125; 6'd47: sine8 = -8'sd126;
                6'd48: sine8 = -8'sd127; 6'd49: sine8 = -8'sd126;
                6'd50: sine8 = -8'sd125; 6'd51: sine8 = -8'sd122;
                6'd52: sine8 = -8'sd117; 6'd53: sine8 = -8'sd112;
                6'd54: sine8 = -8'sd106; 6'd55: sine8 = -8'sd98;
                6'd56: sine8 = -8'sd90;  6'd57: sine8 = -8'sd81;
                6'd58: sine8 = -8'sd71;  6'd59: sine8 = -8'sd60;
                6'd60: sine8 = -8'sd49;  6'd61: sine8 = -8'sd37;
                6'd62: sine8 = -8'sd25;  default: sine8 = -8'sd12;
            endcase
        end
    endfunction

    //------------------------------------------------------------------
    // leaves: chime clusters (2 or 3 short pings, then a longer pause)
    //   C_GAP  : wait for the next cluster
    //   C_NOTE : a ping is sounding, attack 3 ms then decay tau 85 ms
    //   C_IGAP : short pause between pings inside the cluster
    //------------------------------------------------------------------
    localparam [1:0] C_GAP = 2'd0, C_NOTE = 2'd1, C_IGAP = 2'd2;
    localparam [17:0] C_IGAP_MIN = 18'd5760;    // 0.12 s
    localparam [17:0] C_CGAP_MIN = 18'd62400;   // 1.3 s
    localparam [15:0] C_ATK_END  = 16'd144;     // 3 ms

    reg [1:0]  c_st;
    reg [17:0] c_cnt;
    reg [1:0]  c_left;          // pings still to play in this cluster
    reg [31:0] c_ph;
    reg [31:0] c_inc;
    reg [15:0] c_env;
    reg [15:0] c_t;

    //------------------------------------------------------------------
    // water: one drop at a time
    //   w_t is the sample index inside the current drop cycle
    //   body : low sine + 2nd partial, attack 14 ms, decay tau 85 ms
    //   ring : high sine, silent 75 ms, 30 ms fade in, decay tau 341 ms
    //------------------------------------------------------------------
    localparam [17:0] W_GAP_MIN = 18'd120000;  // 2.5 s
    localparam [16:0] W_ATK     = 17'd672;     // 14 ms
    localparam [16:0] W_RDELAY  = 17'd3600;    // 75 ms
    localparam [16:0] W_RFADE   = 17'd5040;    // 75 + 30 ms

    reg [31:0] w_ph_lo, w_ph_hi;
    reg [31:0] w_inc_lo, w_inc_hi;
    reg [31:0] w_inc_cur;                   // body pitch, bending down
    reg [15:0] w_e_lo, w_e_hi;
    reg [17:0] w_t, w_next;

    //------------------------------------------------------------------
    // I2S serializer + per sample sound generation
    //------------------------------------------------------------------
    always @(posedge I_mclk or posedge I_rst) begin
        if (I_rst) begin
            O_i2s_BCLK    <= 1'b0;
            O_i2s_LRCK    <= 1'b0;
            O_i2s_DOUT    <= 1'b0;
            S_bit_cnt     <= 6'd0;
            S_shift_reg   <= 64'd0;
            S_sample_word <= 24'sd0;
            lfsr          <= 32'h1234_5678;
            lp1           <= 24'sd0;
            lp2           <= 24'sd0;
            lp3           <= 24'sd0;
            lfo1          <= 19'd0;
            lfo2          <= 17'd0;
            tone_phase    <= 32'd0;
            note_sel      <= 2'd0;
            note_cnt      <= 16'd0;
            c_st          <= C_GAP;
            c_cnt         <= C_CGAP_MIN;
            c_left        <= 2'd0;
            c_ph          <= 32'd0;
            c_inc         <= 32'd197747453;
            c_env         <= 16'd0;
            c_t           <= 16'd0;
            w_ph_lo       <= 32'd0;
            w_ph_hi       <= 32'd0;
            w_inc_lo      <= 32'd15211343;
            w_inc_hi      <= 32'd73372358;
            w_inc_cur     <= 32'd15211343;
            w_e_lo        <= 16'd0;
            w_e_hi        <= 16'd0;
            w_t           <= 18'd0;
            w_next        <= W_GAP_MIN;
        end else begin
            O_i2s_BCLK <= ~O_i2s_BCLK;

            if (O_i2s_BCLK == 1'b1) begin
                O_i2s_DOUT  <= S_shift_reg[63];
                S_shift_reg <= {S_shift_reg[62:0], 1'b0};

                if (S_bit_cnt == 6'd63) begin
                    S_bit_cnt <= 6'd0;

                    if (O_i2s_LRCK == 1'b0) begin
                        // left channel done, send the same sample on the right
                        O_i2s_LRCK  <= 1'b1;
                        S_shift_reg <= {S_sample_word, 40'd0};
                    end else begin
                        // right channel done -> generate the next sample
                        O_i2s_LRCK    <= 1'b0;
                        S_sample_word <= nxt;
                        S_shift_reg   <= {nxt, 40'd0};

                        // ---------------- noise + filters (48 kHz) ----------------
                        lfsr <= {lfsr[30:0], lfsr_fb};
                        lp1  <= lp1 + ((nz - lp1) >>> 6);
                        lp2  <= lp2 + ((nz - lp2) >>> 3);
                        lp3  <= lp3 + ((nz - lp3) >>> 1);

                        // ---------------- slow modulators ----------------
                        lfo1 <= lfo1 + 19'd1;
                        lfo2 <= lfo2 + 17'd1;

                        tone_phase <= tone_phase + tone_inc_lut(note_sel);
                        if (note_cnt == 16'd16000) begin
                            note_cnt <= 16'd0;
                            note_sel <= (note_sel == 2'd3) ? 2'd0 : (note_sel + 2'd1);
                        end else begin
                            note_cnt <= note_cnt + 16'd1;
                        end

                        // ---------------- leaf chime clusters ----------------
                        case (c_st)
                            C_GAP: begin
                                if (c_cnt == 18'd0) begin
                                    c_st   <= C_NOTE;
                                    c_left <= {1'b0, lfsr[0]} + 2'd1;   // 2 or 3 pings
                                    c_ph   <= 32'd0;
                                    c_env  <= 16'd0;
                                    c_t    <= 16'd0;
                                    case (lfsr[3:1])
                                        3'd0:    c_inc <= 32'd155692564;  // 1740 Hz
                                        3'd1:    c_inc <= 32'd175377831;  // 1960 Hz
                                        3'd2:    c_inc <= 32'd197747453;  // 2210 Hz
                                        3'd3:    c_inc <= 32'd221906644;  // 2480 Hz
                                        3'd4:    c_inc <= 32'd251434544;  // 2810 Hz
                                        default: c_inc <= 32'd280067659;  // 3130 Hz
                                    endcase
                                end else begin
                                    c_cnt <= c_cnt - 18'd1;
                                end
                            end
                            C_NOTE: begin
                                c_t   <= c_t + 16'd1;
                                c_ph  <= c_ph + c_inc;
                                if (c_t < C_ATK_END) begin
                                    if (c_env > 16'd65080) c_env <= 16'hFFFF;
                                    else                   c_env <= c_env + 16'd455;
                                end else if (c_env != 16'd0) begin
                                    c_env <= c_env - ((c_env >> 12) + 16'd1);
                                end
                                if ((c_env < 16'd512) && (c_t > C_ATK_END)) begin
                                    c_env <= 16'd0;
                                    if (c_left <= 2'd1) begin
                                        c_st  <= C_GAP;
                                        c_cnt <= C_CGAP_MIN + {1'b0, lfsr[16:0]};
                                    end else begin
                                        c_left <= c_left - 2'd1;
                                        c_st   <= C_IGAP;
                                        c_cnt  <= C_IGAP_MIN + {3'b0, lfsr[13:0]};
                                    end
                                end
                            end
                            default: begin   // C_IGAP
                                if (c_cnt == 18'd0) begin
                                    c_st  <= C_NOTE;
                                    c_ph  <= 32'd0;
                                    c_env <= 16'd0;
                                    c_t   <= 16'd0;
                                    case (lfsr[3:1])
                                        3'd0:    c_inc <= 32'd155692564;
                                        3'd1:    c_inc <= 32'd175377831;
                                        3'd2:    c_inc <= 32'd197747453;
                                        3'd3:    c_inc <= 32'd221906644;
                                        3'd4:    c_inc <= 32'd251434544;
                                        default: c_inc <= 32'd280067659;
                                    endcase
                                end else begin
                                    c_cnt <= c_cnt - 18'd1;
                                end
                            end
                        endcase

                        // ---------------- water drop scheduling ----------------
                        w_t <= w_t + 18'd1;
                        if (w_t >= w_next) begin
                            w_t      <= 18'd0;
                            w_next   <= W_GAP_MIN + {2'b0, lfsr[15:0]};
                            w_e_lo   <= 16'd0;
                            w_e_hi   <= 16'd0;
                            w_ph_lo  <= 32'd0;
                            w_ph_hi  <= 32'd0;
                            case (lfsr[2:1])
                                2'd0: begin
                                    w_inc_lo  <= 32'd15211343;  // 170 Hz
                                    w_inc_cur <= 32'd15211343;
                                end
                                2'd1: begin
                                    w_inc_lo  <= 32'd17895697;  // 200 Hz
                                    w_inc_cur <= 32'd17895697;
                                end
                                2'd2: begin
                                    w_inc_lo  <= 32'd19685267;  // 220 Hz
                                    w_inc_cur <= 32'd19685267;
                                end
                                default: begin
                                    w_inc_lo  <= 32'd17895697;
                                    w_inc_cur <= 32'd17895697;
                                end
                            endcase
                            case (lfsr[4:3])
                                2'd0:    w_inc_hi <= 32'd62634940;   // 700 Hz
                                2'd1:    w_inc_hi <= 32'd73372358;   // 820 Hz
                                2'd2:    w_inc_hi <= 32'd85004561;   // 950 Hz
                                default: w_inc_hi <= 32'd73372358;
                            endcase
                        end else begin
                            w_ph_lo <= w_ph_lo + w_inc_cur;
                            w_ph_hi <= w_ph_hi + w_inc_hi;
                            // pitch glides down ~25 % over the first 85 ms
                            if (w_t < 18'd4096) begin
                                w_inc_cur <= w_inc_cur - (w_inc_lo >> 12);
                            end

                            // body envelope: 14 ms attack, then decay
                            if (w_t < W_ATK) begin
                                if (w_e_lo > 16'd65439) w_e_lo <= 16'hFFFF;
                                else                    w_e_lo <= w_e_lo + 16'd96;
                            end else if (w_e_lo != 16'd0) begin
                                w_e_lo <= w_e_lo - ((w_e_lo >> 12) + 16'd1);
                            end

                            // ring envelope: delay, 30 ms fade in, then decay
                            if (w_t < W_RDELAY) begin
                                w_e_hi <= 16'd0;
                            end else if (w_t < W_RFADE) begin
                                if (w_e_hi > 16'd65487) w_e_hi <= 16'hFFFF;
                                else                    w_e_hi <= w_e_hi + 16'd48;
                            end else if (w_e_hi != 16'd0) begin
                                // the +1 keeps the shift from stalling in a dead band
                                w_e_hi <= w_e_hi - ((w_e_hi >> 14) + 16'd1);
                            end
                        end
                    end
                end else begin
                    S_bit_cnt <= S_bit_cnt + 6'd1;
                end
            end
        end
    end

    //------------------------------------------------------------------
    // audio paths (combinational, evaluated once per sample)
    //------------------------------------------------------------------
    // leaves: chime clusters.  sine + quiet 2nd partial (1/8 + 1/32 = 0.156),
    // every product stays within 32 bits (8 x 7)
    wire signed [7:0]  c_s1 = sine8(c_ph[31:26]);
    wire signed [7:0]  c_s2 = sine8(c_ph[30:25]);
    wire signed [14:0] c_m1 = c_s1 * $signed({1'b0, c_env[15:9]});
    wire signed [14:0] c_m2 = c_s2 * $signed({1'b0, c_env[15:9]});
    wire signed [15:0] c_t1 = c_m1 >>> 7;
    wire signed [15:0] c_t2 = c_m2 >>> 7;
    wire signed [17:0] c_tone = c_t1 + (c_t2 >>> 3) + (c_t2 >>> 5);
    wire signed [31:0] mix_leaves = (c_tone <<< 13) + (air >>> 9);

    // water: muffled body + clear ring, no multiplier at all
    wire signed [7:0]  wt_lo  = sine8(w_ph_lo[31:26]);
    wire signed [7:0]  wt_lo2 = sine8(w_ph_lo[30:25]);
    wire signed [7:0]  wt_hi  = sine8(w_ph_hi[31:26]);
    wire signed [15:0] wt_a   = wt_lo  * $signed({1'b0, w_e_lo[15:9]});
    wire signed [15:0] wt_b   = wt_lo2 * $signed({1'b0, w_e_lo[15:9]});
    wire signed [15:0] wt_c   = wt_hi  * $signed({1'b0, w_e_hi[15:9]});
    wire signed [31:0] w_body = (wt_a >>> 7) + (wt_b >>> 10) + (wt_c >>> 7);
    wire signed [31:0] lp1_32 = {{8{lp1[23]}}, lp1};
    wire signed [31:0] mix_water = (w_body <<< 13) + (lp1_32 >>> 8);

    // existing generators, maths unchanged: 24 x 8 multiply then >>> 10
    reg [7:0] env_old;
    always @(*) begin
        case (I_img_idx)
            3'd0:    env_old = 8'd120;
            3'd1:    env_old = 8'd40 + (wave_a >> 1);
            3'd2:    env_old = 8'd46 + (wave_b >> 2);
            default: env_old = 8'd0;
        endcase
    end

    reg signed [23:0] src_old;
    always @(*) begin
        case (I_img_idx)
            3'd0:    src_old = tone_sq;
            3'd1:    src_old = lp2;
            3'd2:    src_old = lp3 - lp2;
            default: src_old = 24'sd0;
        endcase
    end

    wire signed [31:0] mix_old = (src_old * $signed({1'b0, env_old})) >>> 10;

    reg signed [31:0] mix;
    always @(*) begin
        case (I_img_idx)
            3'd3:    mix = mix_leaves;
            3'd4:    mix = mix_water;
            default: mix = mix_old;
        endcase
    end

    reg signed [23:0] nxt;
    always @(*) begin
        if (mix > AMP)            nxt = AMP;
        else if (mix < -AMP)      nxt = -AMP;
        else                      nxt = mix[23:0];
    end

endmodule

`default_nettype wire
