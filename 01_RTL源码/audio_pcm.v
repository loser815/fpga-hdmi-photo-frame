//=============================================================================
//  audio_pcm.v  --  24-bit PCM source for HDMI audio (48 kHz)
//
//  Generates a short melody per image (5 melodies), 48 kHz sample rate,
//  output format matches what the vendor I2S_receiver produced:
//     audio_valid : 1-cycle pulse per sample (in video_clk domain)
//     left/right  : 24-bit signed PCM
//
//  Melody switching: when img_idx changes, phase and note pointer reset,
//  so audio changes together with the picture.
//=============================================================================
`timescale 1ns / 1ps
`default_nettype none

module audio_pcm #(
    parameter integer CLK_HZ   = 25_000_000,
    parameter integer FS_HZ    = 48_000,
    parameter integer NOTE_LEN = 12_000        // 0.25 s per note @48k
)(
    input  wire        clk,
    input  wire        rst,
    input  wire [2:0]  img_idx,
    output reg         audio_valid,
    output reg  [23:0] left,
    output reg  [23:0] right
);

    //------------------------------------------------------------------
    // 48 kHz sample tick (fractional divider: exactly FS_HZ)
    //------------------------------------------------------------------
    reg [31:0] fs_acc;
    reg        tick;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            fs_acc <= 32'd0;
            tick   <= 1'b0;
        end else if (fs_acc >= (CLK_HZ - FS_HZ)) begin
            fs_acc <= fs_acc + FS_HZ - CLK_HZ;   // wrap
            tick   <= 1'b1;
        end else begin
            fs_acc <= fs_acc + FS_HZ;
            tick   <= 1'b0;
        end
    end

    //------------------------------------------------------------------
    // note sequencer
    //------------------------------------------------------------------
    reg [2:0]  note_idx;
    reg [15:0] note_cnt;
    reg [2:0]  img_d;

    wire note_end = (note_cnt >= NOTE_LEN - 1);

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            note_idx <= 3'd0;
            note_cnt <= 16'd0;
            img_d    <= 3'd0;
        end else if (img_idx != img_d) begin
            img_d    <= img_idx;      // image changed -> restart melody
            note_idx <= 3'd0;
            note_cnt <= 16'd0;
        end else if (tick) begin
            if (note_end) begin
                note_cnt <= 16'd0;
                note_idx <= (note_idx == 3'd7) ? 3'd0 : (note_idx + 3'd1);
            end else begin
                note_cnt <= note_cnt + 16'd1;
            end
        end
    end

    //------------------------------------------------------------------
    // melody table: 5 images x 8 notes (Hz). 0 = rest
    //------------------------------------------------------------------
    reg [15:0] freq;
    always @(*) begin
        case (img_idx)
        // 1: C-D-E-G ascending
        3'd0: case (note_idx)
            3'd0: freq = 16'd523;  3'd1: freq = 16'd587;
            3'd2: freq = 16'd659;  3'd3: freq = 16'd784;
            3'd4: freq = 16'd659;  3'd5: freq = 16'd587;
            3'd6: freq = 16'd523;  default: freq = 16'd392;
        endcase
        // 2: twinkle
        3'd1: case (note_idx)
            3'd0: freq = 16'd523;  3'd1: freq = 16'd523;
            3'd2: freq = 16'd784;  3'd3: freq = 16'd784;
            3'd4: freq = 16'd880;  3'd5: freq = 16'd880;
            3'd6: freq = 16'd784;  default: freq = 16'd0;
        endcase
        // 3: low warm
        3'd2: case (note_idx)
            3'd0: freq = 16'd262;  3'd1: freq = 16'd294;
            3'd2: freq = 16'd330;  3'd3: freq = 16'd262;
            3'd4: freq = 16'd330;  3'd5: freq = 16'd392;
            3'd6: freq = 16'd440;  default: freq = 16'd349;
        endcase
        // 4: pentatonic
        3'd3: case (note_idx)
            3'd0: freq = 16'd587;  3'd1: freq = 16'd698;
            3'd2: freq = 16'd784;  3'd3: freq = 16'd880;
            3'd4: freq = 16'd784;  3'd5: freq = 16'd698;
            3'd6: freq = 16'd587;  default: freq = 16'd523;
        endcase
        // 5: high ending
        default: case (note_idx)
            3'd0: freq = 16'd784;  3'd1: freq = 16'd880;
            3'd2: freq = 16'd988;  3'd3: freq = 16'd1047;
            3'd4: freq = 16'd988;  3'd5: freq = 16'd880;
            3'd6: freq = 16'd784;  default: freq = 16'd659;
        endcase
        endcase
    end

    //------------------------------------------------------------------
    // phase accumulator: step = freq * 2^32 / FS
    //   2^32 / 48000 = 89478.485
    //------------------------------------------------------------------
    reg  [31:0] phase;
    wire [63:0] step64 = {32'd0, freq} * 64'd89478;
    wire [31:0] step   = (freq == 16'd0) ? 32'd0 : step64[31:0];

    always @(posedge clk or posedge rst) begin
        if (rst)          phase <= 32'd0;
        else if (tick)    phase <= phase + step;
    end

    // triangle wave from phase[30:7] (24 bit)
    wire [23:0] tval = phase[31] ? ~phase[30:7] : phase[30:7];

    //------------------------------------------------------------------
    // output register: valid pulse aligned with data
    //------------------------------------------------------------------
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            audio_valid <= 1'b0;
            left        <= 24'd0;
            right       <= 24'd0;
        end else begin
            audio_valid <= tick;
            if (tick) begin
                left  <= tval;
                right <= tval;
            end
        end
    end

endmodule

`default_nettype wire
