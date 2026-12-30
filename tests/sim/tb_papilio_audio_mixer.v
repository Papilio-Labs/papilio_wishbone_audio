`timescale 1ns/1ps
// Unit test: papilio_audio_mixer (gain, SID boost, limiter) and papilio_audio_dac
module tb_papilio_audio_mixer;
    reg clk = 0;
    always #10 clk = ~clk;
    reg rst = 1;
    reg [17:0] a, b, c;
    reg [7:0] ctrl, master, va, vb, vc;
    wire [17:0] out;
    wire        clip;
    reg         unity = 0;
    reg  [1:0]  boost = 0;
    reg         dcrm = 0;
    wire [17:0] a_ac, b_ac, c_ac;
    integer errors = 0;

    // Watchdog: a hung testbench ends as a failure instead of running forever.
    initial begin
        #2000000000;
        $display("FAIL tb_papilio_audio_mixer: watchdog timeout");
        $finish;
    end

    papilio_audio_mixer dut (.clk(clk), .rst(rst), .a_in(a), .b_in(b), .c_in(c), .ctrl(ctrl),
                             .master(master), .vol_a(va), .vol_b(vb), .vol_c(vc), .unity(unity), .a_boost(boost), .dcrm(dcrm), .a_ac(a_ac), .b_ac(b_ac), .c_ac(c_ac), .out(out), .clip(clip));

    task check(input [511:0] name, input [17:0] got, input [17:0] want, input [17:0] tol);
        reg [17:0] d;
        begin
            d = (got > want) ? got - want : want - got;
            if ((^got === 1'bx) || !(d <= tol)) begin   // X/Z must fail, not compare as false
                $display("FAIL %0s: got %0d want %0d (+-%0d)", name, got, want, tol);
                errors = errors + 1;
            end else $display("ok   %0s: %0d", name, got);
        end
    endtask

    task check_clip(input [511:0] name, input want);
        begin
            if (clip !== want) begin
                $display("FAIL %0s: clip = %b want %b", name, clip, want);
                errors = errors + 1;
            end else $display("ok   %0s: clip = %b", name, clip);
        end
    endtask

    // ---- DAC: the stream density must match data/2^18
    reg  [17:0] dac_in = 18'h10000;       // 25 %
    wire        dac_out;
    integer ones, i;
    papilio_audio_dac #(.BITS(18)) dac (.clk(clk), .rst(rst), .data_in(dac_in), .dac_out(dac_out));

    task dac_density(input [17:0] value, input integer expect_permille);
        begin
            dac_in = value;
            repeat (2000) @(posedge clk);          // settle
            ones = 0;
            for (i = 0; i < 100000; i = i + 1) begin @(posedge clk); ones = ones + dac_out; end
            if ((^ones === 1'bx) || !(((ones/100 - expect_permille) <= 4) && ((expect_permille - ones/100) <= 4))) begin
                $display("FAIL dac %0d: %0d per mille, want %0d", value, ones/100, expect_permille);
                errors = errors + 1;
            end else $display("ok   dac %0d: %0d per mille", value, ones/100);
        end
    endtask

    initial begin
        a = 18'd200000; b = 18'd100000; c = 18'd40000;
        ctrl = 8'h0F; master = 8'hFF; va = 8'hFF; vb = 8'hFF; vc = 8'hFF;
        repeat (4) @(posedge clk); rst = 0;
        repeat (4) @(posedge clk);
        // ---- half gain (unity = 0, the 0.2 behaviour)
        // each input at half weight, volumes 255/256 and master 255/256
        check("all three, full", out, ((200000*255/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 255/256, 6);
        va = 8'h80;      repeat (6) @(posedge clk);
        check("sid half volume", out, ((200000*128/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 255/256, 6);
        va = 8'hFF; master = 8'h80; repeat (6) @(posedge clk);
        check("master half", out, ((200000*255/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 128/256, 6);
        master = 8'hFF; ctrl = 8'h05; repeat (6) @(posedge clk);   // enable + YM only
        check("ym only", out, (100000*255/256)/2 * 255/256, 6);
        ctrl = 8'h03; repeat (6) @(posedge clk);                   // enable + SID only
        check("sid only", out, (200000*255/256)/2 * 255/256, 6);
        ctrl = 8'h09; repeat (6) @(posedge clk);                   // enable + POKEY only
        check("pokey only", out, (40000*255/256)/2 * 255/256, 6);
        vc = 8'h40; repeat (6) @(posedge clk);
        check("pokey quarter volume", out, (40000*64/256)/2 * 255/256, 6);
        vc = 8'hFF;
        a = 18'h3FFFF; b = 18'h3FFFF; c = 18'h3FFFF; ctrl = 8'h0F; repeat (6) @(posedge clk);
        check("three full-scale inputs are limited", out, 18'h3FFFF * 255 / 256, 4);
        a = 18'd200000; b = 18'd100000; c = 18'd40000;
        ctrl = 8'h8F; repeat (6) @(posedge clk);                   // mute
        check("mute", out, 18'h20000, 0);
        ctrl = 8'h0E; repeat (6) @(posedge clk);                   // mixer disabled
        check("mixer disabled", out, 18'h20000, 0);
        ctrl = 8'h0F; master = 8'h00; repeat (6) @(posedge clk);
        check("master zero", out, 18'd0, 0);

        // ---- unity gain: each chip at full weight (>>8)
        unity = 1; a = 18'd100000; b = 18'd50000; c = 18'd20000; ctrl = 8'h0F; master = 8'hFF; repeat (6) @(posedge clk);
        check("unity: all three", out, ((100000*255/256) + (50000*255/256) + (20000*255/256)) * 255/256, 6);
        check_clip("unity: no clip when the sum fits", 0);
        ctrl = 8'h03; repeat (6) @(posedge clk);
        check("unity: sid only", out, (100000*255/256) * 255/256, 6);
        // The boost works on the SID's AC part: the DC tracker starts at mid-scale after a reset
        rst = 1; repeat (2) @(posedge clk); rst = 0; repeat (2) @(posedge clk);
        // silence (a = 0x20000) comes out as mid-scale at any boost
        a = 18'h20000; boost = 2'd3; repeat (6) @(posedge clk);
        check("unity: silent sid stays at mid-scale with boost x8", out, 130560 * 255 / 256, 6);
        // boost multiplies the swing around mid-scale
        a = 18'h20000 + 4000; boost = 2'd0; repeat (6) @(posedge clk);
        check("boost x1", out, (130560 + (4000*255/256)) * 255/256, 6);
        boost = 2'd1; repeat (6) @(posedge clk);
        check("boost x2", out, (130560 + (4000*255/256)*2) * 255/256, 8);
        boost = 2'd2; repeat (6) @(posedge clk);
        check("boost x4", out, (130560 + (4000*255/256)*4) * 255/256, 12);
        boost = 2'd3; repeat (6) @(posedge clk);
        check("boost x8", out, (130560 + (4000*255/256)*8) * 255/256, 20);
        a = 18'h20000 - 4000; repeat (6) @(posedge clk);
        check("boost x8, negative swing", out, (130560 - (4000*255/256)*8) * 255/256, 20);
        // half gain with boost: weight halves, boost still applies
        unity = 0; a = 18'h20000 + 4000; boost = 2'd2; repeat (6) @(posedge clk);
        check("half gain, boost x4", out, (65280 + ((4000*255/256)/2)*4) * 255/256, 12);
        // the limiter clips on both sides and never wraps
        unity = 1; boost = 2'd3; a = 18'h20000 + 40000; repeat (6) @(posedge clk);
        check("boost x8 over full scale clips high", out, 18'h3FFFF * 255 / 256, 4);
        check_clip("clip flag on over-range", 1);
        a = 18'h20000 - 40000; repeat (6) @(posedge clk);
        check("boost x8 under zero clips low", out, 18'd0, 0);
        check_clip("clip flag on under-range", 1);
        boost = 2'd0; a = 18'h3FFFF; b = 18'h3FFFF; c = 18'h3FFFF; ctrl = 8'h0F; repeat (6) @(posedge clk);
        check("unity: three full-scale inputs clip, not wrap", out, 18'h3FFFF * 255 / 256, 4);
        check_clip("unity: clip flag, three loud inputs", 1);
        a = 18'd200000; b = 18'd100000; c = 18'd40000; ctrl = 8'h8F; repeat (6) @(posedge clk);
        check("unity: mute", out, 18'h20000, 0);
        check_clip("unity: no clip flag while muted", 0);
        // DC removal: a SID that sits on a DC level (volume 15 puts it at about 35000) is boosted
        // about its own level, not about mid-scale. The tracker needs a few time constants.
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        ctrl = 8'h03; unity = 1; boost = 2'd2; a = 18'd35000; repeat (3000000) @(posedge clk);   // 11 time constants
        check("boost x4 with a SID DC level: silent SID settles to mid-scale", out, 130560 * 255 / 256, 400);
        // a square wave about that level: +-4000 around 35000 comes out as +-16000 around mid-scale
        a = 18'd39000; repeat (6) @(posedge clk);
        check("boost x4, SID square top, DC removed", out, (130560 + 4000*255/256*4) * 255/256, 400);
        a = 18'd31000; repeat (6) @(posedge clk);
        check("boost x4, SID square bottom, DC removed", out, (130560 - 4000*255/256*4) * 255/256, 400);
        boost = 2'd0; repeat (6) @(posedge clk);
        check("x1 passes the SID DC level unchanged (negative swing about mid-scale)", out, (130560 + ((31000 - 131072)*255/256)) * 255/256, 6);
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        ctrl = 8'h0F; unity = 0; boost = 0;

        // DC removal for the YM2149 and the POKEY (dcrm = 1): the chip's own DC level is tracked and
        // only the swing is mixed, so a chip that sits on a DC level adds nothing and a square wave
        // about it comes out centred on mid-scale.
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        dcrm = 1; unity = 1; boost = 2'd0; ctrl = 8'h0F; a = 18'd131072; b = 18'd40000; c = 18'd30000;
        repeat (3000000) @(posedge clk);                              // 11 time constants
        check("dcrm: YM and POKEY at a constant level: silent mix", out, 130560 * 255 / 256, 400);
        check("dcrm: YM around mid-scale at its DC level", b_ac, 131072, 400);
        check("dcrm: POKEY around mid-scale at its DC level", c_ac, 131072, 400);
        b = 18'd44000; repeat (6) @(posedge clk);
        check("dcrm: YM +4000 above its DC level (unity)", out, (130560 + 4000*255/256) * 255/256, 400);
        check("dcrm: YM around mid-scale, +4000", b_ac, 131072 + 4000, 400);
        b = 18'd36000; c = 18'd34000; repeat (6) @(posedge clk);
        check("dcrm: YM -4000, POKEY +4000 cancel", out, 130560 * 255 / 256, 400);
        b = 18'd0; c = 18'd0; repeat (6) @(posedge clk);
        check("dcrm: both chips switched to 0 swing down by their DC (unity)", out, (130560 - (40000 + 30000)*255/256) * 255/256, 400);
        // volume of the chip scales the swing
        b = 18'd44000; c = 18'd30000; vb = 8'h80; repeat (6) @(posedge clk);
        check("dcrm: YM volume 128 halves the swing", out, (130560 + 4000*128/256) * 255/256, 400);
        vb = 8'hFF;
        // half gain
        unity = 0; repeat (6) @(posedge clk);
        check("dcrm: half gain halves the swing", out, (65280 + 4000*255/256/2) * 255/256, 400);
        // the SID joins the DC removal: volume 15 puts its idle level at 35349, a silent SID must be mid-scale
        unity = 1; a = 18'd35349; vb = 8'hFF; b = 18'd0; c = 18'd0; boost = 2'd0; repeat (3000000) @(posedge clk);
        check("dcrm: silent SID at volume 15 (DC 35349) mixes to mid-scale at boost x1", out, 130050, 400);
        check("dcrm: SID around mid-scale", a_ac, 131072, 400);
        a = 18'd39349; repeat (6) @(posedge clk);
        check("dcrm: SID +4000 above its DC level", out, (130560 + 4000*255/256) * 255/256, 400);
        dcrm = 0; unity = 0; ctrl = 8'h0F;
        rst = 1; repeat (2) @(posedge clk); rst = 0;

        dac_density(18'h00000, 0);
        dac_density(18'h10000, 250);
        dac_density(18'h20000, 500);
        dac_density(18'h30000, 750);
        if (errors == 0) $display("PASS tb_papilio_audio_mixer");
        else             $display("FAIL tb_papilio_audio_mixer: %0d errors", errors);
        $finish;
    end
endmodule
