// papilio_audio_dac.v - first-order sigma-delta DAC (1-bit output)
//
// Turns an unsigned BITS-bit sample into a 1-bit stream. Put a low-pass filter
// on the pin (the Papilio RetroCade audio jack already has one). Same structure
// as the Xilinx XAPP154 delta-sigma DAC. Plain Verilog, no vendor primitives.
//
// Sample 0 gives an all-zero stream, the maximum sample an almost all-one stream
// and the mid value a 50 % stream.
//
// License: GPL-3.0 (see library.json)

module papilio_audio_dac #(
    parameter BITS = 18
) (
    input  wire            clk,
    input  wire            rst,          // active high, synchronous
    input  wire [BITS-1:0] data_in,
    output reg             dac_out
);
    // The accumulator is two bits wider than the sample: the top bit is the output.
    reg  [BITS+1:0] sigma;
    wire [BITS+1:0] delta  = {sigma[BITS+1], sigma[BITS+1], {BITS{1'b0}}};
    wire [BITS+1:0] sum    = {2'b00, data_in} + delta + sigma;

    always @(posedge clk) begin
        if (rst) begin
            sigma   <= {1'b1, {(BITS+1){1'b0}}};
            dac_out <= 1'b0;
        end else begin
            sigma   <= sum;
            dac_out <= sigma[BITS+1];
        end
    end
endmodule
