// papilio_audio_mixer.v - volume control and three-input mixer
//
// The inputs are unsigned 18-bit samples (what the SID, the YM2149 and the POKEY cores
// produce). Each input is scaled by its own 8-bit volume (255 = full), the three are
// added, the sum is limited to 18 bits and scaled by the 8-bit master volume:
//
//   mix = clip(MID + (a-mid)*vol_a>>g + b*vol_b>>g + c*vol_c>>g)
//   out = MID + (mix - MID) * master >> 8
//
// MID (mid-scale, 2^17) is a constant that belongs to no chip: it does not depend on the SID
// volume, on which chips are enabled or on the gain, and the master volume scales the
// swing around it. So silence is exactly MID (0 in the PCM port) at any master volume.
// (0.3.0 carried MID in the SID term, scaled by the SID volume, and scaled it by the master
// volume as well, so silence was 0.8% low at full volume and moved with the volumes.)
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
// At x1 without DC removal the SID passes unchanged, DC included (as in version 1). After a change of the
// SID volume or a new note the offset takes about 30 ms to settle.
//
// DC removal (dcrm = 1) for the SID, the YM2149 and the POKEY. The SID uses its tracker at every
// boost, so a silent SID is mid-scale whatever its volume register.
// YM2149 and POKEY: Their cores are unipolar (silence is 0, a tone
// swings between 0 and a positive peak), so with dcrm = 0 they are added as they are (the
// behaviour of version 1). With dcrm = 1 each has its own DC tracker (the same leaky integrator
// as the SID's) and only the swing around it is mixed: (b - dc) * vol >> g, signed, no mid-scale
// of its own. A silent chip adds nothing and a tone is centred on zero, so the mix has headroom
// on both sides. b_ac / c_ac are the same signals as 18-bit values around mid-scale (for the
// capture buffer). The YM2149 and POKEY are not boosted.
//
// ctrl[0] enables the whole mixer, ctrl[1] / ctrl[2] / ctrl[3] enable input A / B / C
// and ctrl[7] mutes. Muted or disabled output is the mid-scale value (silence on an
// AC-coupled output). The output is registered. `clip` is high for the clocks where the
// limiter changed the sum.
//
// License: MIT (see library.json)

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
    input  wire        dcrm,               // 1: remove the DC of the YM2149 and the POKEY
    output wire [17:0] a_ac,               // SID around mid-scale (DC removed)
    output wire [17:0] b_ac,               // YM2149 around mid-scale (DC removed)
    output wire [17:0] c_ac,               // POKEY around mid-scale (DC removed)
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
    wire        a_trk = (a_boost != 2'd0) || dcrm;     // use the tracked DC level (boost or DC removal)
    wire signed [18:0] a_d   = a_trk ? ($signed({1'b0, a_in}) - $signed({1'b0, a_dc}))
                                                 : ($signed({1'b0, a_in}) - 19'sd131072);
    wire signed [8:0]  a_vol = {1'b0, vol_a};
    wire signed [27:0] a_p   = a_d * a_vol;
    wire signed [27:0] a_sh  = unity ? (a_p >>> 8) : (a_p >>> 9);
    wire signed [27:0] a_bs  = a_sh <<< a_boost;
    // MID is added once, in the limiter stage. The SID term is its swing only.
    wire signed [27:0] a_tot = ctrl[1] ? a_bs : 28'sd0;

    // YM2149 and POKEY: unsigned, unboosted. Silence is 0, so the tracker starts at 0.
    reg [35:0] b_dc_acc, c_dc_acc;
    wire [17:0] b_dc = b_dc_acc[35:18];
    wire [17:0] c_dc = c_dc_acc[35:18];
    always @(posedge clk) begin
        if (rst) begin
            b_dc_acc <= 36'd0;
            c_dc_acc <= 36'd0;
        end else begin
            b_dc_acc <= b_dc_acc + {18'b0, b_in} - {18'b0, b_dc};
            c_dc_acc <= c_dc_acc + {18'b0, c_in} - {18'b0, c_dc};
        end
    end
    // the chip around mid-scale, limited to the 18-bit range (for the capture buffer)
    wire signed [19:0] a_mid_ac = $signed({2'b0, a_in}) - $signed({2'b0, a_dc}) + 20'sd131072;
    assign a_ac = (a_mid_ac > 20'sd262143) ? 18'h3FFFF : (a_mid_ac < 20'sd0) ? 18'd0 : a_mid_ac[17:0];
    wire signed [19:0] b_mid = $signed({2'b0, b_in}) - $signed({2'b0, b_dc}) + 20'sd131072;
    wire signed [19:0] c_mid = $signed({2'b0, c_in}) - $signed({2'b0, c_dc}) + 20'sd131072;
    assign b_ac = (b_mid > 20'sd262143) ? 18'h3FFFF : (b_mid < 20'sd0) ? 18'd0 : b_mid[17:0];
    assign c_ac = (c_mid > 20'sd262143) ? 18'h3FFFF : (c_mid < 20'sd0) ? 18'd0 : c_mid[17:0];

    // One multiplier per chip. dcrm = 0: the raw unsigned value (as in version 1);
    // dcrm = 1: the swing around the chip's DC level, signed.
    wire signed [18:0] b_x  = !ctrl[2] ? 19'sd0 : dcrm ? ($signed({1'b0, b_in}) - $signed({1'b0, b_dc})) : $signed({1'b0, b_in});
    wire signed [18:0] c_x  = !ctrl[3] ? 19'sd0 : dcrm ? ($signed({1'b0, c_in}) - $signed({1'b0, c_dc})) : $signed({1'b0, c_in});
    wire signed [27:0] b_p  = b_x * $signed({1'b0, vol_b});
    wire signed [27:0] c_p  = c_x * $signed({1'b0, vol_c});
    wire signed [27:0] b_t  = unity ? (b_p >>> 8) : (b_p >>> 9);
    wire signed [27:0] c_t  = unity ? (c_p >>> 8) : (c_p >>> 9);

    // Three pipeline stages keep the 27 MHz path short: the three weighted terms, the sum with the
    // limiter, and the master volume. The output is three clocks behind the inputs.
    reg signed [27:0] a_r, b_r, c_r;
    reg signed [17:0] lim_r;                                  // limited mix minus MID
    reg               clip_r, on_r, on_r2;
    wire signed [27:0] sum = a_r + b_r + c_r + 28'sd131072;   // + MID
    wire        over    = (sum > 28'sd262143);
    wire        under   = (sum < 28'sd0);
    wire [17:0] limited = over ? 18'h3FFFF : under ? 18'd0 : sum[17:0];
    wire signed [17:0] limited_ac = {~limited[17], limited[16:0]};   // limited - MID
    wire signed [26:0] mastered = lim_r * $signed({1'b0, master});   // 18 + 9 bits, signed
    wire signed [18:0] swing    = mastered >>> 8;                    // -130560 .. 130559

    always @(posedge clk) begin
        if (rst) begin
            a_r <= 28'sd0; b_r <= 28'sd0; c_r <= 28'sd0;
            lim_r <= 18'sd0; clip_r <= 1'b0; on_r <= 1'b0; on_r2 <= 1'b0;
            out  <= MID;
            clip <= 1'b0;
        end else begin
            a_r <= a_tot; b_r <= b_t; c_r <= c_t;
            lim_r <= limited_ac; clip_r <= over | under; on_r <= on;
            on_r2 <= on_r;
            clip <= on_r2 & clip_r;
            if (on_r2) out <= {~swing[17], swing[16:0]};   // MID + swing
            else      out <= MID;
        end
    end
endmodule
