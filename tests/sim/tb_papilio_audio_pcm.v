`timescale 1ns/100ps
// Unit test: papilio_audio_pcm (48 kHz PCM port) and the decimator it uses.
//  - rate: pcm_valid is a one-clock strobe, 48 000 per second (+-1)
//  - values: mid-scale -> 0, full scale -> +32767, zero -> -32768, steps of the input
//  - tone: a 1 kHz sine at the input comes out as a 1 kHz sine, amplitude and DC right
//  - pcm_on = 0 sends zeros while pcm_valid keeps running
module tb_papilio_audio_pcm;
    reg clk = 0;
    always #18.5185 clk = ~clk;                 // 27 MHz
    reg rst = 1;
    reg [17:0] x = 18'h20000;
    reg pcm_on = 1;
    wire signed [15:0] pcm_l, pcm_r;
    wire pcm_valid, tick, avg_valid;
    wire [9:0] n;
    wire [17:0] avg;
    integer errors = 0;

    // Watchdog: a hung testbench ends as a failure instead of running forever.
    initial begin
        #3000000000;
        $display("FAIL tb_papilio_audio_pcm: watchdog timeout");
        $finish;
    end

    papilio_audio_pcm dut (.clk(clk), .rst(rst), .mix_in(x), .pcm_on(pcm_on),
        .pcm_l(pcm_l), .pcm_r(pcm_r), .pcm_valid(pcm_valid),
        .tick(tick), .n(n), .mix_avg(avg), .mix_avg_valid(avg_valid));

    // ---- rate: count pcm_valid strobes over exactly 27 000 000 clocks, check they are
    //      one clock wide and that the window lengths are 562 and 563
    integer clocks = 0, strobes = 0, started = 0, wide = 0, n562 = 0, n563 = 0, nbad = 0;
    reg prev_valid = 0;
    always @(posedge clk) begin
        if (!rst) begin
            clocks <= clocks + 1;
            if (clocks >= 1000000 && clocks < 28000000) begin
                if (pcm_valid) strobes <= strobes + 1;
                if (pcm_valid && prev_valid) wide <= wide + 1;
                if (tick) begin
                    if (n == 562) n562 <= n562 + 1;
                    else if (n == 563) n563 <= n563 + 1;
                    else nbad <= nbad + 1;
                end
            end
            prev_valid <= pcm_valid;
        end
    end

    // ---- the last sample the port delivered (take it on the strobe, as a FIFO would)
    reg signed [15:0] got;
    integer got_count = 0;
    always @(posedge clk) if (pcm_valid) begin got <= pcm_l; got_count <= got_count + 1; end

    task check_s(input [511:0] name, input integer want, input integer tol);
        integer d;
        begin
            d = got - want; if (d < 0) d = -d;
            if ((^got === 1'bx) || d > tol) begin
                $display("FAIL %0s: got %0d want %0d (+-%0d)", name, got, want, tol);
                errors = errors + 1;
            end else $display("ok   %0s: %0d", name, got);
        end
    endtask

    task settle; begin repeat (3) @(posedge pcm_valid); repeat (2) @(posedge clk); end endtask

    // ---- tone: x = mid + 0x10000 * sin(2 pi 1 kHz t), updated every 27 clocks (1 MHz)
    real phase = 0.0;
    reg tone_on = 0;
    integer step = 0;
    always @(posedge clk) if (tone_on) begin
        step <= step + 1;
        if (step % 27 == 0) begin
            phase = phase + 6.283185307 / 1000.0;
            x <= 18'h20000 + $rtoi(65536.0 * $sin(phase));
        end
    end

    integer ncross = 0, smin = 0, smax = 0, nsamp = 0;
    reg signed [15:0] prev_s = 0;
    always @(posedge clk) if (tone_on && pcm_valid) begin
        nsamp <= nsamp + 1;
        if (pcm_l < smin) smin <= pcm_l;
        if (pcm_l > smax) smax <= pcm_l;
        if (prev_s < 0 && pcm_l >= 0) ncross <= ncross + 1;
        prev_s <= pcm_l;
    end

    integer i;
    initial begin
        repeat (8) @(posedge clk); rst = 0;
        repeat (2000) @(posedge clk);

        // --- constant inputs
        x = 18'h20000; settle; check_s("mid-scale -> 0", 0, 0);
        x = 18'h3FFFF; settle; check_s("full scale -> +32767", 32767, 0);
        x = 18'h00000; settle; check_s("zero -> -32768", -32768, 0);
        x = 18'h20000 + 18'h1000; settle; check_s("mid + 4096 -> +1024", 1024, 0);
        x = 18'h20000 - 18'h0800; settle; check_s("mid - 2048 -> -512", -512, 0);
        x = 18'h12345; settle; check_s("0x12345 -> (0x12345 - 0x20000) >> 2", (74565 - 131072) / 4, 1);
        if (pcm_l !== pcm_r) begin $display("FAIL pcm_l != pcm_r"); errors = errors + 1; end
        else $display("ok   mono: pcm_l == pcm_r");

        // --- pcm_on = 0: zeros, strobe keeps running
        x = 18'h3FFFF; pcm_on = 0; i = got_count; settle;
        check_s("pcm_on = 0 sends zero", 0, 0);
        if (got_count - i < 3) begin $display("FAIL pcm_valid stopped with pcm_on = 0"); errors = errors + 1; end
        else $display("ok   pcm_valid keeps running with pcm_on = 0");
        pcm_on = 1; settle; check_s("pcm_on = 1 again", 32767, 0);

        // --- 1 kHz tone for 60 ms
        x = 18'h20000; tone_on = 1;
        repeat (27000 * 60) @(posedge clk);
        tone_on = 0;
        $display("tone: %0d samples, range %0d..%0d, %0d rising zero crossings in 60 ms (1 kHz = 60)", nsamp, smin, smax, ncross);
        if (ncross < 58 || ncross > 61) begin $display("FAIL tone frequency"); errors = errors + 1; end
        if (smax < 16000 || smax > 16500 || smin > -16000 || smin < -16500) begin
            $display("FAIL tone amplitude (want +-16384)"); errors = errors + 1; end
        if (nsamp < 2870 || nsamp > 2890) begin $display("FAIL tone sample count (want 2880)"); errors = errors + 1; end

        // --- leave a constant input and let the rate counter run to the end
        x = 18'h20000;
        wait (clocks >= 28000000);
        @(posedge clk);
        $display("pcm_valid strobes in 27 000 000 clocks: %0d (windows of 562: %0d, of 563: %0d, other: %0d, wide strobes: %0d)",
                 strobes, n562, n563, nbad, wide);
        if (strobes < 47999 || strobes > 48001) begin $display("FAIL pcm rate: %0d per second", strobes); errors = errors + 1; end
        if (wide != 0) begin $display("FAIL pcm_valid is wider than one clock"); errors = errors + 1; end
        if (nbad != 0) begin $display("FAIL window length other than 562 or 563"); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_papilio_audio_pcm");
        else             $display("FAIL tb_papilio_audio_pcm: %0d errors", errors);
        $finish;
    end
endmodule
