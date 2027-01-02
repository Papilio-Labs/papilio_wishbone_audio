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

    // Reference model: out = MID + (clip(MID + swings) - MID) * master >> 8.
    // sw(x, v, g) is one weighted term: (x * volume) >> g, floor, x signed.
    function integer sw(input integer x, input integer v, input integer g);
        sw = (x * v) >>> g;
    endfunction
    function integer mdl(input integer s);
        integer lim, d;
        begin
            lim = (s < 0) ? 0 : (s > 262143) ? 262143 : s;
            d   = lim - 131072;
            mdl = 131072 + ((d * $signed({24'b0, master})) >>> 8);
        end
    endfunction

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
        check("all three, full", out, mdl(131072 + sw(200000-131072,255,9) + sw(100000,255,9) + sw(40000,255,9)), 6);
        va = 8'h80;      repeat (6) @(posedge clk);
        check("sid half volume", out, mdl(131072 + sw(200000-131072,128,9) + sw(100000,255,9) + sw(40000,255,9)), 6);
        va = 8'hFF; master = 8'h80; repeat (6) @(posedge clk);
        check("master half", out, mdl(131072 + sw(200000-131072,255,9) + sw(100000,255,9) + sw(40000,255,9)), 6);
        master = 8'hFF; ctrl = 8'h05; repeat (6) @(posedge clk);   // enable + YM only
        check("ym only", out, mdl(131072 + sw(100000,255,9)), 6);
        ctrl = 8'h03; repeat (6) @(posedge clk);                   // enable + SID only
        check("sid only", out, mdl(131072 + sw(200000-131072,255,9)), 6);
        ctrl = 8'h09; repeat (6) @(posedge clk);                   // enable + POKEY only
        check("pokey only", out, mdl(131072 + sw(40000,255,9)), 6);
        vc = 8'h40; repeat (6) @(posedge clk);
        check("pokey quarter volume", out, mdl(131072 + sw(40000,64,9)), 6);
        vc = 8'hFF;
        a = 18'h3FFFF; b = 18'h3FFFF; c = 18'h3FFFF; ctrl = 8'h0F; repeat (6) @(posedge clk);
        check("three full-scale inputs are limited", out, mdl(262143), 4);
        a = 18'd200000; b = 18'd100000; c = 18'd40000;
        ctrl = 8'h8F; repeat (6) @(posedge clk);                   // mute
        check("mute", out, 18'h20000, 0);
        ctrl = 8'h0E; repeat (6) @(posedge clk);                   // mixer disabled
        check("mixer disabled", out, 18'h20000, 0);
        ctrl = 8'h0F; master = 8'h00; repeat (6) @(posedge clk);
        check("master zero is mid-scale (0.3.0: the rail)", out, 18'h20000, 0);

        // ---- silence is mid-scale (0 in the PCM port) at any master volume, SID volume, gain
        // and enable combination (0.3.0 gave -1022 counts at master 255 and SID volume 255)
        begin : silence
            integer um, mi, vi, ci;
            reg [7:0] masters [0:4];
            reg [7:0] vols    [0:2];
            reg [7:0] ctrls   [0:3];
            masters[0] = 8'hFF; masters[1] = 8'h80; masters[2] = 8'h40; masters[3] = 8'h01; masters[4] = 8'h00;
            vols[0] = 8'hFF; vols[1] = 8'h80; vols[2] = 8'h00;
            ctrls[0] = 8'h0F; ctrls[1] = 8'h05; ctrls[2] = 8'h09; ctrls[3] = 8'h01;   // all, YM only, POKEY only, none
            rst = 1; repeat (2) @(posedge clk); rst = 0;
            a = 18'h20000; b = 18'd0; c = 18'd0; dcrm = 1; boost = 2'd0;
            for (um = 0; um < 2; um = um + 1)
                for (mi = 0; mi < 5; mi = mi + 1)
                    for (vi = 0; vi < 3; vi = vi + 1)
                        for (ci = 0; ci < 4; ci = ci + 1) begin
                            unity = um; master = masters[mi]; va = vols[vi]; vb = vols[vi]; vc = vols[vi]; ctrl = ctrls[ci];
                            repeat (6) @(posedge clk);
                            if (out !== 18'h20000) begin
                                $display("FAIL silence: unity=%0d master=%0d vol=%0d ctrl=%h: out=%0d want 131072", um, master, va, ctrl, out);
                                errors = errors + 1;
                            end
                        end
            $display("ok   silence is mid-scale for %0d combinations", 2*5*3*4);
            master = 8'hFF; va = 8'hFF; vb = 8'hFF; vc = 8'hFF; ctrl = 8'h05; unity = 1; dcrm = 1;
            rst = 1; repeat (2) @(posedge clk); rst = 0;
            // a YM2149 square wave, SID off, DC removed: the swing is symmetric around mid-scale
            // (0.3.0 clipped the negative half at 0)
            begin : ymsq
                integer k, lo, hi;
                lo = 999999; hi = -1;
                for (k = 0; k < 1600000; k = k + 1) begin
                    b = ((k / 500) % 2) ? 18'd100000 : 18'd0;
                    @(posedge clk);
                    if (k > 1400000) begin
                        if ($signed({1'b0, out}) < lo) lo = out;
                        if ($signed({1'b0, out}) > hi) hi = out;
                    end
                end
                if ((131072 - lo) > (hi - 131072) + 2000 || (131072 - lo) < 40000 || (hi - 131072) < 40000) begin
                    $display("FAIL YM-only square, SID off: min %0d max %0d (mid 131072) not symmetric", lo, hi);
                    errors = errors + 1;
                end else $display("ok   YM-only square, SID off: min %0d max %0d, both sides kept", lo, hi);
            end
            b = 18'd0; master = 8'hFF; dcrm = 0;
            rst = 1; repeat (2) @(posedge clk); rst = 0;
        end

        // ---- unity gain: each chip at full weight (>>8)
        unity = 1; a = 18'd100000; b = 18'd50000; c = 18'd20000; ctrl = 8'h0F; master = 8'hFF; repeat (6) @(posedge clk);
        check("unity: all three", out, mdl(131072 + sw(100000-131072,255,8) + sw(50000,255,8) + sw(20000,255,8)), 6);
        check_clip("unity: no clip when the sum fits", 0);
        ctrl = 8'h03; repeat (6) @(posedge clk);
        check("unity: sid only", out, mdl(131072 + sw(100000-131072,255,8)), 6);
        // The boost works on the SID's AC part: the DC tracker starts at mid-scale after a reset
        rst = 1; repeat (2) @(posedge clk); rst = 0; repeat (2) @(posedge clk);
        // silence (a = 0x20000) comes out as mid-scale at any boost
        a = 18'h20000; boost = 2'd3; repeat (6) @(posedge clk);
        check("unity: silent sid stays at mid-scale with boost x8", out, 131072, 0);
        // boost multiplies the swing around mid-scale
        a = 18'h20000 + 4000; boost = 2'd0; repeat (6) @(posedge clk);
        check("boost x1", out, mdl(131072 + sw(4000,255,8)), 6);
        boost = 2'd1; repeat (6) @(posedge clk);
        check("boost x2", out, mdl(131072 + sw(4000,255,8)*2), 8);
        boost = 2'd2; repeat (6) @(posedge clk);
        check("boost x4", out, mdl(131072 + sw(4000,255,8)*4), 12);
        boost = 2'd3; repeat (6) @(posedge clk);
        check("boost x8", out, mdl(131072 + sw(4000,255,8)*8), 20);
        a = 18'h20000 - 4000; repeat (6) @(posedge clk);
        check("boost x8, negative swing", out, mdl(131072 + sw(-4000,255,8)*8), 20);
        // half gain with boost: weight halves, boost still applies
        unity = 0; a = 18'h20000 + 4000; boost = 2'd2; repeat (6) @(posedge clk);
        check("half gain, boost x4", out, mdl(131072 + sw(4000,255,9)*4), 12);
        // the limiter clips on both sides and never wraps
        unity = 1; boost = 2'd3; a = 18'h20000 + 40000; repeat (6) @(posedge clk);
        check("boost x8 over full scale clips high", out, mdl(262143), 4);
        check_clip("clip flag on over-range", 1);
        a = 18'h20000 - 40000; repeat (6) @(posedge clk);
        check("boost x8 under zero clips low", out, mdl(-1), 0);
        check_clip("clip flag on under-range", 1);
        boost = 2'd0; a = 18'h3FFFF; b = 18'h3FFFF; c = 18'h3FFFF; ctrl = 8'h0F; repeat (6) @(posedge clk);
        check("unity: three full-scale inputs clip, not wrap", out, mdl(262143), 4);
        check_clip("unity: clip flag, three loud inputs", 1);
        a = 18'd200000; b = 18'd100000; c = 18'd40000; ctrl = 8'h8F; repeat (6) @(posedge clk);
        check("unity: mute", out, 18'h20000, 0);
        check_clip("unity: no clip flag while muted", 0);
        // DC removal: a SID that sits on a DC level (volume 15 puts it at about 35000) is boosted
        // about its own level, not about mid-scale. The tracker needs a few time constants.
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        ctrl = 8'h03; unity = 1; boost = 2'd2; a = 18'd35000; repeat (3000000) @(posedge clk);   // 11 time constants
        check("boost x4 with a SID DC level: silent SID settles to mid-scale", out, 131072, 400);
        // a square wave about that level: +-4000 around 35000 comes out as +-16000 around mid-scale
        a = 18'd39000; repeat (6) @(posedge clk);
        check("boost x4, SID square top, DC removed", out, mdl(131072 + sw(4000,255,8)*4), 400);
        a = 18'd31000; repeat (6) @(posedge clk);
        check("boost x4, SID square bottom, DC removed", out, mdl(131072 - sw(4000,255,8)*4), 400);
        boost = 2'd0; repeat (6) @(posedge clk);
        check("x1 passes the SID DC level unchanged (negative swing about mid-scale)", out, mdl(131072 + sw(31000 - 131072,255,8)), 6);
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        ctrl = 8'h0F; unity = 0; boost = 0;

        // DC removal for the YM2149 and the POKEY (dcrm = 1): the chip's own DC level is tracked and
        // only the swing is mixed, so a chip that sits on a DC level adds nothing and a square wave
        // about it comes out centred on mid-scale.
        rst = 1; repeat (2) @(posedge clk); rst = 0;
        dcrm = 1; unity = 1; boost = 2'd0; ctrl = 8'h0F; a = 18'd131072; b = 18'd40000; c = 18'd30000;
        repeat (3000000) @(posedge clk);                              // 11 time constants
        check("dcrm: YM and POKEY at a constant level: silent mix", out, 131072, 400);
        check("dcrm: YM around mid-scale at its DC level", b_ac, 131072, 400);
        check("dcrm: POKEY around mid-scale at its DC level", c_ac, 131072, 400);
        b = 18'd44000; repeat (6) @(posedge clk);
        check("dcrm: YM +4000 above its DC level (unity)", out, mdl(131072 + sw(4000,255,8)), 400);
        check("dcrm: YM around mid-scale, +4000", b_ac, 131072 + 4000, 400);
        b = 18'd36000; c = 18'd34000; repeat (6) @(posedge clk);
        check("dcrm: YM -4000, POKEY +4000 cancel", out, 131072, 400);
        b = 18'd0; c = 18'd0; repeat (6) @(posedge clk);
        check("dcrm: both chips switched to 0 swing down by their DC (unity)", out, mdl(131072 + sw(-40000,255,8) + sw(-30000,255,8)), 400);
        // volume of the chip scales the swing
        b = 18'd44000; c = 18'd30000; vb = 8'h80; repeat (6) @(posedge clk);
        check("dcrm: YM volume 128 halves the swing", out, mdl(131072 + sw(4000,128,8)), 400);
        vb = 8'hFF;
        // half gain
        unity = 0; repeat (6) @(posedge clk);
        check("dcrm: half gain halves the swing", out, mdl(131072 + sw(4000,255,9)), 400);
        // the SID joins the DC removal: volume 15 puts its idle level at 35349, a silent SID must be mid-scale
        unity = 1; a = 18'd35349; vb = 8'hFF; b = 18'd0; c = 18'd0; boost = 2'd0; repeat (3000000) @(posedge clk);
        check("dcrm: silent SID at volume 15 (DC 35349) mixes to mid-scale at boost x1", out, 131072, 400);
        check("dcrm: SID around mid-scale", a_ac, 131072, 400);
        a = 18'd39349; repeat (6) @(posedge clk);
        check("dcrm: SID +4000 above its DC level", out, mdl(131072 + sw(4000,255,8)), 400);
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
