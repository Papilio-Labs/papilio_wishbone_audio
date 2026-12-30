// papilio_audio_decim.v - accumulate-and-dump decimator (window average)
//
// Adds the 18-bit input x on every clock. On the clock where `tick` is high the window
// ends: the sum of the last `n` clocks (n = 562 or 563, given with the tick) is divided by
// n by a 28-step serial divider and `avg` / `valid` appear about 30 clocks later.
// `valid` is a one-clock strobe, `avg` holds until the next window. A constant input
// gives exactly that constant. The divider is serial so the block needs no multiplier.
//
// License: GPL-3.0 (see library.json)

module papilio_audio_decim (
    input  wire        clk,
    input  wire        rst,               // active high, synchronous
    input  wire        tick,              // last clock of a window
    input  wire [9:0]  n,                 // clocks in the window, valid while tick is high
    input  wire [17:0] x,
    output reg         valid,
    output reg  [17:0] avg
);
    reg  [27:0] acc;                      // 18 bits * 563 clocks < 2^28
    reg  [27:0] dq;                       // dividend shifting out, quotient shifting in
    reg  [10:0] rem;
    reg  [9:0]  div_n;
    reg  [4:0]  cnt;
    reg         busy;

    wire [10:0] rem_sh = {rem[9:0], dq[27]};
    wire        ge     = (rem_sh >= {1'b0, div_n});

    always @(posedge clk) begin
        valid <= 1'b0;
        if (rst) begin
            acc <= 28'd0; dq <= 28'd0; rem <= 11'd0; div_n <= 10'd1;
            cnt <= 5'd0; busy <= 1'b0; avg <= 18'd0;
        end else begin
            if (tick) begin
                dq    <= acc + x;
                acc   <= 28'd0;
                div_n <= n;
                rem   <= 11'd0;
                cnt   <= 5'd0;
                busy  <= 1'b1;
            end else begin
                acc <= acc + x;
                if (busy) begin
                    rem <= ge ? (rem_sh - {1'b0, div_n}) : rem_sh;
                    dq  <= {dq[26:0], ge};
                    cnt <= cnt + 5'd1;
                    if (cnt == 5'd27) begin         // last step: the quotient is complete
                        busy  <= 1'b0;
                        avg   <= {dq[16:0], ge};
                        valid <= 1'b1;
                    end
                end
            end
        end
    end

endmodule
