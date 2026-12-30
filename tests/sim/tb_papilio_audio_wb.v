`timescale 1ns/100ps
// System test of papilio_audio_wb: bus accesses in, SID and YM2149 audio out.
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
    task measure(input integer which, input integer ms);   // which: 0 SID, 1 YM, 2 POKEY
        integer n, t;
        begin
            vmin = 262143; vmax = 0; ncross = 0;
            // first pass: range (ms/2), second pass: crossings of the mid level
            for (t = 0; t < ms * 27000 / 2; t = t + 1) begin
                @(posedge clk);
                sig = (which == 2) ? dut.pokey_audio : which ? dut.ym_audio : dut.sid_audio;
                if (sig < vmin) vmin = sig;
                if (sig > vmax) vmax = sig;
            end
            mid = (vmin + vmax) / 2; prev_above = (sig > mid);
            for (t = 0; t < ms * 27000 / 2; t = t + 1) begin
                @(posedge clk);
                sig = (which == 2) ? dut.pokey_audio : which ? dut.ym_audio : dut.sid_audio;
                if (sig > mid && !prev_above) ncross = ncross + 1;
                prev_above = (sig > mid);
            end
        end
    endtask

    initial begin
        repeat (8) @(posedge clk); rst = 0;
        repeat (8) @(posedge clk);

        // --- identification and reset values of the mixer
        expect8("ID", 16'h0070, 8'hA1);
        expect8("version",        16'h0071, 8'h01);
        expect8("mixer control",  16'h0060, 8'h0F);
        expect8("mixer master",   16'h0061, 8'hFF);
        expect8("reserved", 16'h0050, 8'h00);
        expect8("reserved", 16'h0030, 8'h00);
        wb_write(16'h0063, 8'h55);
        expect8("mixer ym volume", 16'h0063, 8'h55);
        wb_write(16'h0063, 8'hFF);
        expect8("mixer status",   16'h0065, 8'h0F);
        // The base address of the slot does not matter: address 0x0200 + offset works the same
        expect8("ID via slot 2",  16'h0270, 8'hA1);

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
        wb_write(16'h0260, 8'h07);
        if (aud_t !== aud_r) begin $display("FAIL left/right differ"); errors = errors + 1; end

        if (errors == 0) $display("PASS tb_papilio_audio_wb");
        else             $display("FAIL tb_papilio_audio_wb: %0d errors", errors);
        $finish;
    end
endmodule
