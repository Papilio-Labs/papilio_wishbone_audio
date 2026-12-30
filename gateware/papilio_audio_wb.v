// papilio_audio_wb.v - Papilio audio: SID 6581 + YM2149 + POKEY + mixer + sigma-delta DAC,
//                      48 kHz PCM output and an audio capture buffer
//
// The canonical top module of papilio_wishbone_audio. It is one Wishbone slave
// with a 128-byte register window and a mono audio output. Put it in a slot of the
// Papilio Wishbone bus (default slot 2, base address 0x0200):
//
//   `SLOT_CONNECT(2, papilio_audio_wb, slot2_audio),
//       .AUDIO_T(AUDIO_T), .AUDIO_R1(AUDIO_R1)
//   );
//
// Register map (byte registers, offsets from the base address; the bus carries
// the value in the low byte of the data word, so use 8-bit accesses):
//
//   0x00-0x1F  SID 6581    (registers 0x00-0x18 are the SID registers, see the
//                           gateware README; 0x19-0x1C paddle/osc3/env3 read-only)
//   0x20-0x2F  YM2149      (registers 0x0-0xD; 0x2E-0x2F read 0)
//   0x30-0x3C  audio capture (papilio_audio_capture: CAP_CTRL, CAP_STATUS, CAP_THRESH,
//              CAP_LEN, CAP_PTR_RST, CAP_DATA, PEAK, AVG; see the gateware README)
//   0x3D-0x3F  reserved    (read as 0, writes ignored)
//   0x40-0x4F  POKEY       (registers 0x0-0xF: AUDF1/AUDC1 ... AUDF4/AUDC4, AUDCTL 0x8, RANDOM read at 0xA)
//   0x50-0x5F  reserved    (read as 0, writes ignored)
//   0x60       mixer CONTROL    bit0 enable, bit1 SID on, bit2 YM on, bit3 POKEY on, bit7 mute (reset 0x0F)
//   0x61       mixer MASTER volume                                               (reset 0xFF)
//   0x62       mixer SID volume                                                  (reset 0xFF)
//   0x63       mixer YM volume                                                   (reset 0xFF)
//   0x64       mixer POKEY volume                                                (reset 0xFF)
//   0x65       mixer STATUS (read only) bit0 mixer output on, bit1 SID on, bit2 YM on, bit3 POKEY on
//   0x66       LEVEL (read only) peak-to-peak size of the mixed signal over the last
//              window of 2^18 bus clocks (9.7 ms), 0-255. 0 = silence, so software can
//              check that a tone really reaches the output without a speaker.
//   0x67       MIXCFG bit0 unity gain (1, >>8) or half gain (0, >>9, the 0.2 level),
//                      bits2:1 SID boost x1/x2/x4/x8, bit4 jack output on,
//                      bit5 PCM output on (off sends zeros, pcm_valid keeps running).
//                      Reset 0x31.
//   0x70       ID, reads 0xA1
//   0x71       gateware version, reads 0x02
//
// PCM port (for the HDMI audio): pcm_l and pcm_r are the mixed signal as signed 16-bit
// samples, mono (L = R), pcm_valid is a one-clock strobe at 48 kHz on average in the 27 MHz
// bus clock domain. See papilio_audio_pcm.v and the gateware README.
//
// The bus clock must be 27 MHz (the RetroCade clock). The SID core needs a 1 MHz
// clock, made here by dividing the bus clock by 27.
//
// License: GPL-3.0 (see library.json). The SID cores carry their own notices.

