
module sd_card_bmp #(
    parameter integer CLK_FREQ_HZ       = 100_000_000,
    parameter [31:0]  SCAN_START_SECTOR = 32'd0,
    parameter [31:0]  SCAN_MAX_SECTOR   = 32'd131071,
    parameter [3:0]   SCAN_TARGET_COUNT = 4'd7,
    parameter [26:0]  COVER_CYCLES      = 27'd90_000_000,   // green cover after a load (0.9s @100MHz)
    parameter [31:0]  DRAIN_MAX         = 32'd100_000_000,  // fallback: max wait for frame write (1.0s)
    parameter [31:0]  LOAD_TIMEOUT      = 32'd400_000_000    // abort a load that never completes (4s; 1280x960 needs ~2.4s @12.5MHz)
)(
    input                       clk,
    input                       rst,
    input                       key_next,
    input                       key_prev,
    input                       vsync_i,
    input                       wr_busy,
    input                       key_auto,
    input  [15:0]               bmp_width,
    input  [15:0]               bmp_height,
    output reg                  display_valid,
    output wire                 load_busy_o,
    output wire                 load_abort_o,
    output      [3:0]           state_code,
    output [2:0]                img_idx_o,
    output [3:0]                img_total_o,
    output [15:0]               bmp_w_o,
    output [15:0]               bmp_h_o,

    input                       write_finish_toggle,
    output reg [1:0]            write_buf_idx,
    output reg [1:0]            disp_buf_idx,

    output                      write_req,
    input                       write_req_ack,
    output                      write_en,
    output [31:0]               write_data,
    output                      SD_nCS,
    output                      SD_DCLK,
    output                      SD_MOSI,
    input                       SD_MISO
);

wire key_next_press;
wire key_auto_press;

wire             sd_sec_read;
wire [31:0]      sd_sec_read_addr;
wire [7:0]       sd_sec_read_data;
wire             sd_sec_read_data_valid;
wire             sd_sec_read_end;
wire [3:0]       state_code_i;
wire             bmp_data_wr_en;
wire [23:0]      bmp_data;
wire             sd_init_done;
wire             bmp_ready;
wire [15:0] bmp_src_w, bmp_src_h;
wire             scaler_valid;
wire [23:0]      scaler_data;
wire             scaler_done;
wire             scan_done;
wire             scan_found_valid;
wire [31:0]      scan_found_sector;
wire [2:0]       scan_found_total;

reg              scan_start_pulse;
reg              load_start_pulse;
reg [31:0]       load_sector;
reg              scan_kicked;
reg              first_image_committed;
reg              auto_play_en;
reg [2:0]        slot_img0, slot_img1;   // each slot holds which image index
reg              slot_v0, slot_v1;       // slot valid
reg              load_is_pf;             // current load is a background prefetch
reg [2:0]        next_img_want;
reg [31:0]       auto_cnt;
reg [3:0]       img_found_count;
reg [2:0]       img_idx;              // 瑜版挸澧犻惇鐔割劀閺勫墽銇氭稉顓犳畱閸ュ墽澧栫紓鏍у�?
reg [2:0]       load_idx;             // 瑜版挸澧犲锝呮躬閸愭瑥鍙嗛惃鍕禈閻楀洨绱崣?
reg [1:0]        pending_buf_idx;      // 瑜版挸澧犲锝呮躬閸愭瑥鍙嗛惃鍕窗閺嶅洨绱﹂崘鎻掑�?
reg [31:0]       img_sector0;
reg [31:0]       img_sector1;
reg [31:0]       img_sector2;
reg [31:0]       img_sector3;
reg [31:0]       img_sector4;
reg [31:0]       img_sector5;
reg [31:0]       img_sector6;
reg [31:0]       img_sector7;
reg  [5:0]  swap_dly;
    reg  [31:0] wr_drain_cnt;
    reg         swap_pending;
    reg  [1:0]  swap_buf;
    reg         prev_req;
    reg              next_req_pending;
    wire        key_prev_press;
