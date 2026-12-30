// papilio_audio_mixer.v - volume control and three-input mixer
//
// The inputs are unsigned 18-bit samples (what the SID, the YM2149 and the POKEY cores
// produce). Each input is scaled by its own 8-bit volume (255 = full), the three are
// added, the sum is limited to 18 bits and scaled by the 8-bit master volume:
//
//   out = clip(a*vol_a>>g + b*vol_b>>g + c*vol_c>>g) * master >> 8
//
// g is the gain shift: unity = 1 gives g = 8 (each chip at full weight), unity = 0 gives
// g = 9 (each chip at half weight, the 0.2 behaviour). The limiter clips the sum to
// 0..2^18-1, so a loud mix clips and never wraps.
//
// SID boost (a_boost = 0..3 gives x1, x2, x4, x8). The SID output has a DC offset that
// moves with the SID volume register (mid-scale at volume 0, a quarter of the range at
// volume 15) and a sawtooth or pulse is unipolar on top of that, so a boost around
// mid-scale would push the SID off the scale. For x2 and up the mixer therefore removes
// the SID's DC first (a leaky integrator, time constant 2^18 clocks = 9.7 ms, corner
// about 16 Hz, always running so it is settled) and boosts the rest around mid-scale:
//   a_scaled = mid*vol>>g + ((a - dc) * vol >> g) << boost
// At x1 the SID passes unchanged, DC included (as in version 1). After a change of the
// SID volume or a new note the offset takes about 30 ms to settle. The YM2149 and POKEY
// cores are unipolar (silence is 0) and are not boosted.
//
// ctrl[0] enables the whole mixer, ctrl[1] / ctrl[2] / ctrl[3] enable input A / B / C
// and ctrl[7] mutes. Muted or disabled output is the mid-scale value (silence on an
// AC-coupled output). The output is registered. `clip` is high for the clocks where the
// limiter changed the sum.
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
    input  wire        unity,              // 1: unity gain (>>8), 0: half gain (>>9)
    input  wire [1:0]  a_boost,            // SID boost: x1, x2, x4, x8
    output reg  [17:0] out,
    output reg         clip                // limiter active
);
    localparam [17:0] MID = 18'h20000;

    wire on = ctrl[0] & ~ctrl[7];

    // SID DC tracker: dc_acc = dc * 2^18, dc_acc <= dc_acc + a - dc
    reg [35:0] a_dc_acc;
    wire [17:0] a_dc = a_dc_acc[35:18];
    always @(posedge clk) begin
        if (rst) a_dc_acc <= {MID, 18'b0};
        else     a_dc_acc <= a_dc_acc + {18'b0, a_in} - {18'b0, a_dc};
    end

    // SID: mid-scale part (a constant for the volume) plus the swing. With boost the swing is
    // taken about the SID's own DC level, without boost about mid-scale (as in version 1).
    wire signed [18:0] a_d   = (a_boost != 2'd0) ? ($signed({1'b0, a_in}) - $signed({1'b0, a_dc}))
                                                 : ($signed({1'b0, a_in}) - 19'sd131072);
    wire signed [8:0]  a_vol = {1'b0, vol_a};
    wire signed [27:0] a_p   = a_d * a_vol;
    wire signed [27:0] a_sh  = unity ? (a_p >>> 8) : (a_p >>> 9);
    wire signed [27:0] a_bs  = a_sh <<< a_boost;
    wire        [26:0] a_mid = unity ? {vol_a, 9'b0} : {1'b0, vol_a, 8'b0};   // 2^17 * vol >> g
    wire signed [27:0] a_tot = ctrl[1] ? ($signed({1'b0, a_mid}) + a_bs) : 28'sd0;

    // YM2149 and POKEY: unsigned, unboosted.
    wire [17:0] b = ctrl[2] ? b_in : 18'd0;
    wire [17:0] c = ctrl[3] ? c_in : 18'd0;
    wire [25:0] b_scaled = b * vol_b;                         // 18 + 8 bits
    wire [25:0] c_scaled = c * vol_c;
    wire [17:0] b_g = unity ? b_scaled[25:8] : {1'b0, b_scaled[25:9]};
    wire [17:0] c_g = unity ? c_scaled[25:8] : {1'b0, c_scaled[25:9]};

    wire signed [27:0] sum = a_tot + $signed({10'b0, b_g}) + $signed({10'b0, c_g});
    wire        over    = (sum > 28'sd262143);
    wire        under   = (sum < 28'sd0);
    wire [17:0] limited = over ? 18'h3FFFF : under ? 18'd0 : sum[17:0];
    wire [25:0] mastered = limited * master;                  // 18 + 8 bits

    always @(posedge clk) begin
        if (rst) begin
            out  <= MID;
            clip <= 1'b0;
        end else begin
            clip <= on & (over | under);
            if (on) out <= mastered[25:8];
            else    out <= MID;
        end
    end
endmodule
