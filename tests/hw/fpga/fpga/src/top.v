// Reference FPGA design for the papilio_wishbone_audio hardware test.
//   slot 0 (0x0000)  wb_register_block   (bridge sanity check)
//   slot 2 (0x0200)  papilio_audio_wb    (SID 6581 + YM2149 + mixer + sigma-delta DAC, audio jack)
module top (
    input  wire clk_27mhz,
    input  wire spi_sclk,
    input  wire spi_mosi,
    output wire spi_miso,
    input  wire spi_cs_n,
    output wire AUDIO_T,
    output wire AUDIO_R1
);
    wire clk = clk_27mhz;
    localparam NUM_SLOTS = 8;
    wire rst;
    `include "pwb_bus_wires.vh"

    pwb_wb_system #(.NUM_SLOTS(NUM_SLOTS)) bus (
        .clk(clk), .rst_o(rst),
        .spi_sclk(spi_sclk), .spi_mosi(spi_mosi), .spi_miso(spi_miso), .spi_cs_n(spi_cs_n),
        `PWB_SLOT_PORTS
        ,`PWB_EXT_PORTS
    );

    `SLOT_CONNECT(0, wb_register_block, slot0_regs)
    );
    `SLOT_CONNECT(2, papilio_audio_wb, slot2_audio),
        .AUDIO_T(AUDIO_T),
        .AUDIO_R1(AUDIO_R1)
    );
endmodule
