// papilio_audio_mixer.v - volume control and three-input mixer
//
// The inputs are unsigned 18-bit samples (what the SID, the YM2149 and the POKEY cores
// produce). Each input is scaled by its own 8-bit volume (255 = full), the three are
// added at half weight each, the sum is limited to 18 bits and scaled by the 8-bit
// master volume:
//
//   out = min(2^18-1, (a*vol_a>>9) + (b*vol_b>>9) + (c*vol_c>>9)) * master >> 8
//
// ctrl[0] enables the whole mixer, ctrl[1] / ctrl[2] / ctrl[3] enable input A / B / C
// and ctrl[7] mutes. Muted or disabled output is the mid-scale value (silence on an
// AC-coupled output). The output is registered.
//
// License: GPL-3.0 (see library.json)

module papilio_audio_mixer (
    input  wire        clk,
    input  wire        rst,                // active high, synchronous
    input  wire [17:0] a_in,
    input  wire [17:0] b_in,
    input  wire [17:0] c_in,
    input  wire [7:0]  ctrl,
    input  wire [7:0]  master,
    input  wire [7:0]  vol_a,
    input  wire [7:0]  vol_b,
    input  wire [7:0]  vol_c,
    output reg  [17:0] out
);
    localparam [17:0] MID = 18'h20000;

    wire on = ctrl[0] & ~ctrl[7];
    wire [17:0] a = ctrl[1] ? a_in : 18'd0;
    wire [17:0] b = ctrl[2] ? b_in : 18'd0;
    wire [17:0] c = ctrl[3] ? c_in : 18'd0;

    wire [25:0] a_scaled = a * vol_a;                         // 18 + 8 bits
    wire [25:0] b_scaled = b * vol_b;
    wire [25:0] c_scaled = c * vol_c;
    wire [19:0] sum      = {3'b0, a_scaled[25:9]} + {3'b0, b_scaled[25:9]} + {3'b0, c_scaled[25:9]};
    wire [17:0] limited  = (sum > 20'h3FFFF) ? 18'h3FFFF : sum[17:0];
    wire [25:0] mastered = limited * master;                  // 18 + 8 bits

    always @(posedge clk) begin
        if (rst)     out <= MID;
        else if (on) out <= mastered[25:8];
        else         out <= MID;
    end
endmodule
