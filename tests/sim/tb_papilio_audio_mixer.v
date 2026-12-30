`timescale 1ns/1ps
// Unit test: papilio_audio_mixer and papilio_audio_dac
module tb_papilio_audio_mixer;
    reg clk = 0;
    always #10 clk = ~clk;
    reg rst = 1;
    reg [17:0] a, b, c;
    reg [7:0] ctrl, master, va, vb, vc;
    wire [17:0] out;
    integer errors = 0;

    // Watchdog: a hung testbench ends as a failure instead of running forever.
    initial begin
        #2000000000;
        $display("FAIL tb_papilio_audio_mixer: watchdog timeout");
        $finish;
    end

    papilio_audio_mixer dut (.clk(clk), .rst(rst), .a_in(a), .b_in(b), .c_in(c), .ctrl(ctrl),
                             .master(master), .vol_a(va), .vol_b(vb), .vol_c(vc), .out(out));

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
        // each input at half weight, volumes 255/256 and master 255/256
        check("all three, full", out, ((200000*255/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 255/256, 6);
        va = 8'h80;      repeat (3) @(posedge clk);
        check("sid half volume", out, ((200000*128/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 255/256, 6);
        va = 8'hFF; master = 8'h80; repeat (3) @(posedge clk);
        check("master half", out, ((200000*255/256)/2 + (100000*255/256)/2 + (40000*255/256)/2) * 128/256, 6);
        master = 8'hFF; ctrl = 8'h05; repeat (3) @(posedge clk);   // enable + YM only
        check("ym only", out, (100000*255/256)/2 * 255/256, 6);
        ctrl = 8'h03; repeat (3) @(posedge clk);                   // enable + SID only
        check("sid only", out, (200000*255/256)/2 * 255/256, 6);
        ctrl = 8'h09; repeat (3) @(posedge clk);                   // enable + POKEY only
        check("pokey only", out, (40000*255/256)/2 * 255/256, 6);
        vc = 8'h40; repeat (3) @(posedge clk);
        check("pokey quarter volume", out, (40000*64/256)/2 * 255/256, 6);
        vc = 8'hFF;
        a = 18'h3FFFF; b = 18'h3FFFF; c = 18'h3FFFF; ctrl = 8'h0F; repeat (3) @(posedge clk);
        check("three full-scale inputs are limited", out, 18'h3FFFF * 255 / 256, 4);
        a = 18'd200000; b = 18'd100000; c = 18'd40000;
        ctrl = 8'h8F; repeat (3) @(posedge clk);                   // mute
        check("mute", out, 18'h20000, 0);
        ctrl = 8'h0E; repeat (3) @(posedge clk);                   // mixer disabled
        check("mixer disabled", out, 18'h20000, 0);
        ctrl = 8'h0F; master = 8'h00; repeat (3) @(posedge clk);
        check("master zero", out, 18'd0, 0);

        dac_density(18'h00000, 0);
        dac_density(18'h10000, 250);
        dac_density(18'h20000, 500);
        dac_density(18'h30000, 750);
        if (errors == 0) $display("PASS tb_papilio_audio_mixer");
        else             $display("FAIL tb_papilio_audio_mixer: %0d errors", errors);
        $finish;
    end
endmodule
