// papilio_audio_pcm.v - 48 kHz PCM output of the mixed audio
//
// Takes the 18-bit unsigned mixer output, averages it over each window of a 48 kHz sample
// period (accumulate and dump, see papilio_audio_decim) and outputs the average as a
// signed 16-bit sample: (average - mid-scale), top 16 bits. The sample period is
// 27 MHz / 48 kHz = 562.5 clocks, made by a fractional accumulator, so the windows are
// 562 and 563 clocks long alternately and the rate is exactly 48 000 samples per second.
//
//   pcm_l, pcm_r   signed 16-bit, mono (L = R). They change on the clock edge where
//                  pcm_valid rises and hold until the next sample, so they are valid
//                  while pcm_valid is high. Zero when pcm_on is low.
//   pcm_valid      one-clock strobe in the clk (27 MHz) domain, 48 kHz on average
//
// A consumer in another clock domain (HDMI audio, pixel clock) takes the sample with an
// asynchronous FIFO: write {pcm_l} when pcm_valid is high.
//
// The window timing (tick, n) and the mix average are also outputs, so the capture block
// can run a second decimator in step with this one.
//
// License: GPL-3.0 (see library.json)

module papilio_audio_pcm (
    input  wire        clk,                 // 27 MHz
    input  wire        rst,                 // active high, synchronous
    input  wire [17:0] mix_in,              // mixer output, unsigned, mid-scale = 2^17
    input  wire        pcm_on,

    output reg  signed [15:0] pcm_l,
    output reg  signed [15:0] pcm_r,
    output reg         pcm_valid,

    output wire        tick,                // last clock of a window
    output wire [9:0]  n,                   // clocks in this window (562 or 563)
    output wire [17:0] mix_avg,             // window average of mix_in (unsigned)
    output wire        mix_avg_valid
);
    // Fractional accumulator: +48 per clock, a window ends when it reaches 27000
    // (48 000 / 27 000 000 = 48 / 27 000): every 562.5 clocks.
    reg  [15:0] fa;
    reg  [9:0]  wcnt;
    wire [15:0] fa_next = fa + 16'd48;
    assign tick = (fa_next >= 16'd27000);
    assign n    = wcnt;

    always @(posedge clk) begin
        if (rst) begin
            fa   <= 16'd0;
            wcnt <= 10'd1;
        end else begin
            fa   <= tick ? (fa_next - 16'd27000) : fa_next;
            wcnt <= tick ? 10'd1 : (wcnt + 10'd1);
        end
    end

    papilio_audio_decim u_dec (
        .clk(clk), .rst(rst), .tick(tick), .n(n), .x(mix_in),
        .valid(mix_avg_valid), .avg(mix_avg)
    );

    always @(posedge clk) begin
        if (rst) begin
            pcm_l <= 16'sd0; pcm_r <= 16'sd0; pcm_valid <= 1'b0;
        end else begin
            pcm_valid <= mix_avg_valid;
            if (mix_avg_valid) begin
                // (average - 2^17) >> 2: flip the top bit, keep the top 16 bits
                pcm_l <= pcm_on ? {~mix_avg[17], mix_avg[16:2]} : 16'sd0;
                pcm_r <= pcm_on ? {~mix_avg[17], mix_avg[16:2]} : 16'sd0;
            end
        end
    end
endmodule
