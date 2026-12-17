
module hdmi_audio_tone_i2s_64fs #(
    parameter [31:0] PHASE_INC = 32'd39370534,   // 鍏煎鏃ч《灞傦紝瀹為檯鏈増鍐呴儴涓嶇敤瀹?
    parameter signed [23:0] AMP = 24'sd2000000,
    parameter integer NOTE_HOLD_FRAMES = 24000   // 姣忎釜闊虫寔缁?0.5s @ 48kHz
)(
    input  wire I_mclk,      // 12.288MHz
    input  wire I_rst,
    input  wire [2:0] I_img_idx,   // image index -> melody
    output reg  O_i2s_BCLK,
    output reg  O_i2s_LRCK,
    output reg  O_i2s_DOUT
);

// do/re/mi/fa/so/la/si/do  锛圕4 D4 E4 F4 G4 A4 B4 C5锛?
// 鐩镐綅澧為噺鎸?48kHz 閲囨牱鐜囪绠?
function [31:0] note_inc_lut;
    input [2:0] idx;
    begin
        case (idx)
            3'd0: note_inc_lut = 32'd23409862; // do  C4 261.63Hz
            3'd1: note_inc_lut = 32'd26276681; // re  D4 293.66Hz
            3'd2: note_inc_lut = 32'd29494578; // mi  E4 329.63Hz
            3'd3: note_inc_lut = 32'd31248410; // fa  F4 349.23Hz
            3'd4: note_inc_lut = 32'd35075155; // so  G4 392.00Hz
            3'd5: note_inc_lut = 32'd39370534; // la  A4 440.00Hz
            3'd6: note_inc_lut = 32'd44191930; // si  B4 493.88Hz
            default: note_inc_lut = 32'd46819716; // do  C5 523.25Hz
        endcase
    end
endfunction

// image -> note sequence (each image has its own melody)
function [2:0] melody_note;
    input [2:0] img;
    input [2:0] step;
    begin
        case (img)
        3'd0: case (step)
            3'd0: melody_note=3'd0; 3'd1: melody_note=3'd1; 3'd2: melody_note=3'd2; 3'd3: melody_note=3'd0;
            3'd4: melody_note=3'd2; 3'd5: melody_note=3'd1; 3'd6: melody_note=3'd0; default: melody_note=3'd1;
            endcase
        3'd1: case (step)
            3'd0: melody_note=3'd2; 3'd1: melody_note=3'd2; 3'd2: melody_note=3'd4; 3'd3: melody_note=3'd4;
            3'd4: melody_note=3'd5; 3'd5: melody_note=3'd5; 3'd6: melody_note=3'd4; default: melody_note=3'd0;
            endcase
        3'd2: case (step)
            3'd0: melody_note=3'd0; 3'd1: melody_note=3'd2; 3'd2: melody_note=3'd4; 3'd3: melody_note=3'd7;
            3'd4: melody_note=3'd4; 3'd5: melody_note=3'd2; 3'd6: melody_note=3'd0; default: melody_note=3'd7;
            endcase
        3'd3: case (step)
            3'd0: melody_note=3'd4; 3'd1: melody_note=3'd5; 3'd2: melody_note=3'd7; 3'd3: melody_note=3'd5;
            3'd4: melody_note=3'd4; 3'd5: melody_note=3'd2; 3'd6: melody_note=3'd1; default: melody_note=3'd0;
            endcase
        default: case (step)
            3'd0: melody_note=3'd7; 3'd1: melody_note=3'd4; 3'd2: melody_note=3'd2; 3'd3: melody_note=3'd0;
            3'd4: melody_note=3'd1; 3'd5: melody_note=3'd2; 3'd6: melody_note=3'd4; default: melody_note=3'd0;
            endcase
        endcase
    end
endfunction

reg  [5:0]  S_bit_cnt;
reg  [63:0] S_shift_reg;
reg  [31:0] S_phase_acc;
reg signed [23:0] S_sample_word;
reg signed [23:0] S_sample_next;
reg  [2:0]  S_note_idx;
reg [15:0]  S_note_frame_cnt;

wire [2:0]  W_note_sel = melody_note(I_img_idx, S_note_idx);
wire [31:0] W_note_inc = note_inc_lut(W_note_sel);

always @(posedge I_mclk or posedge I_rst) begin
    if (I_rst) begin
        O_i2s_BCLK      <= 1'b0;
        O_i2s_LRCK      <= 1'b0;
        O_i2s_DOUT      <= 1'b0;
        S_bit_cnt       <= 6'd0;
        S_shift_reg     <= 64'd0;
        S_phase_acc     <= 32'd0;
        S_sample_word   <= 24'sd0;
        S_sample_next   <= AMP;
        S_note_idx      <= 3'd0;
        S_note_frame_cnt<= 16'd0;
    end
    else begin
        // 淇濇寔鍜屼綘鐜版湁鎺ユ敹绔吋瀹圭殑 64fs 鍙戦€佹椂搴?
        O_i2s_BCLK <= ~O_i2s_BCLK;

        if (O_i2s_BCLK == 1'b1) begin
            O_i2s_DOUT  <= S_shift_reg[63];
            S_shift_reg <= {S_shift_reg[62:0], 1'b0};

            if (S_bit_cnt == 6'd63) begin
                S_bit_cnt <= 6'd0;

                if (O_i2s_LRCK == 1'b0) begin
                    // 宸﹀０閬撳彂瀹岋紝鍙冲０閬撳鐢ㄥ悓涓€涓牱鏈?
                    O_i2s_LRCK  <= 1'b1;
                    S_shift_reg <= {S_sample_word[23:0], 40'd0};
                end
                else begin
                    // 鍙冲０閬撳彂瀹岋紝杩涘叆涓嬩竴甯ф牱鏈?
                    O_i2s_LRCK  <= 1'b0;

                    S_phase_acc <= S_phase_acc + W_note_inc;
                    if (S_phase_acc[31])
                        S_sample_next <= AMP;
                    else
                        S_sample_next <= -AMP;

                    S_sample_word <= S_sample_next;
                    S_shift_reg   <= {S_sample_next[23:0], 40'd0};

                    if (S_note_frame_cnt == NOTE_HOLD_FRAMES - 1) begin
                        S_note_frame_cnt <= 16'd0;
                        if (S_note_idx == 3'd7)
                            S_note_idx <= 3'd0;
                        else
                            S_note_idx <= S_note_idx + 3'd1;
                    end
                    else begin
                        S_note_frame_cnt <= S_note_frame_cnt + 16'd1;
                    end
                end
            end
            else begin
                S_bit_cnt <= S_bit_cnt + 6'd1;
            end
        end
    end
end

endmodule