reg              load_busy;
reg [31:0]       load_timeout_cnt;

reg              load_abort;
reg              sd_abort;

// display-side index/size: updated only when the buffer swap really happens,
// so the OSD never runs ahead of the picture
reg  [2:0]       disp_idx_r;
reg  [15:0]      disp_w_r, disp_h_r;
reg  [2:0]       pend_idx;
reg  [15:0]      pend_w, pend_h;

// TEMP diagnostic: shows why the last load failed (1=load timeout,
// 2=frame-write drain timeout, 3=SD re-init), and the failure count
reg  [3:0]       dbg_code;
reg  [3:0]       dbg_cnt;

// bmp_ready 閸忓牐銆冪粈琛♀偓婊勭爱閺傚洣娆㈢拠璇插�?�?FIFO 鐎瑰本鍨氶垾婵撶幢閻喐顒滈崚鍥ㄦ▔缁€楦款洣缁?write_finish_toggle 閸氬本顒為崥?
reg              source_done_seen;
    reg              src_started;
reg              write_done_seen;
reg              wr_fin_seen;   // real "frame written" pulse seen during this load

// 閸氬本顒?mem_clk 閸╃喓娈?write_finish_toggle
reg [2:0]        wrfin_tgl_sync;
wire             write_finish_pulse;

wire auto_tick;
wire [2:0] next_from_current;

// pixel path: bmp_read -> bilinear scaler -> frame writer (640x480)
assign write_en   = scaler_valid;
assign write_data = {scaler_data[23:16], scaler_data[15:8], scaler_data[7:0], 8'b0};
assign auto_tick  = (auto_cnt == ((CLK_FREQ_HZ * 3) - 1));   // 3s per image
assign next_from_current = next_index_limited(img_idx, img_found_count);
reg vs_d0, vs_d1, vs_d2;
always @(posedge clk or posedge rst) begin
    if (rst) begin vs_d0 <= 1'b1; vs_d1 <= 1'b1; vs_d2 <= 1'b1; end
    else begin vs_d0 <= vsync_i; vs_d1 <= vs_d0; vs_d2 <= vs_d1; end
end
wire vs_edge = vs_d2 & ~vs_d1;   // 鍦哄悓姝ョ粨�?= 鏂颁竴甯у紑濮?

wire [2:0] prev_from_current = (img_idx == 3'd0) ? (img_found_count[2:0] - 3'd1) : (img_idx - 3'd1);
assign write_finish_pulse = wrfin_tgl_sync[2] ^ wrfin_tgl_sync[1];
assign state_code = state_code_i;

key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (50)
) u_key_next (
    .clk        (clk),
    .rst        (rst),
    .button_in  (key_next),
    .press_pulse(key_next_press)
);

key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (50)
) u_key_auto (
    .clk        (clk),
    .rst        (rst),
    .button_in  (key_auto),
    .press_pulse(key_auto_press)
);

