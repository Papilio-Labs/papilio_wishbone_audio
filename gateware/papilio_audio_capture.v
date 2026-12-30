// papilio_audio_capture.v - audio capture buffer, PEAK and AVG statistics
//
// Captures up to 4096 samples (signed 16-bit, 48 kHz, 85 ms) of one source into block RAM
// so software can look at the audio without a speaker. Sources (CAP_CTRL bits 3:2):
//   0 mix     the mixer output, the same sample the PCM port carries (pcm_on does not matter)
//   1 SID     the SID core output, before the mixer
//   2 YM2149  the YM2149 core output, before the mixer
//   3 POKEY   the POKEY core output, before the mixer
// Every source is (18-bit unsigned value - mid-scale), top 16 bits, averaged over each
// 48 kHz window like the PCM port. The YM2149 and POKEY cores are unipolar, so their
// silence reads -32768; remove the average on the host.
//
// Registers (reg_adr = offset - 0x30), little-endian 16-bit pairs. A 16-bit bus read of the
// low byte address returns the pair; 8-bit reads return the byte.
//   0x0 CAP_CTRL    bit0 ARM (write 1: clear, wait for the trigger, capture; reads 0),
//                   bit1 trigger mode (0 immediate, 1 threshold), bits3:2 source
//   0x1 CAP_STATUS  bit0 ARMED (waiting for the trigger), bit1 CAPTURING, bit2 DONE,
//                   bit3 CLIP (limiter clipped the mix since the last PEAK read)
//   0x2,0x3 CAP_THRESH  signed 16-bit threshold (reset 0)
//   0x4,0x5 CAP_LEN     samples to capture, 1..4096 (reset 4096, 0 or more than 4096 = 4096)
//   0x6 CAP_PTR_RST write any value: read pointer back to sample 0 (reads 0)
//   0x7 CAP_DATA_LO / 0x8 CAP_DATA_HI  next sample. Read at 0x7: an 8-bit read gives the low
//                   byte (no advance); a 16-bit read gives the sample and advances by 1;
//                   a 32-bit read gives two samples {s[p+1], s[p]} and advances by 2.
//                   An 8-bit read of 0x8 gives the high byte and advances by 1.
//   0x9,0xA PEAK    largest |sample| of the selected source since the last read, 0..32768.
//                   Reading 0x9 returns the low byte (and the pair on a 16-bit read), latches
//                   the high byte for 0xA and clears the peak.
//   0xB,0xC AVG     mean |sample| over the last 4096 samples (85 ms), 0..32768. Reading 0xB
//                   latches the high byte for 0xC.
//
// The threshold trigger fires on the first sample that is >= CAP_THRESH after the one before
// was below it (the first sample after ARM counts as coming from below). That sample is
// stored as sample 0. PEAK and AVG run all the time on the selected source.
//
// License: GPL-3.0 (see library.json)

