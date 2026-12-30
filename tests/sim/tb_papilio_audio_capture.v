`timescale 1ns/100ps
// Unit test: papilio_audio_capture (capture buffer, trigger, source select, readout,
// PEAK and AVG) driven with the real 48 kHz window timing of papilio_audio_pcm.
// The chip inputs are constants, so the expected samples are exact.
module tb_papilio_audio_capture;
    reg clk = 0;
    always #18.5185 clk = ~clk;                 // 27 MHz
    reg rst = 1;
    integer errors = 0;

    // Watchdog: a hung testbench ends as a failure instead of running forever.
    initial begin
        #3000000000;
        $display("FAIL tb_papilio_audio_capture: watchdog timeout");
        $finish;
    end

    // inputs
    reg [17:0] x = 18'h20000;                   // mixer output
    reg [17:0] sid_in = 18'h20000, ym_in = 18'h20000, pokey_in = 18'h20000;
    reg        mix_clip = 0;
    wire signed [15:0] pcm_l, pcm_r;
    wire pcm_valid, tick, mix_valid;
    wire [9:0] n;
    wire [17:0] mix_avg;
    reg pcm_on = 1;

    papilio_audio_pcm u_pcm (.clk(clk), .rst(rst), .mix_in(x), .pcm_on(pcm_on),
        .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_valid(pcm_valid),
        .tick(tick), .n(n), .mix_avg(mix_avg), .mix_avg_valid(mix_valid));

    reg  [3:0]  adr = 0;
    reg         wr = 0, rd = 0;
    reg  [15:0] wdata = 0;
    reg  [1:0]  wsel = 2'b01;
    reg  [3:0]  rsel = 4'b0001;
    wire [31:0] rdata;
    wire        busy;
    papilio_audio_capture dut (.clk(clk), .rst(rst), .tick(tick), .n(n), .mix_avg(mix_avg),
        .mix_valid(mix_valid), .mix_clip(mix_clip), .sid_in(sid_in), .ym_in(ym_in), .pokey_in(pokey_in),
        .reg_adr(adr), .wr(wr), .wdata(wdata), .wsel(wsel), .rd(rd), .rsel(rsel),
        .rdata(rdata), .busy(busy));

    // ---- register access, the way papilio_audio_wb does it: a one-clock strobe, the read
    //      data is taken in the strobe clock; a read waits while `busy`
    reg [31:0] rv;
    task wr_reg(input [3:0] a, input [15:0] d, input [1:0] sel);
        begin
            @(posedge clk); #1; adr = a; wdata = d; wsel = sel; wr = 1;
            @(posedge clk); #1; wr = 0;
        end
    endtask
    task rd_reg(input [3:0] a, input [3:0] sel);
        begin
            @(posedge clk); #1;
            while (busy) begin @(posedge clk); #1; end
            adr = a; rsel = sel; rd = 1; #1; rv = rdata;
            @(posedge clk); #1; rd = 0;
        end
    endtask
    task expect_reg(input [511:0] name, input [3:0] a, input [3:0] sel, input [31:0] want, input [31:0] mask);
        begin
            rd_reg(a, sel);
            if ((^rv === 1'bx) || ((rv & mask) !== (want & mask))) begin
                $display("FAIL %0s: reg 0x%0h = 0x%08h want 0x%08h (mask 0x%08h)", name, a, rv, want, mask);
                errors = errors + 1;
            end else $display("ok   %0s: 0x%0h", name, rv & mask);
        end
    endtask
    task check_int(input [511:0] name, input integer got, input integer want, input integer tol);
        integer d;
        begin
            d = got - want; if (d < 0) d = -d;
            if (d > tol) begin
                $display("FAIL %0s: got %0d want %0d (+-%0d)", name, got, want, tol);
                errors = errors + 1;
            end else $display("ok   %0s: %0d", name, got);
        end
    endtask

    // ---- ramp generator: x steps once per window, so every window is a pure constant:
    //      sample = (k & 0xFFF) * 4
    reg ramp_on = 0;
    integer k = 0;
    always @(posedge clk) if (ramp_on && tick) begin
        k <= k + 1;
        x <= 18'h20000 + (((k + 1) & 12'hFFF) << 4);
    end

    // ---- square generator: x alternates every window between mid+amp and mid-amp
    reg sq_on = 0;
    reg [17:0] sq_amp = 0;
    reg sq_ph = 0;
    always @(posedge clk) if (sq_on && tick) begin
        sq_ph <= ~sq_ph;
        x <= sq_ph ? 18'h20000 - sq_amp : 18'h20000 + sq_amp;
    end

    reg signed [15:0] cap [0:4095];
    reg signed [15:0] cap2 [0:4095];
    integer i, m, cnt;
    integer len_used;
    reg [31:0] st;

    task wait_done(input integer max_windows);
        integer w;
        begin
            w = 0; st = 0;
            while (!st[2] && w < max_windows) begin
                repeat (563) @(posedge clk);
                rd_reg(4'h1, 4'b0001); st = rv; w = w + 1;
            end
            if (!st[2]) begin $display("FAIL capture did not finish (status 0x%0h)", st); errors = errors + 1; end
        end
    endtask

    // read `count` samples with the given method into cap2/cap; method 0 16-bit, 1 32-bit, 2 8-bit
    task read_samples(input integer method, input integer count, input integer into2);
        integer j;
        begin
            wr_reg(4'h6, 16'h0001, 2'b01);              // pointer reset
            j = 0;
            while (j < count) begin
                if (method == 0) begin
                    rd_reg(4'h7, 4'b0011);
                    if (into2) cap2[j] = rv[15:0]; else cap[j] = rv[15:0];
                    j = j + 1;
                end else if (method == 1) begin
                    rd_reg(4'h7, 4'b1111);
                    if (into2) begin cap2[j] = rv[15:0]; if (j+1 < count) cap2[j+1] = rv[31:16]; end
                    else       begin cap[j]  = rv[15:0]; if (j+1 < count) cap[j+1]  = rv[31:16]; end
                    j = j + 2;
                end else begin
                    rd_reg(4'h7, 4'b0001); m = rv[7:0];
                    rd_reg(4'h7, 4'b0001);               // a second 8-bit read of LO must not advance
                    if (rv[7:0] !== m[7:0]) begin $display("FAIL 8-bit read of CAP_DATA_LO advanced"); errors = errors + 1; end
                    rd_reg(4'h8, 4'b0001);               // HI: advances
                    if (into2) cap2[j] = {rv[7:0], m[7:0]}; else cap[j] = {rv[7:0], m[7:0]};
                    j = j + 1;
                end
            end
        end
    endtask

    task all_equal(input [511:0] name, input integer lo, input integer hi, input integer want);
        integer j, bad;
        begin
            bad = 0;
            for (j = lo; j <= hi; j = j + 1) if (cap[j] !== want[15:0]) bad = bad + 1;
            if (bad) begin $display("FAIL %0s: %0d of %0d samples are not %0d (first = %0d)", name, bad, hi-lo+1, want, cap[lo]); errors = errors + 1; end
            else $display("ok   %0s: %0d samples = %0d", name, hi-lo+1, want);
        end
    endtask

    task arm(input [3:0] ctrl);                         // ctrl = {source, mode, 1'b1 added here}
        begin wr_reg(4'h0, {12'd0, ctrl} | 16'h0001, 2'b01); end
    endtask

    initial begin
        repeat (8) @(posedge clk); rst = 0;
        repeat (2000) @(posedge clk);

        // ---------------------------------------------------------- reset values
        expect_reg("CAP_CTRL reset", 4'h0, 4'b0001, 32'h00, 32'hFF);
        expect_reg("CAP_STATUS reset", 4'h1, 4'b0001, 32'h00, 32'hFF);
        expect_reg("CAP_THRESH reset", 4'h2, 4'b0011, 32'h0000, 32'hFFFF);
        expect_reg("CAP_LEN reset (4096)", 4'h4, 4'b0011, 32'h1000, 32'hFFFF);
        expect_reg("reserved 0xD", 4'hD, 4'b0001, 32'h00, 32'hFF);
        expect_reg("reserved 0xF", 4'hF, 4'b0001, 32'h00, 32'hFF);

        // ------------------------------------------------------------ CAP_LEN / THRESH
        wr_reg(4'h4, 16'd5000, 2'b11);  expect_reg("CAP_LEN 5000 clamps to 4096", 4'h4, 4'b0011, 32'h1000, 32'hFFFF);
        wr_reg(4'h4, 16'd0, 2'b11);     expect_reg("CAP_LEN 0 gives 4096", 4'h4, 4'b0011, 32'h1000, 32'hFFFF);
        wr_reg(4'h4, 16'd300, 2'b11);   expect_reg("CAP_LEN 300 (16-bit write)", 4'h4, 4'b0011, 32'd300, 32'hFFFF);
        wr_reg(4'h4, 16'h0040, 2'b01);  wr_reg(4'h5, 16'h0000, 2'b01);
        expect_reg("CAP_LEN 64 (byte writes), low byte", 4'h4, 4'b0001, 32'd64, 32'hFF);
        expect_reg("CAP_LEN 64, high byte", 4'h5, 4'b0001, 32'd0, 32'hFF);
        wr_reg(4'h2, 16'hF830, 2'b11);  expect_reg("CAP_THRESH -2000 (16-bit write)", 4'h2, 4'b0011, 32'hF830, 32'hFFFF);
        expect_reg("CAP_THRESH high byte", 4'h3, 4'b0001, 32'hF8, 32'hFF);
        wr_reg(4'h2, 16'd0, 2'b11);

        // -------------------------------------------- immediate capture of a constant mix
        x = 18'h20000 + 18'h800;                        // +512
        repeat (1200) @(posedge clk);
        arm(4'b0000);                                   // mix, immediate
        expect_reg("CAP_CTRL ARM bit reads 0", 4'h0, 4'b0001, 32'h00, 32'hFF);
        rd_reg(4'h1, 4'b0001);
        if (!(rv[0] | rv[1])) begin $display("FAIL status after ARM = 0x%0h, want ARMED or CAPTURING", rv); errors = errors + 1; end
        else $display("ok   status after ARM = 0x%0h", rv[7:0]);
        wait_done(100);
        expect_reg("status DONE", 4'h1, 4'b0001, 32'h04, 32'h07);
        read_samples(0, 64, 0);
        all_equal("immediate mix capture, 64 samples", 0, 63, 512);
        pcm_on = 0;                                     // capture is independent of the PCM switch
        arm(4'b0000); wait_done(100); read_samples(0, 64, 0);
        all_equal("mix capture with pcm_on = 0", 0, 63, 512);
        pcm_on = 1;

        // ------------------------------------------------------------- source select
        sid_in = 18'h20000 + 18'h4000;                  // +4096
        ym_in  = 18'h20000 - 18'h2000;                  // -2048
        pokey_in = 18'h3FFFF;                           // +32767
        repeat (2000) @(posedge clk);
        arm(4'b0100); wait_done(100); read_samples(0, 64, 0); all_equal("source SID", 0, 63, 4096);
        expect_reg("CAP_CTRL reads back source SID", 4'h0, 4'b0001, 32'h04, 32'hFF);
        arm(4'b1000); wait_done(100); read_samples(0, 64, 0); all_equal("source YM2149", 0, 63, -2048);
        arm(4'b1100); wait_done(100); read_samples(0, 64, 0); all_equal("source POKEY", 0, 63, 32767);
        arm(4'b0000); wait_done(100); read_samples(0, 64, 0); all_equal("source mix again", 0, 63, 512);

        // -------------------------------------------- readout methods on a ramp, 64 samples
        ramp_on = 1; repeat (563 * 30) @(posedge clk);
        arm(4'b0000); wait_done(100); ramp_on = 0;
        read_samples(0, 64, 0);
        read_samples(1, 64, 1);
        cnt = 0; for (i = 0; i < 64; i = i + 1) if (cap[i] !== cap2[i]) cnt = cnt + 1;
        if (cnt) begin $display("FAIL 32-bit reads differ from 16-bit reads in %0d samples", cnt); errors = errors + 1; end
        else $display("ok   32-bit reads (two samples each) = 16-bit reads");
        read_samples(2, 64, 1);
        cnt = 0; for (i = 0; i < 64; i = i + 1) if (cap[i] !== cap2[i]) cnt = cnt + 1;
        if (cnt) begin $display("FAIL 8-bit reads differ from 16-bit reads in %0d samples", cnt); errors = errors + 1; end
        else $display("ok   8-bit LO/HI reads = 16-bit reads");
        cnt = 0; for (i = 0; i < 63; i = i + 1) if ((cap[i+1] - cap[i]) != 4 && (cap[i+1] - cap[i]) != -16380) cnt = cnt + 1;
        if (cnt) begin $display("FAIL ramp is not a ramp in %0d places (%0d %0d %0d)", cnt, cap[0], cap[1], cap[2]); errors = errors + 1; end
        else $display("ok   ramp: every sample is 4 above the one before (starts at %0d)", cap[0]);
        // pointer reset and an odd start for the 32-bit read
        wr_reg(4'h6, 16'h0, 2'b01); rd_reg(4'h7, 4'b0011);
        wr_reg(4'h6, 16'h0, 2'b01); rd_reg(4'h7, 4'b0011); rd_reg(4'h7, 4'b1111);   // starts at sample 1
        if (rv[15:0] !== cap[1] || rv[31:16] !== cap[2]) begin
            $display("FAIL 32-bit read at an odd pointer: %0d %0d want %0d %0d", $signed(rv[15:0]), $signed(rv[31:16]), cap[1], cap[2]); errors = errors + 1;
        end else $display("ok   32-bit read at an odd pointer crosses the banks");

        // ------------------------------------------------------------- CAP_LEN stops the capture
        wr_reg(4'h4, 16'd5, 2'b11);
        arm(4'b0000); wait_done(100);
        // after 5 windows the status is DONE; one more window must not change the first 5 samples
        read_samples(0, 5, 0); repeat (563 * 4) @(posedge clk); read_samples(0, 5, 1);
        cnt = 0; for (i = 0; i < 5; i = i + 1) if (cap[i] !== cap2[i]) cnt = cnt + 1;
        if (cnt) begin $display("FAIL capture changed after DONE"); errors = errors + 1; end
        else $display("ok   CAP_LEN 5: capture stopped after 5 samples");
        wr_reg(4'h4, 16'd1, 2'b11); arm(4'b0000); wait_done(100); $display("ok   CAP_LEN 1 finishes");
        wr_reg(4'h4, 16'd64, 2'b11);

        // -------------------------------------------------------------- threshold trigger
        x = 18'h20000 - 18'h1000;                       // -1024
        repeat (2000) @(posedge clk);
        wr_reg(4'h2, 16'd1000, 2'b11);                  // threshold +1000
        arm(4'b0010);                                   // mix, threshold
        repeat (563 * 8) @(posedge clk);
        expect_reg("threshold: still ARMED while the signal is below", 4'h1, 4'b0001, 32'h01, 32'h07);
        x = 18'h20000 + 18'h2000;                       // +2048 > 1000
        wait_done(100);
        read_samples(0, 64, 0);
        all_equal("threshold: capture starts at the sample over the threshold", 0, 63, 2048);
        // a signal that is already above the threshold at ARM triggers at once
        arm(4'b0010); wait_done(100);
        $display("ok   threshold: signal already above triggers at once");
        // negative threshold (signed compare): -1024 >= -2000
        wr_reg(4'h2, 16'hF830, 2'b11);
        x = 18'h20000 - 18'h1000; repeat (2000) @(posedge clk);
        arm(4'b0010); wait_done(100); read_samples(0, 64, 0);
        all_equal("threshold -2000, signal -1024 (signed compare)", 0, 63, -1024);
        // threshold above the signal: never triggers
        wr_reg(4'h2, 16'd5000, 2'b11);
        arm(4'b0010); repeat (563 * 20) @(posedge clk);
        expect_reg("threshold above the signal: stays ARMED", 4'h1, 4'b0001, 32'h01, 32'h07);
        arm(4'b0000); wait_done(100);                   // re-arm in immediate mode cancels the wait
        $display("ok   re-arm in immediate mode ends the wait");
        wr_reg(4'h2, 16'd0, 2'b11);

        // -------------------------------------------------------------------- PEAK and AVG
        x = 18'h20000;
        repeat (563 * 8) @(posedge clk);
        rd_reg(4'h9, 4'b0011);                          // clear
        sq_amp = 18'd8000; sq_on = 1;                   // +-2000 (8000 / 4)
        repeat (563 * 20) @(posedge clk);
        rd_reg(4'h9, 4'b0011);
        check_int("PEAK of a +-2000 square (16-bit read)", rv[15:0], 2000, 0);
        rd_reg(4'h9, 4'b0011);
        if (rv[15:0] > 2000) begin $display("FAIL PEAK after a read = %0d", rv[15:0]); errors = errors + 1; end
        repeat (563 * 10) @(posedge clk);
        rd_reg(4'h9, 4'b0001); m = rv[7:0]; rd_reg(4'hA, 4'b0001);
        check_int("PEAK 8-bit reads (LO then HI)", {rv[7:0], m[7:0]}, 2000, 0);
        // read clears: a quiet signal afterwards gives a small PEAK
        sq_on = 0; x = 18'h20000; repeat (563 * 6) @(posedge clk);
        rd_reg(4'h9, 4'b0011);                          // clear, ignore
        repeat (563 * 10) @(posedge clk);
        rd_reg(4'h9, 4'b0011);
        check_int("PEAK was cleared by the read (silence)", rv[15:0], 0, 0);
        x = 18'h00000; repeat (563 * 6) @(posedge clk); rd_reg(4'h9, 4'b0011);
        check_int("PEAK of -32768 is 32768", rv[15:0], 32768, 0);
        // AVG: mean |sample| over 4096 samples. +-2000 square -> 2000
        sq_amp = 18'd8000; sq_on = 1;
        repeat (563 * 4200 * 2) @(posedge clk);
        rd_reg(4'hB, 4'b0011);
        check_int("AVG of a +-2000 square (16-bit read)", rv[15:0], 2000, 1);
        rd_reg(4'hB, 4'b0001); m = rv[7:0]; rd_reg(4'hC, 4'b0001);
        check_int("AVG 8-bit reads (LO then HI)", {rv[7:0], m[7:0]}, 2000, 1);
        sq_on = 0;
        // PEAK/AVG follow the selected source: SID is +4096 constant
        wr_reg(4'h0, 16'h0004, 2'b01);                  // source SID, not armed
        repeat (563 * 4200 * 2) @(posedge clk);
        rd_reg(4'h9, 4'b0011); rd_reg(4'h9, 4'b0011);   // clear, then the next window's peak
        repeat (563 * 5) @(posedge clk); rd_reg(4'h9, 4'b0011);
        check_int("PEAK on source SID (+4096)", rv[15:0], 4096, 0);
        rd_reg(4'hB, 4'b0011);
        check_int("AVG on source SID (+4096)", rv[15:0], 4096, 1);
        wr_reg(4'h0, 16'h0000, 2'b01);

        // ----------------------------------------------------------------- CLIP flag
        expect_reg("status CLIP clear", 4'h1, 4'b0001, 32'h00, 32'h08);
        @(posedge clk); #1 mix_clip = 1; @(posedge clk); #1 mix_clip = 0;
        expect_reg("status CLIP set after a limiter hit", 4'h1, 4'b0001, 32'h08, 32'h08);
        rd_reg(4'h9, 4'b0011);
        expect_reg("status CLIP cleared by the PEAK read", 4'h1, 4'b0001, 32'h00, 32'h08);

        // ------------------------------------------- full 4096-sample capture of a ramp
        wr_reg(4'h4, 16'd4096, 2'b11);
        ramp_on = 1; repeat (563 * 30) @(posedge clk);
        arm(4'b0000); wait_done(4200); ramp_on = 0;
        read_samples(1, 4096, 0);                       // 2048 32-bit reads
        cnt = 0;
        for (i = 0; i < 4095; i = i + 1) if ((cap[i+1] - cap[i]) != 4 && (cap[i+1] - cap[i]) != -16380) cnt = cnt + 1;
        if (cnt) begin $display("FAIL 4096-sample ramp is broken in %0d places", cnt); errors = errors + 1; end
        else $display("ok   4096 samples captured and read back, ramp intact across both RAM banks");
        read_samples(0, 4096, 1);
        cnt = 0; for (i = 0; i < 4096; i = i + 1) if (cap[i] !== cap2[i]) cnt = cnt + 1;
        if (cnt) begin $display("FAIL 16-bit read-out differs in %0d samples", cnt); errors = errors + 1; end
        else $display("ok   16-bit read-out of 4096 samples = 32-bit read-out");

        if (errors == 0) $display("PASS tb_papilio_audio_capture");
        else             $display("FAIL tb_papilio_audio_capture: %0d errors", errors);
        $finish;
    end
endmodule