function [2:0] next_index_limited;
    input [2:0] cur;
    input [3:0] count;
    begin
        if (count == 4'd0) next_index_limited = 3'd0;
        else if ({1'b0, cur} >= (count - 4'd1)) next_index_limited = 3'd0;
        else next_index_limited = cur + 3'd1;
    end
endfunction


function [31:0] sector_lut;
    input [2:0] idx;
    begin
        case (idx)
            3'd0: sector_lut = img_sector0;
            3'd1: sector_lut = img_sector1;
            3'd2: sector_lut = img_sector2;
            3'd3: sector_lut = img_sector3;
            3'd4: sector_lut = img_sector4;
            3'd5: sector_lut = img_sector5;
            3'd6: sector_lut = img_sector6;
            default: sector_lut = img_sector7;
        endcase
    end
endfunction

function [1:0] next_buf_lut;
    input [1:0] cur_disp_buf;
    input       valid_now;
    begin
        if (!valid_now)
            next_buf_lut = 2'd0;                 // 妫ｆ牕娴橀崶鍝勭暰�?buffer0
        else if (cur_disp_buf == 2'd0)
            next_buf_lut = 2'd1;
        else
            next_buf_lut = 2'd0;
    end
endfunction

// pre-computed neighbour sectors: keeps the sector mux out of the
// load-start enable path (was a ~-1.2ns setup violation at 100 MHz)
reg [31:0] sec_next, sec_prev;
reg [2:0]  idx_next, idx_prev;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        sec_next <= 32'd0;
        sec_prev <= 32'd0;
    end else begin
        sec_next <= sector_lut(next_from_current);
        sec_prev <= sector_lut(prev_from_current);
        idx_next <= next_from_current;
        idx_prev <= prev_from_current;
    end
end

always @(posedge clk or posedge rst) begin
    if (rst) begin
        wrfin_tgl_sync        <= 3'b000;
        scan_start_pulse      <= 1'b0;
        load_start_pulse      <= 1'b0;
        load_sector           <= 32'd0;
        scan_kicked           <= 1'b0;
        first_image_committed <= 1'b0;
        auto_play_en          <= 1'b0;
        auto_cnt              <= 32'd0;
        img_found_count  <= 4'd0;
        img_idx          <= 3'd0;
        load_idx         <= 3'd0;
        pending_buf_idx       <= 2'd0;
        write_buf_idx         <= 2'd0;
        disp_buf_idx          <= 2'd0;
        img_sector0           <= 32'd0;
        img_sector1           <= 32'd0;
        img_sector2           <= 32'd0;
        img_sector3           <= 32'd0;
        img_sector4           <= 32'd0;
        img_sector5           <= 32'd0;
        img_sector6           <= 32'd0;
        img_sector7           <= 32'd0;
        next_req_pending      <= 1'b0;
            prev_req              <= 1'b0;
            swap_pending          <= 1'b0;
        load_busy             <= 1'b0;
        load_timeout_cnt      <= 32'd0;
        load_abort            <= 1'b0;
        source_done_seen      <= 1'b0;
        write_done_seen       <= 1'b0;
        wr_fin_seen           <= 1'b0;
        display_valid         <= 1'b0;
        disp_idx_r            <= 3'd0;
        disp_w_r              <= 16'd0;
        disp_h_r              <= 16'd0;
        pend_idx              <= 3'd0;
        pend_w                <= 16'd0;
        pend_h                <= 16'd0;
    end else begin
        wrfin_tgl_sync   <= {wrfin_tgl_sync[1:0], write_finish_toggle};
        scan_start_pulse <= 1'b0;
        load_start_pulse <= 1'b0;
        load_abort       <= 1'b0;
        sd_abort         <= 1'b0;

        if (!sd_init_done) begin
            dbg_code              <= 4'd3;
            scan_kicked           <= 1'b0;
            auto_cnt              <= 32'd0;
            img_found_count  <= 4'd0;
            pending_buf_idx       <= 2'd0;
            write_buf_idx         <= 2'd0;
            // keep first_image_committed / img_idx / disp_buf_idx: after the
            // re-scan we carry on from the same picture instead of image 1
            img_sector0           <= 32'd0;
            img_sector1           <= 32'd0;
            img_sector2           <= 32'd0;
            img_sector3           <= 32'd0;
            img_sector4           <= 32'd0;
            img_sector5           <= 32'd0;
            img_sector6           <= 32'd0;
            img_sector7           <= 32'd0;
            next_req_pending      <= 1'b0;
            prev_req              <= 1'b0;
            swap_pending          <= 1'b0;
            load_busy             <= 1'b0;
            load_timeout_cnt      <= 32'd0;
            load_abort            <= 1'b0;
            source_done_seen      <= 1'b0;
            write_done_seen       <= 1'b0;
            wr_fin_seen           <= 1'b0;
            src_started           <= 1'b0;
        end else begin
            // 閹殿偅寮块梼鑸殿唽缂傛挸鐡ㄩ�?4 瀵姴娴橀惃鍕崳�?sector
            if (scan_found_valid) begin
                case (img_found_count[2:0])
                    3'd0: img_sector0 <= scan_found_sector;
                    3'd1: img_sector1 <= scan_found_sector;
                    3'd2: img_sector2 <= scan_found_sector;
                     3'd3: img_sector3 <= scan_found_sector;
                     3'd4: img_sector4 <= scan_found_sector;
                     3'd5: img_sector5 <= scan_found_sector;
                     3'd6: img_sector6 <= scan_found_sector;
                     3'd7: img_sector7 <= scan_found_sector;
                    default: ;
                endcase

                if (img_found_count < SCAN_TARGET_COUNT)
                    img_found_count <= img_found_count + 3'd1;
            end

            // 鐠侀缍?bmp_read 瀹歌尙绮￠幎濠冪爱閸ラ箖鈧礁鐣?FIFO閿涘奔绲炬潻妯圭瑝閼宠棄鍨忛弰鍓с仛閿涘苯绶辩粵澶嬫殻鐢冨晸�?
            if (load_busy && !bmp_ready)
                src_started <= 1'b1;

            if (load_busy && src_started && bmp_ready)
                source_done_seen <= 1'b1;

            // real completion: wait for the SDRAM frame writer's "written" pulse.
            // a long drain timer is only a safety net, never the primary criterion.
            if (load_busy && write_finish_pulse)
                wr_fin_seen <= 1'b1;

            if (load_busy && source_done_seen) begin
                if (wr_fin_seen) begin
                    write_done_seen <= 1'b1;
                end else if (wr_drain_cnt >= DRAIN_MAX) begin
                    // the frame writer never reported "written" -> never swap a
                    // partial frame in, abort and recover instead
                    load_busy        <= 1'b0;
                    source_done_seen <= 1'b0;
                    write_done_seen  <= 1'b0;
                    wr_fin_seen      <= 1'b0;
                    src_started      <= 1'b0;
                    load_abort       <= 1'b1;
                    dbg_code         <= 4'd2;
                    dbg_cnt          <= dbg_cnt + 4'd1;
                end else begin
                    wr_drain_cnt <= wr_drain_cnt + 32'd1;
                end
            end else begin
                wr_drain_cnt <= 32'd0;
            end

            // 閸欘亝婀侀垾婊勭爱閸ラ箖鈧礁�?+ 閺佹潙鎶氶崘娆忕暚閳ユ繈鍏樺陇鍐婚敍灞惧閹绘劒姘﹂弬鏉挎禈楠炶泛鍨忛幑銏℃▔缁€铏圭处閸愭彃�?
            if (load_busy && source_done_seen && write_done_seen) begin
                load_busy             <= 1'b0;
                load_timeout_cnt      <= 32'd0;
                source_done_seen      <= 1'b0;
                write_done_seen       <= 1'b0;
                swap_buf              <= pending_buf_idx;
                swap_pending          <= 1'b1;
                swap_dly              <= 6'd7;
                img_idx               <= load_idx;
                dbg_code              <= 4'd0;
                pend_idx              <= load_idx;
                pend_w                <= bmp_src_w;
                pend_h                <= bmp_src_h;
                display_valid         <= 1'b1;
                first_image_committed <= 1'b1;

            end else if (load_busy) begin
                if (load_timeout_cnt > LOAD_TIMEOUT) begin
                    // load never completed: abort, keep the current picture on screen
                    load_busy             <= 1'b0;
                    load_timeout_cnt      <= 32'd0;
                    source_done_seen      <= 1'b0;
                    write_done_seen       <= 1'b0;
                    wr_fin_seen           <= 1'b0;
                    src_started           <= 1'b0;
                    load_abort            <= 1'b1;
                    sd_abort              <= 1'b1;
                    dbg_code              <= 4'd1;
                    dbg_cnt               <= dbg_cnt + 4'd1;
                end else begin
                    load_timeout_cnt <= load_timeout_cnt + 32'd1;
                end
            end else begin
                load_timeout_cnt <= 32'd0;
            end
            // 鍙湁鍒板満鍚屾杈圭晫鎵嶇湡姝ｅ垏鎹㈡樉绀虹紦鍐诧紝閬垮厤鎾曡�?闂棫鍥?
            if (swap_pending && vs_edge) begin
                if (swap_dly == 6'd0) begin
                    disp_buf_idx <= swap_buf;
                    swap_pending <= 1'b0;
                    disp_idx_r   <= pend_idx;
                    disp_w_r     <= pend_w;
                    disp_h_r     <= pend_h;
                end else begin
                    swap_dly <= swap_dly - 6'd1;
                end
            end

            // 娑撳﹦鏁搁崥搴ゅ殰閸斻劌褰傜挧铚傜�?
            if (!scan_kicked && bmp_ready) begin
                scan_start_pulse      <= 1'b1;
                scan_kicked           <= 1'b1;
                first_image_committed <= 1'b0;
                auto_cnt              <= 32'd0;
                img_found_count  <= 4'd0;
                img_idx          <= 3'd0;
                load_idx         <= 3'd0;
                pending_buf_idx       <= 2'd0;
                write_buf_idx         <= 2'd0;
                disp_buf_idx          <= 2'd0;
                next_req_pending      <= 1'b0;
            prev_req              <= 1'b0;
            swap_pending          <= 1'b0;
                load_busy             <= 1'b0;
                source_done_seen      <= 1'b0;
                write_done_seen       <= 1'b0;
                wr_fin_seen           <= 1'b0;
                src_started           <= 1'b0;
            end else begin
                // 韫囨瑧娈戦弮璺衡偓娆庣瘍閸欘亣顔?1 濞嗏檧鈧粈绗呮稉鈧鐘偓婵婎嚞濮瑰偊绱濇稉宥勭窗缁鳖垳袧閹存劘绻涚捄鍏呰⒈�?
                if (key_next_press && scan_done && (img_found_count > 3'd0)) begin
                    next_req_pending <= 1'b1;
                    prev_req         <= 1'b0;
                end

                if (key_prev_press && scan_done && (img_found_count > 3'd0)) begin
                    next_req_pending <= 1'b1;
                    prev_req         <= 1'b1;
                end

                // 閼奉亜濮╅幘顓熸杹瀵�?�?
                if (key_auto_press && scan_done && (img_found_count > 3'd1)) begin
                    auto_play_en <= ~auto_play_en;
                    auto_cnt     <= 32'd0;
                end

                // 閼奉亜濮╅幘顓熸�?1s 鐠佲剝鏆熼敍姘涧閺堝缍嬮崜宥嗙梾閺堝鍟撻崶鍙ユ崲閸斺剝妞傞幍宥堫吀�?
                if (scan_done && auto_play_en && display_valid && !load_busy && first_image_committed && (img_found_count > 3'd1)) begin
                    if (auto_tick)
                        auto_cnt <= 32'd0;
                    else
                        auto_cnt <= auto_cnt + 32'd1;
                end else begin
                    auto_cnt <= 32'd0;
                end

                // 妫ｆ牕娴橀懛顏勫З閸旂姾娴囬�?buffer0
                if (scan_done && !first_image_committed && bmp_ready && !load_busy && (img_found_count != 3'd0)) begin
                    load_idx         <= 3'd0;
                    load_sector      <= img_sector0;
                    pending_buf_idx  <= 2'd0;
                    write_buf_idx    <= 2'd0;
                    load_start_pulse <= 1'b1;
                    load_busy        <= 1'b1;
                    source_done_seen <= 1'b0;
                    write_done_seen  <= 1'b0;
                    src_started      <= 1'b0;
                    wr_fin_seen      <= 1'b0;
                    next_req_pending      <= 1'b0;
            prev_req              <= 1'b0;
            swap_pending          <= 1'b0;
                    auto_cnt         <= 32'd0;
                end
                // 閹靛濮╂稉瀣╃瀵姳绱崗鍫窗閸愭瑥鍩岄垾婊堟姜瑜版挸澧犻弰鍓с仛閳ユ繄娈戦崣锔跨閸?buffer
                else if (scan_done && bmp_ready && display_valid && !load_busy && !swap_pending && next_req_pending && (img_found_count != 3'd0)) begin
                    load_idx         <= prev_req ? idx_prev : idx_next;
                    load_sector      <= prev_req ? sec_prev : sec_next;
                    prev_req         <= 1'b0;
            swap_pending          <= 1'b0;
                    pending_buf_idx  <= next_buf_lut(disp_buf_idx, display_valid);
                    write_buf_idx    <= next_buf_lut(disp_buf_idx, display_valid);
                    load_start_pulse <= 1'b1;
                    load_busy        <= 1'b1;
                    source_done_seen <= 1'b0;
                    write_done_seen  <= 1'b0;
                    src_started      <= 1'b0;
                    wr_fin_seen      <= 1'b0;
                    next_req_pending      <= 1'b0;
            prev_req              <= 1'b0;
            swap_pending          <= 1'b0;
                    auto_cnt         <= 32'd0;
                end
                // 閼奉亜濮╅幘顓熸杹娑撳绔村鐙呯窗閸氬本鐗遍崘娆忓煂閳ユ粓娼ぐ鎾冲閺勫墽銇氶垾婵堟畱閸欙缚绔撮�?buffer
                else if (scan_done && bmp_ready && display_valid && !load_busy && !swap_pending && auto_play_en && auto_tick && (img_found_count > 3'd1)) begin
                    load_idx         <= idx_next;
                    load_sector      <= sec_next;
                    prev_req         <= 1'b0;
            swap_pending          <= 1'b0;
                    pending_buf_idx  <= next_buf_lut(disp_buf_idx, display_valid);
                    write_buf_idx    <= next_buf_lut(disp_buf_idx, display_valid);
                    load_start_pulse <= 1'b1;
                    load_busy        <= 1'b1;
                    source_done_seen <= 1'b0;
                    write_done_seen  <= 1'b0;
                    src_started      <= 1'b0;
                    wr_fin_seen      <= 1'b0;
                    auto_cnt         <= 32'd0;
                end
            end
        end
    end
end

bmp_read bmp_read_m0(
    .clk                    (clk),
    .rst                    (rst | load_abort),
    .ready                  (bmp_ready),

    .scan_start             (scan_start_pulse),
    .scan_start_sector      (SCAN_START_SECTOR),
    .scan_max_sector        (SCAN_MAX_SECTOR),
    .scan_target_count      (SCAN_TARGET_COUNT),
    .scan_done              (scan_done),
    .scan_found_valid       (scan_found_valid),
    .scan_found_sector      (scan_found_sector),
    .scan_found_total       (scan_found_total),

    .load_start             (load_start_pulse),
    .load_abort             (load_abort),
    .load_sector            (load_sector),

    .sd_init_done           (sd_init_done),
    .state_code             (state_code_i),
    .bmp_width              (bmp_width),
    .bmp_height             (bmp_height),
    .write_req              (write_req),
    .write_req_ack          (write_req_ack),
    .sd_sec_read            (sd_sec_read),
    .sd_sec_read_addr       (sd_sec_read_addr),
    .sd_sec_read_data       (sd_sec_read_data),
    .sd_sec_read_data_valid (sd_sec_read_data_valid),
    .sd_sec_read_end        (sd_sec_read_end),
    .bmp_data_wr_en         (bmp_data_wr_en),
    .bmp_data              (bmp_data),
    .o_bmp_w                (bmp_src_w),
    .o_bmp_h                (bmp_src_h)
);

// bilinear scaler: any source size -> 640x480
scaler_2line_v2 #(
    .MAXW                   (2048),
    .OW                     (640),
    .OH                     (480)
) u_scaler (
    .clk                    (clk),
    .rst                    (rst | load_abort),
    .s_sync                 (load_start_pulse),
    .s_valid                (bmp_data_wr_en),
    .s_data                 (bmp_data),
    .s_w                    (bmp_src_w),
    .s_h                    (bmp_src_h),
    .o_valid                (scaler_valid),
    .o_data                 (scaler_data),
    .o_done                 (scaler_done)
);

sd_card_top sd_card_top_m0(
    .clk                    (clk),
    .rst                    (rst | sd_abort),
    .SD_nCS                 (SD_nCS),
    .SD_DCLK                (SD_DCLK),
    .SD_MOSI                (SD_MOSI),
    .SD_MISO                (SD_MISO),
    .sd_init_done           (sd_init_done),
    .sd_sec_read            (sd_sec_read),
    .sd_sec_read_addr       (sd_sec_read_addr),
    .sd_sec_read_data       (sd_sec_read_data),
    .sd_sec_read_data_valid (sd_sec_read_data_valid),
    .sd_sec_read_end        (sd_sec_read_end),
    .sd_sec_write           (1'b0),
    .sd_sec_write_addr      (32'd0),
    .sd_sec_write_data      (),
    .sd_sec_write_data_req  (),
    .sd_sec_write_end       ()
);

key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (50)
) u_key_prev (
    .clk        (clk),
    .rst        (rst),
    .button_in  (key_prev),
    .press_pulse(key_prev_press)
);

reg [26:0] cover_hold;                       // 瑁呰浇缁撴潫鍚庡啀淇濇寔缁跨伅 0.7s
always @(posedge clk or posedge rst) begin
    if (rst)                    cover_hold <= 27'd0;
    else if (load_busy)         cover_hold <= COVER_CYCLES;   // 0.9s @100MHz
    else if (cover_hold != 27'd0) cover_hold <= cover_hold - 27'd1;
end
assign load_busy_o = load_busy | swap_pending | (cover_hold != 27'd0);

// one-clock pulse when a load is aborted; stretched for the mem_clk reset
reg [7:0] abort_stretch;
always @(posedge clk or posedge rst) begin
    if (rst)                        abort_stretch <= 8'd0;
    else if (load_abort)            abort_stretch <= 8'hFF;
    else if (abort_stretch != 8'd0) abort_stretch <= abort_stretch - 8'd1;
end
assign load_abort_o = (abort_stretch != 8'd0);


assign img_idx_o = disp_idx_r;
assign img_total_o = img_found_count;
assign bmp_w_o = disp_w_r;
assign bmp_h_o = disp_h_r;

endmodule

module key_press_debounce #(
    parameter integer CLK_FREQ_HZ = 100_000_000,
    parameter integer DEBOUNCE_MS = 20
)(
    input  wire clk,
    input  wire rst,
    input  wire button_in,    // 姒涙顓婚敍姘緱瀵�?1閿涘本瀵滄�?0
    output reg  press_pulse
);

localparam integer DEBOUNCE_CYCLES = (CLK_FREQ_HZ / 1000) * DEBOUNCE_MS;

reg button_sync0;
reg button_sync1;
reg button_stable;
reg [31:0] cnt;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        button_sync0  <= 1'b1;
        button_sync1  <= 1'b1;
        button_stable <= 1'b1;
        cnt           <= 32'd0;
        press_pulse   <= 1'b0;
    end else begin
        button_sync0 <= button_in;
        button_sync1 <= button_sync0;
        press_pulse  <= 1'b0;

        if (button_sync1 == button_stable) begin
            cnt <= 32'd0;
        end else begin
            if (cnt >= DEBOUNCE_CYCLES - 1) begin
                if (button_stable && !button_sync1)
                    press_pulse <= 1'b1;
                button_stable <= button_sync1;
                cnt           <= 32'd0;
            end else begin
                cnt <= cnt + 32'd1;
            end
        end
    end
end

endmodule