module papilio_audio_wb (
    input  wire        clk,
    input  wire        rst,                  // active high

    input  wire [15:0] wb_adr_i,             // byte address, only [6:0] is used
    input  wire [31:0] wb_dat_i,
    output reg  [31:0] wb_dat_o,
    input  wire [3:0]  wb_sel_i,
    input  wire        wb_we_i,
    input  wire        wb_cyc_i,
    input  wire        wb_stb_i,
    output wire        wb_ack_o,

    output wire        AUDIO_T,              // audio jack tip (mono, same as ring)
    output wire        AUDIO_R1,             // audio jack ring

    output wire signed [15:0] pcm_l,         // 48 kHz PCM of the mix, signed, mono (L = R)
    output wire signed [15:0] pcm_r,
    output wire        pcm_valid             // one-clock strobe, 27 MHz domain, 48 kHz average
);
    // Bus clock in MHz. The RetroCade bus clock is 27 MHz. The YM2149 core has the
    // same number as the default of its CLK_FREQ_MHZ generic (GHDL turns generics
    // into constants, so it cannot be set from here): change both for another clock.
    localparam CLK_FREQ_MHZ = 27;

    // ---------------------------------------------------------------- decode
    wire        req     = wb_cyc_i & wb_stb_i;
    wire [1:0]  area    = wb_adr_i[6:5];
    wire        sel_sid = req & (area == 2'b00);
    wire        sel_ym  = req & (wb_adr_i[6:4] == 3'b010);
    wire        sel_pokey = req & (wb_adr_i[6:4] == 3'b100);
    wire        sel_mix = req & (wb_adr_i[6:4] == 3'b110);
    wire        sel_cap = req & (wb_adr_i[6:4] == 3'b011);
    wire [7:0]  wdata   = wb_dat_i[7:0];

    // Single-cycle acknowledge for everything except the SID, which has its own.
    // The capture registers wait (no ack) while the RAM read data settles after a pointer step.
    reg         ack_q;
    wire        sid_ack;
    wire        cap_busy;
    wire        ack_set = req & ~sel_sid & ~ack_q & ~(sel_cap & cap_busy);
    always @(posedge clk) begin
        if (rst) ack_q <= 1'b0;
        else     ack_q <= ack_set;
    end
    assign wb_ack_o = sel_sid ? sid_ack : ack_q;
    wire wr_strobe  = req & wb_we_i & ~ack_q;   // first cycle of a request

    // ------------------------------------------------------------ 1 MHz clock
    reg [7:0] div;
    reg       clk_1mhz_r;
    wire      clk_1mhz;
    always @(posedge clk) begin
        if (rst) begin
            div      <= 8'd0;
            clk_1mhz_r <= 1'b0;
        end else begin
            div <= (div == CLK_FREQ_MHZ - 1) ? 8'd0 : div + 8'd1;
            clk_1mhz_r <= (div < (CLK_FREQ_MHZ / 2));
        end
    end

    // Global clock buffer: a fabric-routed divided clock skews and breaks hold timing
    // once the audio core shares the device with other designs.
    BUFG u_bufg_1mhz (.I(clk_1mhz_r), .O(clk_1mhz));

    // -------------------------------------------------------------------- SID
    wire [7:0]  sid_dat;
    wire [17:0] sid_audio;
    wb_sid6581_simple u_sid (
        .wb_clk_i   (clk),
        .wb_rst_i   (rst),
        .wb_adr_i   (wb_adr_i[4:0]),
        .wb_dat_i   (wdata),
        .wb_dat_o   (sid_dat),
        .wb_we_i    (wb_we_i),
        .wb_cyc_i   (sel_sid),
        .wb_stb_i   (sel_sid),
        .wb_ack_o   (sid_ack),
        .clk_1mhz   (clk_1mhz),
        .audio_data (sid_audio)
    );

    // ----------------------------------------------------------------- YM2149
    wire [7:0]  ym_dat;
    wire [17:0] ym_audio;
    wire        ym_ack_unused;
    wb_ym2149_simple u_ym (
        .wb_clk_i   (clk),
        .wb_rst_i   (rst),
        .wb_adr_i   (wb_adr_i[4:0]),
        .wb_dat_i   (wdata),
        .wb_dat_o   (ym_dat),
        .wb_cyc_i   (sel_ym),
        .wb_stb_i   (sel_ym),
        .wb_we_i    (wb_we_i & wr_strobe & sel_ym),
        .wb_ack_o   (ym_ack_unused),
        .audio_data (ym_audio)
    );

    // ------------------------------------------------------------------ POKEY
    wire [7:0]  pokey_dat;
    wire [17:0] pokey_audio;
    wire        pokey_ack_unused;
    wb_pokey_simple u_pokey (
        .wb_clk_i   (clk),
        .wb_rst_i   (rst),
        .wb_adr_i   (wb_adr_i[4:0]),
        .wb_dat_i   (wdata),
        .wb_dat_o   (pokey_dat),
        .wb_we_i    (wb_we_i & wr_strobe & sel_pokey),
        .wb_cyc_i   (sel_pokey),
        .wb_stb_i   (sel_pokey),
        .wb_ack_o   (pokey_ack_unused),
        .audio_data (pokey_audio)
    );

    // ------------------------------------------------------------------ mixer
    reg [7:0] mix_ctrl, mix_master, mix_vol_sid, mix_vol_ym, mix_vol_pokey, mix_cfg;
    always @(posedge clk) begin
        if (rst) begin
            mix_ctrl    <= 8'h0F;
            mix_master  <= 8'hFF;
            mix_vol_sid <= 8'hFF;
            mix_vol_ym  <= 8'hFF;
            mix_vol_pokey <= 8'hFF;
            mix_cfg     <= 8'h39;
        end else if (sel_mix & wr_strobe & wb_sel_i[0]) begin
            case (wb_adr_i[3:0])
                4'h0: mix_ctrl    <= wdata;
                4'h1: mix_master  <= wdata;
                4'h2: mix_vol_sid <= wdata;
                4'h3: mix_vol_ym  <= wdata;
                4'h4: mix_vol_pokey <= wdata;
                4'h7: mix_cfg     <= wdata & 8'h3F;      // bits 6 and 7 are not used
                default: ;
            endcase
        end
    end

    wire        gain_unity = mix_cfg[0];
    wire [1:0]  sid_boost  = mix_cfg[2:1];
    wire        dc_remove  = mix_cfg[3];
    wire        jack_on    = mix_cfg[4];
    wire        pcm_on     = mix_cfg[5];

    wire [17:0] mixed;
    wire [17:0] sid_ac, ym_ac, pokey_ac;
    wire        mix_clip;
    papilio_audio_mixer u_mix (
        .clk(clk), .rst(rst),
        .a_in(sid_audio), .b_in(ym_audio), .c_in(pokey_audio),
        .ctrl(mix_ctrl), .master(mix_master),
        .vol_a(mix_vol_sid), .vol_b(mix_vol_ym), .vol_c(mix_vol_pokey),
        .unity(gain_unity), .a_boost(sid_boost), .dcrm(dc_remove),
        .a_ac(sid_ac), .b_ac(ym_ac), .c_ac(pokey_ac),
        .out(mixed), .clip(mix_clip)
    );

    // Level meter: peak-to-peak of the mixed signal over windows of 2^18 clocks.
    reg [17:0] win;
    reg [17:0] lvl_min, lvl_max;
    reg [7:0]  level;
    always @(posedge clk) begin
        if (rst) begin
            win <= 18'd0; lvl_min <= 18'h3FFFF; lvl_max <= 18'd0; level <= 8'd0;
        end else begin
            win <= win + 18'd1;
            if (win == 18'h3FFFF) begin
                level   <= (lvl_max >= lvl_min) ? (lvl_max - lvl_min) >> 10 : 8'd0;
                lvl_min <= mixed;
                lvl_max <= mixed;
            end else begin
                if (mixed < lvl_min) lvl_min <= mixed;
                if (mixed > lvl_max) lvl_max <= mixed;
            end
        end
    end

    // 48 kHz PCM output and the capture buffer
    wire        pcm_tick, mix_avg_valid;
    wire [9:0]  pcm_n;
    wire [17:0] mix_avg;
    papilio_audio_pcm u_pcm (
        .clk(clk), .rst(rst), .mix_in(mixed), .pcm_on(pcm_on),
        .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_valid(pcm_valid),
        .tick(pcm_tick), .n(pcm_n), .mix_avg(mix_avg), .mix_avg_valid(mix_avg_valid)
    );

    wire [31:0] cap_rdata;
    reg  [31:0] cap_q;
    papilio_audio_capture u_cap (
        .clk(clk), .rst(rst),
        .tick(pcm_tick), .n(pcm_n), .mix_avg(mix_avg), .mix_valid(mix_avg_valid), .mix_clip(mix_clip),
        .sid_in(dc_remove ? sid_ac : sid_audio), .ym_in(dc_remove ? ym_ac : ym_audio), .pokey_in(dc_remove ? pokey_ac : pokey_audio),
        .reg_adr(wb_adr_i[3:0]),
        .wr(ack_set & sel_cap & wb_we_i), .wdata(wb_dat_i[15:0]), .wsel(wb_sel_i[1:0]),
        .rd(ack_set & sel_cap & ~wb_we_i), .rsel(wb_sel_i),
        .rdata(cap_rdata), .busy(cap_busy)
    );
    always @(posedge clk) if (ack_set & sel_cap) cap_q <= cap_rdata;

    wire dac;
    papilio_audio_dac #(.BITS(18)) u_dac (.clk(clk), .rst(rst), .data_in(jack_on ? mixed : 18'h20000), .dac_out(dac));
    assign AUDIO_T  = dac;
    assign AUDIO_R1 = dac;

    // -------------------------------------------------------------- read mux
    always @(*) begin
        wb_dat_o = 32'd0;
        if (area == 2'b00)                 wb_dat_o[7:0] = sid_dat;
        else if (wb_adr_i[6:4] == 3'b010)  wb_dat_o[7:0] = ym_dat;
        else if (wb_adr_i[6:4] == 3'b100)  wb_dat_o[7:0] = pokey_dat;
        else if (wb_adr_i[6:4] == 3'b011)  wb_dat_o = cap_q;
        else if (wb_adr_i[6:4] == 3'b110) begin
            case (wb_adr_i[3:0])
                4'h0: wb_dat_o[7:0] = mix_ctrl;
                4'h1: wb_dat_o[7:0] = mix_master;
                4'h2: wb_dat_o[7:0] = mix_vol_sid;
                4'h3: wb_dat_o[7:0] = mix_vol_ym;
                4'h4: wb_dat_o[7:0] = mix_vol_pokey;
                4'h5: wb_dat_o[7:0] = {4'b0, mix_ctrl[3], mix_ctrl[2], mix_ctrl[1], mix_ctrl[0] & ~mix_ctrl[7]};
                4'h6: wb_dat_o[7:0] = level;
                4'h7: wb_dat_o[7:0] = mix_cfg;
                default: ;
            endcase
        end else if (wb_adr_i[6:4] == 3'b111) begin
            case (wb_adr_i[3:0])
                4'h0: wb_dat_o[7:0] = 8'hA1;
                4'h1: wb_dat_o[7:0] = 8'h02;
                default: ;
            endcase
        end
    end
endmodule
