`timescale 1ns/100ps
// System test of papilio_audio_wb: bus accesses in; SID, YM2149 and POKEY audio, gain, PCM port and
// capture buffer out.
// The SID and YM2149 VHDL cores are converted to Verilog by run_all_sims.py (GHDL).
module tb_papilio_audio_wb;
    reg clk = 0;
    always #18.518 clk = ~clk;                  // 27 MHz
    reg rst = 1;

    reg  [15:0] adr = 0;
    reg  [31:0] dat = 0;
    wire [31:0] dat_o;
    reg         we = 0, cyc = 0, stb = 0;
    reg  [3:0]  sel = 4'b0001;
    wire        ack, aud_t, aud_r;
    integer errors = 0;

    // Watchdog: a hung testbench ends as a failure instead of running forever.
    initial begin
        #2000000000;
        $display("FAIL tb_papilio_audio_wb: watchdog timeout");
        $finish;
    end
    integer k;

    papilio_audio_wb dut (
        .clk(clk), .rst(rst), .wb_adr_i(adr), .wb_dat_i(dat), .wb_dat_o(dat_o),
        .wb_sel_i(sel), .wb_we_i(we), .wb_cyc_i(cyc), .wb_stb_i(stb), .wb_ack_o(ack),
        .AUDIO_T(aud_t), .AUDIO_R1(aud_r));

    integer timeout;
    task wb_write(input [15:0] a, input [7:0] d);
        begin
            @(posedge clk); #1;
            adr = a; dat = {24'd0, d}; we = 1; cyc = 1; stb = 1;
            @(posedge clk); #1;
            timeout = 0;
            while (ack !== 1'b1 && timeout < 1000) begin @(posedge clk); #1; timeout = timeout + 1; end
            if (ack !== 1'b1) begin
                $display("FAIL no ACK for write @0x%04x", a);
                errors = errors + 1;
            end
            cyc = 0; stb = 0; we = 0;
        end
    endtask

    reg [7:0] rdata;
    task wb_read(input [15:0] a);
        begin
            @(posedge clk); #1;
            adr = a; we = 0; cyc = 1; stb = 1;
            @(posedge clk); #1;
            timeout = 0;
            while (ack !== 1'b1 && timeout < 1000) begin @(posedge clk); #1; timeout = timeout + 1; end
            if (ack !== 1'b1) begin
                $display("FAIL no ACK for read @0x%04x", a);
                errors = errors + 1;
            end
            rdata = dat_o[7:0];
            cyc = 0; stb = 0;
        end
    endtask

    task expect8(input [511:0] name, input [15:0] a, input [7:0] want);
        begin
            wb_read(a);
            if (rdata !== want) begin
                $display("FAIL %0s @0x%04x: got 0x%02x want 0x%02x", name, a, rdata, want);
                errors = errors + 1;
            end else $display("ok   %0s @0x%04x = 0x%02x", name, a, rdata);
        end
    endtask

    // ---- measure an 18-bit unsigned signal: min, max and upward crossings of mid
    reg [17:0] sig;
    integer ncross, vmin, vmax, mid;
    reg prev_above;
    function [17:0] pick(input integer which);              // 0 SID, 1 YM, 2 POKEY, 3 mixer output
        pick = (which == 3) ? dut.mixed : (which == 2) ? dut.pokey_audio : which ? dut.ym_audio : dut.sid_audio;
    endfunction
    task measure(input integer which, input integer ms);   // which: 0 SID, 1 YM, 2 POKEY, 3 mixed
        integer n, t;
        begin
            repeat (16) @(posedge clk);          // a new setting needs the pipeline of the mixer to flush
            vmin = 262143; vmax = 0; ncross = 0;
            // first pass: range (ms/2), second pass: crossings of the mid level
            for (t = 0; t < ms * 27000 / 2; t = t + 1) begin
                @(posedge clk);
                sig = pick(which);
                if (sig < vmin) vmin = sig;
                if (sig > vmax) vmax = sig;
            end
            mid = (vmin + vmax) / 2; prev_above = (sig > mid);
            for (t = 0; t < ms * 27000 / 2; t = t + 1) begin
                @(posedge clk);
                sig = pick(which);
                if (sig > mid && !prev_above) ncross = ncross + 1;
                prev_above = (sig > mid);
            end
        end
    endtask

    // ---- 16-bit and 32-bit reads (the bridge sets the byte select from the width)
    reg [31:0] rdata32;
    task wb_read_wide(input [15:0] a, input [3:0] width_sel);
        begin
            sel = width_sel;
            @(posedge clk); #1;
            adr = a; we = 0; cyc = 1; stb = 1;
            @(posedge clk); #1;
            timeout = 0;
            while (ack !== 1'b1 && timeout < 1000) begin @(posedge clk); #1; timeout = timeout + 1; end
            if (ack !== 1'b1) begin $display("FAIL no ACK for wide read @0x%04x", a); errors = errors + 1; end
            rdata32 = dat_o;
            cyc = 0; stb = 0; sel = 4'b0001;
        end
    endtask

    // ---- PCM port: min, max and rising crossings of the mean of pcm_l taken on pcm_valid
    integer pcm_min, pcm_max, pcm_cross, pcm_n, pcm_bad;
    reg signed [15:0] pcm_prev;
    integer pcm_buf [0:2047];
    task measure_pcm(input integer ms);
        integer t, j;
        integer psum, pmean;
        begin
            pcm_min = 32767; pcm_max = -32768; pcm_cross = 0; pcm_n = 0; pcm_bad = 0;
            for (t = 0; t < ms * 27000; t = t + 1) begin
                @(posedge clk);
                if (dut.pcm_valid) begin
                    if (pcm_n < 2048) pcm_buf[pcm_n] = dut.pcm_l;
                    pcm_n = pcm_n + 1;
                    // the first sample is the average of a window that began before the measurement: skip it
                    if (pcm_n > 1 && dut.pcm_l < pcm_min) pcm_min = dut.pcm_l;
                    if (pcm_n > 1 && dut.pcm_l > pcm_max) pcm_max = dut.pcm_l;
                    if (dut.pcm_l !== dut.pcm_r) pcm_bad = pcm_bad + 1;
                end
            end
            psum = 0;
            for (j = 0; j < pcm_n && j < 2048; j = j + 1) psum = psum + pcm_buf[j];
            pmean = psum / pcm_n;
            for (j = 1; j < pcm_n && j < 2048; j = j + 1)
                if (pcm_buf[j-1] < pmean && pcm_buf[j] >= pmean) pcm_cross = pcm_cross + 1;
        end
    endtask

    // ---- capture over the bus: source (0 mix, 1 SID, 2 YM, 3 POKEY), 1024 samples, immediate,
    //      then read with 32-bit reads: min, max, rising zero crossings of the signal around its mean
    integer cap_min, cap_max, cap_cross, cap_zero, cap_mean;
    integer cap_buf [0:1023];
    task capture_bus(input integer source);
        integer j, polls;
        reg signed [15:0] sa, sb;
        integer mean, sumv;
        begin
            wb_write(16'h0234, 8'h00); wb_write(16'h0235, 8'h04);          // CAP_LEN = 1024
            wb_write(16'h0230, 8'h01 | (source << 2));                      // ARM, immediate, source
            polls = 0; rdata = 0;
            while (!rdata[2] && polls < 400) begin
                repeat (27000) @(posedge clk);
                wb_read(16'h0231); polls = polls + 1;
            end
            if (!rdata[2]) begin $display("FAIL capture did not finish"); errors = errors + 1; end
            wb_write(16'h0236, 8'h00);                                      // CAP_PTR_RST
            for (j = 0; j < 512; j = j + 1) begin
                wb_read_wide(16'h0237, 4'b1111);
                sa = rdata32[15:0]; sb = rdata32[31:16];
                cap_buf[2*j] = sa; cap_buf[2*j+1] = sb;
            end
            sumv = 0; cap_zero = 0;
            for (j = 0; j < 1024; j = j + 1) begin sumv = sumv + cap_buf[j]; if (cap_buf[j] == 0) cap_zero = cap_zero + 1; end
            mean = sumv / 1024; cap_mean = mean;
            cap_min = 32767; cap_max = -32768; cap_cross = 0;
            for (j = 0; j < 1024; j = j + 1) begin
                if (cap_buf[j] < cap_min) cap_min = cap_buf[j];
                if (cap_buf[j] > cap_max) cap_max = cap_buf[j];
                if (j > 0 && cap_buf[j-1] < mean && cap_buf[j] >= mean) cap_cross = cap_cross + 1;
            end
        end
    endtask

    integer span_unity, span_half, span_pcm, peak16;
    integer q;
    initial begin
        repeat (8) @(posedge clk); rst = 0;
        repeat (8) @(posedge clk);

        // --- identification and reset values of the mixer
        expect8("ID", 16'h0070, 8'hA1);
        expect8("version",        16'h0071, 8'h02);
        expect8("MIXCFG reset",   16'h0067, 8'h39);
        wb_write(16'h0067, 8'hFF);
        expect8("MIXCFG keeps only bits 0 to 5", 16'h0067, 8'h3F);
        wb_write(16'h0067, 8'h39);
        expect8("CAP_CTRL reset", 16'h0030, 8'h00);
        expect8("CAP_STATUS reset", 16'h0031, 8'h00);
        expect8("CAP_LEN reset low byte", 16'h0034, 8'h00);
        expect8("CAP_LEN reset high byte", 16'h0035, 8'h10);
        expect8("reserved 0x3D", 16'h003D, 8'h00);
        expect8("reserved 0x3F", 16'h003F, 8'h00);
        expect8("reserved 0x68", 16'h0068, 8'h00);
        expect8("mixer control",  16'h0060, 8'h0F);
        expect8("mixer master",   16'h0061, 8'hFF);
        expect8("reserved", 16'h0050, 8'h00);
        wb_write(16'h0063, 8'h55);
        expect8("mixer ym volume", 16'h0063, 8'h55);
        wb_write(16'h0063, 8'hFF);
        expect8("mixer status",   16'h0065, 8'h0F);
        // The base address of the slot does not matter: address 0x0200 + offset works the same
        expect8("ID via slot 2",  16'h0270, 8'hA1);

        // --- silence at the reset volumes (master 255, all volumes 255) is 0 in the PCM port
        // (0.3.0: -255 counts)
        measure_pcm(3);
        if (pcm_n < 100 || pcm_min !== 0 || pcm_max !== 0) begin
            $display("FAIL PCM silence at master 255: %0d samples, range %0d..%0d, want 0..0", pcm_n, pcm_min, pcm_max); errors = errors + 1; end
        else $display("ok   PCM silence at master 255 is 0 (%0d samples)", pcm_n);

        // --- SID: sawtooth, voice 1, A4 (440 Hz = 7382 = 0x1CD6 at 1 MHz)
        // A real driver clears every SID register first (the filter registers have no
        // reset value in the core, so they stay unknown in simulation until written).
        for (k = 0; k < 25; k = k + 1) wb_write(16'h0200 + k, 8'h00);
        wb_write(16'h0200 + 16'h18, 8'h0F);   // volume 15
        wb_write(16'h0200 + 16'h05, 8'h00);   // attack/decay 0
        wb_write(16'h0200 + 16'h06, 8'hF0);   // sustain 15, release 0
        wb_write(16'h0200 + 16'h00, 8'hD6);
        wb_write(16'h0200 + 16'h01, 8'h1C);
        wb_write(16'h0200 + 16'h04, 8'h21);   // sawtooth + gate
        repeat (27000 * 3) @(posedge clk);    // 3 ms: let the attack finish
        measure(0, 24);
        $display("SID: range %0d..%0d, %0d crossings in 12 ms (440 Hz = ~5.3)", vmin, vmax, ncross);
        if ((vmax - vmin) < 20000) begin $display("FAIL SID output does not move"); errors = errors + 1; end
        if (ncross < 4 || ncross > 7) begin $display("FAIL SID pitch"); errors = errors + 1; end
        wb_read(16'h0266);
        $display("SID level register = %0d", rdata);
        if ((^rdata === 1'bx) || (rdata < 10)) begin $display("FAIL level register with SID playing"); errors = errors + 1; end

        // --- gain: unity (reset) against half gain, and the SID boost
        repeat (27000 * 100) @(posedge clk);  // 100 ms: the SID DC tracker settles
        measure(3, 12); span_unity = vmax - vmin;
        wb_write(16'h0067, 8'h30);            // half gain
        measure(3, 12); span_half = vmax - vmin;
        $display("mixer output swing with the SID at volume 15: unity %0d, half gain %0d", span_unity, span_half);
        if (span_half < 2000) begin $display("FAIL mixer swing too small to compare"); errors = errors + 1; end
        if (span_unity < span_half * 19 / 10 || span_unity > span_half * 21 / 10) begin
            $display("FAIL unity gain is not twice the half gain"); errors = errors + 1; end
        else $display("ok   unity gain is twice the half gain");
        wb_write(16'h0067, 8'h32);            // half gain, boost x2: back to the unity swing
        measure(3, 12);
        if ((vmax - vmin) < span_unity * 19 / 20 || (vmax - vmin) > span_unity * 21 / 20) begin
            $display("FAIL SID boost x2 at half gain gives %0d, want about %0d", vmax - vmin, span_unity); errors = errors + 1; end
        else $display("ok   SID boost x2 (swing %0d)", vmax - vmin);
        wb_write(16'h0067, 8'h33);            // unity, boost x2: twice the unity swing (if it fits)
        measure(3, 12);
        $display("unity, boost x2: swing %0d (twice unity = %0d)", vmax - vmin, 2 * span_unity);
        if (2 * span_unity < 250000) begin
            if ((vmax - vmin) < span_unity * 19 / 10 || (vmax - vmin) > span_unity * 21 / 10) begin
                $display("FAIL SID boost x2 at unity"); errors = errors + 1; end
            else $display("ok   SID boost x2 at unity");
        end
        wb_write(16'h0067, 8'h37);            // unity, boost x8: the limiter clips, never wraps
        measure(3, 12);
        $display("unity, boost x8: range %0d..%0d", vmin, vmax);
        if (vmax > 131072 + 131071 * 255 / 256 + 2 || vmin > vmax) begin $display("FAIL mixer output wrapped"); errors = errors + 1; end
        wb_read(16'h0231);
        if (!rdata[3]) begin $display("FAIL CLIP status bit not set after a clipping mix"); errors = errors + 1; end
        else $display("ok   CAP_STATUS CLIP bit set by the limiter");
        wb_write(16'h0067, 8'h39);            // back to the reset value

        // --- PCM port: the SID tone as 48 kHz samples
        $display("re-measured mixer swing (unity, boost x1): %0d", span_unity);
        measure_pcm(24);
        $display("PCM: %0d samples in 24 ms (1152), range %0d..%0d, %0d rising crossings (440 Hz = ~10.6)", pcm_n, pcm_min, pcm_max, pcm_cross);
        if (pcm_n < 1150 || pcm_n > 1154) begin $display("FAIL PCM sample count"); errors = errors + 1; end
        if (pcm_cross < 9 || pcm_cross > 12) begin $display("FAIL PCM pitch"); errors = errors + 1; end
        span_pcm = pcm_max - pcm_min;
        if (span_pcm < span_unity / 4 * 9 / 10 || span_pcm > span_unity / 4 * 11 / 10) begin
            $display("FAIL PCM swing %0d, want about %0d (mixer swing / 4)", span_pcm, span_unity / 4); errors = errors + 1; end
        else $display("ok   PCM swing %0d = mixer swing %0d / 4", span_pcm, span_unity);
        if (pcm_bad != 0) begin $display("FAIL pcm_l != pcm_r"); errors = errors + 1; end

        // --- capture over the bus: SID, then the mix
        wb_read_wide(16'h0239, 4'b0011);        // PEAK: clear
        capture_bus(1);
        $display("capture SID: range %0d..%0d, %0d rising crossings in 21.3 ms (440 Hz = ~9.4), %0d zero samples", cap_min, cap_max, cap_cross, cap_zero);
        if (cap_cross < 8 || cap_cross > 11) begin $display("FAIL SID capture pitch"); errors = errors + 1; end
        if ((cap_max - cap_min) < 2000) begin $display("FAIL SID capture does not move"); errors = errors + 1; end
        capture_bus(0);
        $display("capture mix: range %0d..%0d, %0d rising crossings", cap_min, cap_max, cap_cross);
        if (cap_cross < 8 || cap_cross > 11) begin $display("FAIL mix capture pitch"); errors = errors + 1; end
        if ((cap_max - cap_min) < span_pcm * 8 / 10) begin $display("FAIL mix capture swing"); errors = errors + 1; end
        wb_read_wide(16'h0239, 4'b0011);        // PEAK of the mix since the clear
        peak16 = rdata32[15:0];
        $display("PEAK = %0d", peak16);
        if (peak16 < 500 || peak16 > 32768) begin $display("FAIL PEAK register"); errors = errors + 1; end
        wb_write(16'h0230, 8'h00);

        wb_write(16'h0200 + 16'h04, 8'h20);   // gate off
        wb_write(16'h0200 + 16'h18, 8'h00);

        // --- YM2149: tone A, period 256 (2 MHz clock: 488 Hz), full volume
        wb_write(16'h0220 + 16'h07, 8'h3E);   // tone A on, everything else off
        wb_write(16'h0220 + 16'h08, 8'h0F);
        wb_write(16'h0220 + 16'h00, 8'h00);
        wb_write(16'h0220 + 16'h01, 8'h01);
        expect8("YM period lo", 16'h0220, 8'h00);
        expect8("YM period hi", 16'h0221, 8'h01);
        expect8("YM mixer",     16'h0227, 8'h3E);
        repeat (27000 * 2) @(posedge clk);
        measure(1, 24);
        $display("YM2149: range %0d..%0d, %0d crossings in 12 ms (488 Hz = ~5.9)", vmin, vmax, ncross);
        if ((vmax - vmin) < 20000) begin $display("FAIL YM output does not move"); errors = errors + 1; end
        if (ncross < 5 || ncross > 8) begin $display("FAIL YM pitch"); errors = errors + 1; end

        capture_bus(2);
        $display("capture YM2149: range %0d..%0d, %0d rising crossings in 21.3 ms (488 Hz = ~10.4)", cap_min, cap_max, cap_cross);
        if (cap_cross < 9 || cap_cross > 12) begin $display("FAIL YM2149 capture pitch"); errors = errors + 1; end
        if ((cap_max - cap_min) < 5000) begin $display("FAIL YM2149 capture does not move"); errors = errors + 1; end
        $display("capture YM2149: mean %0d (DC removed: close to 0, the raw chip would read about -16000)", cap_mean);
        if (cap_mean > 3000 || cap_mean < -3000) begin $display("FAIL YM2149 capture still has its DC (mean %0d)", cap_mean); errors = errors + 1; end
        else $display("ok   YM2149 capture is centred (mean %0d)", cap_mean);
        wb_read(16'h0266);
        $display("YM2149 level register = %0d", rdata);
        if ((^rdata === 1'bx) || (rdata < 10)) begin $display("FAIL level register with YM2149 playing"); errors = errors + 1; end

        // --- POKEY: channel 1 pure tone, divider 71 = 64 kHz / (2 * 72) = 444 Hz (silence the others first)
        wb_write(16'h0220 + 16'h08, 8'h00);   // YM channel A volume 0
        wb_write(16'h0240 + 16'h08, 8'h00);   // AUDCTL
        wb_write(16'h0240 + 16'h00, 8'd71);   // AUDF1
        wb_write(16'h0240 + 16'h01, 8'hAF);   // AUDC1: pure tone, volume 15
        repeat (27000 * 2) @(posedge clk);
        measure(2, 24);
        $display("POKEY: range %0d..%0d, %0d crossings in 12 ms (444 Hz = ~5.3)", vmin, vmax, ncross);
        if ((vmax - vmin) < 20000) begin $display("FAIL POKEY output does not move"); errors = errors + 1; end
        if (ncross < 4 || ncross > 7) begin $display("FAIL POKEY pitch"); errors = errors + 1; end
        capture_bus(3);
        $display("capture POKEY: range %0d..%0d, %0d rising crossings in 21.3 ms (444 Hz = ~9.5)", cap_min, cap_max, cap_cross);
        if (cap_cross < 8 || cap_cross > 11) begin $display("FAIL POKEY capture pitch"); errors = errors + 1; end
        if ((cap_max - cap_min) < 5000) begin $display("FAIL POKEY capture does not move"); errors = errors + 1; end
        $display("capture POKEY: mean %0d", cap_mean);
        if (cap_mean > 3000 || cap_mean < -3000) begin $display("FAIL POKEY capture still has its DC (mean %0d)", cap_mean); errors = errors + 1; end
        else $display("ok   POKEY capture is centred (mean %0d)", cap_mean);
        wb_read(16'h0266);
        $display("POKEY level register = %0d", rdata);
        if ((^rdata === 1'bx) || (rdata < 10)) begin $display("FAIL level register with POKEY playing"); errors = errors + 1; end
        wb_write(16'h0240 + 16'h01, 8'h00);

        // --- the sigma-delta output must carry the mixed signal: mute stops it
        wb_write(16'h0260, 8'h87);
        repeat (2000) @(posedge clk);
        if (dut.mixed !== 18'h20000) begin $display("FAIL mute: mixed = %0d", dut.mixed); errors = errors + 1; end
        else $display("ok   mute gives mid-scale");
        repeat (2 * 262144 + 100) @(posedge clk);
        expect8("level is 0 when muted", 16'h0266, 8'h00);
        // capture of the muted mix is silent, and PEAK is 0
        wb_write(16'h0240 + 16'h01, 8'hAF);   // POKEY plays again, but the mixer is muted
        capture_bus(0);
        $display("capture muted mix: range %0d..%0d, %0d of 1024 samples are 0", cap_min, cap_max, cap_zero);
        if (cap_zero != 1024) begin $display("FAIL muted mix capture is not silent"); errors = errors + 1; end
        wb_read_wide(16'h0239, 4'b0011); wb_read_wide(16'h0239, 4'b0011);
        if (rdata32[15:0] > 1) begin $display("FAIL PEAK of a muted mix = %0d", rdata32[15:0]); errors = errors + 1; end
        else $display("ok   PEAK of a muted mix = %0d", rdata32[15:0]);
        wb_write(16'h0260, 8'h0F);            // unmute, all three chips on (the POKEY is playing)
        // MIXCFG output switches: jack off feeds mid-scale to the DAC, PCM off sends zeros but keeps the strobe
        repeat (2000) @(posedge clk);
        wb_write(16'h0067, 8'h29);            // jack off
        repeat (10) @(posedge clk);
        if (dut.u_dac.data_in !== 18'h20000) begin $display("FAIL jack off: DAC input 0x%0h", dut.u_dac.data_in); errors = errors + 1; end
        else $display("ok   jack off: DAC gets mid-scale");
        measure_pcm(6);
        if (pcm_n < 285 || pcm_max - pcm_min < 500) begin $display("FAIL PCM with the jack off: %0d samples, range %0d..%0d", pcm_n, pcm_min, pcm_max); errors = errors + 1; end
        else $display("ok   PCM keeps running with the jack off (%0d samples, range %0d..%0d)", pcm_n, pcm_min, pcm_max);
        wb_write(16'h0067, 8'h19);            // jack on, PCM off
        measure_pcm(6);
        if (pcm_n < 285 || pcm_min !== 0 || pcm_max !== 0) begin $display("FAIL PCM off: %0d samples, range %0d..%0d", pcm_n, pcm_min, pcm_max); errors = errors + 1; end
        else $display("ok   PCM off: %0d samples, all zero, pcm_valid keeps running", pcm_n);
        wb_write(16'h0067, 8'h39);
        if (aud_t !== aud_r) begin $display("FAIL left/right differ"); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_papilio_audio_wb");
        else             $display("FAIL tb_papilio_audio_wb: %0d errors", errors);
        $finish;
    end
endmodule