module papilio_audio_capture (
    input  wire        clk,
    input  wire        rst,                 // active high, synchronous

    input  wire        tick,                // window timing from papilio_audio_pcm
    input  wire [9:0]  n,
    input  wire [17:0] mix_avg,
    input  wire        mix_valid,
    input  wire        mix_clip,            // limiter clipped the mix (any clock)
    input  wire [17:0] sid_in,
    input  wire [17:0] ym_in,
    input  wire [17:0] pokey_in,

    // register port: wr / rd are one-clock strobes
    input  wire [3:0]  reg_adr,
    input  wire        wr,
    input  wire [15:0] wdata,
    input  wire [1:0]  wsel,                // byte lanes written: [0] low byte, [1] high byte
    input  wire        rd,
    input  wire [3:0]  rsel,                // byte lanes of the read (bus width)
    output reg  [31:0] rdata,               // combinational, valid for the current reg_adr
    output wire        busy                 // read data not settled yet: delay the ack
);
    // ----------------------------------------------------------- registers
    reg        trig_mode;
    reg [1:0]  source;
    reg [15:0] thresh;
    reg [15:0] len_raw;
    wire [12:0] len = (len_raw == 16'd0 || len_raw > 16'd4096) ? 13'd4096 : len_raw[12:0];

    reg [1:0]  state;                       // 0 idle, 1 armed, 2 capturing, 3 done
    reg [12:0] wptr;                        // samples written
    reg [11:0] rptr;                        // next sample to read
    reg        clip_sticky;
    reg        have_prev;                   // always true after the first armed sample

    wire arm  = wr & (reg_adr == 4'h0) & wdata[0] & wsel[0];
    wire ptr_rst = wr & (reg_adr == 4'h6);

    // ------------------------------------------------- source decimator
    wire [17:0] chip_sel = (source == 2'd1) ? sid_in : (source == 2'd2) ? ym_in : pokey_in;
    wire [17:0] chip_avg;
    wire        chip_valid;
    papilio_audio_decim u_dec (
        .clk(clk), .rst(rst), .tick(tick), .n(n), .x(chip_sel),
        .valid(chip_valid), .avg(chip_avg)
    );

    // The window that is running when the source changes averages the old and the new source,
    // and its divider result arrives after the next window starts: drop two windows.
    reg  [1:0]  skip;
    wire        smp_valid = ((source == 2'd0) ? mix_valid : chip_valid) && (skip == 2'd0);
    wire [17:0] smp_avg   = (source == 2'd0) ? mix_avg   : chip_avg;
    wire signed [15:0] smp = {~smp_avg[17], smp_avg[16:2]};

    // ---------------------------------------------------------- trigger
    reg signed [15:0] prev;
    wire signed [15:0] thr_s = thresh;
    wire crossed = (smp >= thr_s) && (!have_prev || (prev < thr_s));
    wire trig  = (state == 2'd1) && smp_valid && (!trig_mode || crossed);

    // -------------------------------------------------------------- RAM
    // Two banks (even and odd samples) of 2048 x 16 bits: 4 block RAMs, and a read of two
    // neighbouring samples in one clock.
    (* ram_style = "block" *)
    (* syn_ramstyle = "block_ram" *)
    reg [15:0] mem_e [0:2047];
    (* ram_style = "block" *)
    (* syn_ramstyle = "block_ram" *)
    reg [15:0] mem_o [0:2047];
    reg [15:0] q_e, q_o;

    wire        writing = (trig || (state == 2'd2 && smp_valid));
    wire [12:0] w_idx   = (state == 2'd1) ? 13'd0 : wptr;
    wire [10:0] w_addr  = w_idx[11:1];
    always @(posedge clk) begin
        if (writing && !w_idx[0]) mem_e[w_addr] <= smp;
        if (writing &&  w_idx[0]) mem_o[w_addr] <= smp;
    end
    // reading: sample p is in bank p[0] at address p[11:1]; for p odd the next sample is in
    // the even bank at address p[11:1] + 1
    wire [10:0] r_addr_o = rptr[11:1];
    wire [10:0] r_addr_e = rptr[0] ? (rptr[11:1] + 11'd1) : rptr[11:1];
    always @(posedge clk) begin
        q_e <= mem_e[r_addr_e];
        q_o <= mem_o[r_addr_o];
    end
    wire [15:0] s0 = rptr[0] ? q_o : q_e;       // sample rptr
    wire [15:0] s1 = rptr[0] ? q_e : q_o;       // sample rptr + 1

    // ---------------------------------------------------- control FSM
    always @(posedge clk) begin
        if (rst) begin
            trig_mode <= 1'b0; source <= 2'd0; thresh <= 16'd0; len_raw <= 16'd4096;
            state <= 2'd0; wptr <= 13'd0; rptr <= 12'd0; have_prev <= 1'b0; prev <= 16'sd0; skip <= 2'd0;
        end else begin
            if (wr) begin
                case (reg_adr)
                    4'h0: if (wsel[0]) begin trig_mode <= wdata[1]; source <= wdata[3:2]; end
                    4'h2: begin if (wsel[0]) thresh[7:0] <= wdata[7:0]; if (wsel[1]) thresh[15:8] <= wdata[15:8]; end
                    4'h3: if (wsel[0]) thresh[15:8] <= wdata[7:0];
                    4'h4: begin if (wsel[0]) len_raw[7:0] <= wdata[7:0]; if (wsel[1]) len_raw[15:8] <= wdata[15:8]; end
                    4'h5: if (wsel[0]) len_raw[15:8] <= wdata[7:0];
                    default: ;
                endcase
            end
            if (wr && reg_adr == 4'h0 && wsel[0] && wdata[3:2] != source) skip <= 2'd2;
            else if (skip != 2'd0 && ((source == 2'd0) ? mix_valid : chip_valid)) skip <= skip - 2'd1;
            if (arm) begin
                state <= 2'd1; wptr <= 13'd0; rptr <= 12'd0; have_prev <= 1'b0;
            end else begin
                if (ptr_rst) rptr <= 12'd0;
                else if (rd && reg_adr == 4'h7 && rsel[1]) rptr <= rptr + (rsel[3] ? 12'd2 : 12'd1);
                else if (rd && reg_adr == 4'h8) rptr <= rptr + 12'd1;

                if (state == 2'd1 && smp_valid) begin
                    prev <= smp; have_prev <= 1'b1;
                end
                if (trig) begin
                    wptr  <= 13'd1;
                    state <= (len == 13'd1) ? 2'd3 : 2'd2;
                end else if (state == 2'd2 && smp_valid) begin
                    wptr <= wptr + 13'd1;
                    if (wptr + 13'd1 >= len) state <= 2'd3;
                end
            end
        end
    end

    // read data settles two clocks after the read pointer changes
    reg [1:0] settle;
    reg [11:0] rptr_d;
    always @(posedge clk) begin
        rptr_d <= rptr;
        if (rst) settle <= 2'd0;
        else if (rptr != rptr_d || arm) settle <= 2'd2;
        else if (settle != 2'd0) settle <= settle - 2'd1;
    end
    assign busy = (settle != 2'd0) || (rptr != rptr_d);

    // ------------------------------------------------------ PEAK and AVG
    wire [15:0] abs_smp = smp[15] ? (~smp + 16'd1) : smp;       // -32768 -> 32768 (as unsigned)
    reg  [15:0] peak;
    reg  [7:0]  peak_hold, avg_hold;
    reg  [27:0] avg_sum;
    reg  [11:0] avg_cnt;
    reg  [15:0] avg_reg;
    wire peak_rd = rd && reg_adr == 4'h9;
    wire avg_rd  = rd && reg_adr == 4'hB;

    always @(posedge clk) begin
        if (rst) begin
            peak <= 16'd0; peak_hold <= 8'd0; avg_hold <= 8'd0;
            avg_sum <= 28'd0; avg_cnt <= 12'd0; avg_reg <= 16'd0; clip_sticky <= 1'b0;
        end else begin
            if (mix_clip) clip_sticky <= 1'b1;
            if (peak_rd) begin
                peak_hold <= peak[15:8];
                peak <= 16'd0;
                clip_sticky <= mix_clip;
            end else if (smp_valid && abs_smp > peak) peak <= abs_smp;
            if (avg_rd) avg_hold <= avg_reg[15:8];
            if (smp_valid) begin
                if (avg_cnt == 12'd4095) begin
                    avg_reg <= (avg_sum + abs_smp) >> 12;
                    avg_sum <= 28'd0;
                end else avg_sum <= avg_sum + abs_smp;
                avg_cnt <= avg_cnt + 12'd1;
            end
        end
    end

    // ----------------------------------------------------------- reads
    wire [7:0] status = {4'b0, clip_sticky, state == 2'd3, state == 2'd2, state == 2'd1};
    always @(*) begin
        rdata = 32'd0;
        case (reg_adr)
            4'h0: rdata[7:0] = {4'b0, source, trig_mode, 1'b0};
            4'h1: rdata[7:0] = status;
            4'h2: rdata[15:0] = thresh;
            4'h3: rdata[7:0]  = thresh[15:8];
            4'h4: rdata[15:0] = {3'b0, len};
            4'h5: rdata[7:0]  = {3'b0, len[12:8]};
            4'h7: rdata = {s1, s0};
            4'h8: rdata[7:0] = s0[15:8];
            4'h9: rdata[15:0] = peak;
            4'hA: rdata[7:0]  = peak_hold;
            4'hB: rdata[15:0] = avg_reg;
            4'hC: rdata[7:0]  = avg_hold;
            default: ;
        endcase
    end
endmodule
