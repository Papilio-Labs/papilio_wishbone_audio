# Hardware test (ESP32 + FPGA)

Checks `papilio_wishbone_audio` on a Papilio RetroCade.

## FPGA design

`fpga/` is a complete reference design (PlatformIO project `tests/hw/fpga`; sources, constraints and the Gowin project file are in `tests/hw/fpga/fpga/`; the audio library under test is this checkout):

| Address | Peripheral |
|---------|------------|
| `0x0000` (slot 0) | `wb_register_block` (bridge sanity check) |
| `0x0200` (slot 2) | `papilio_audio_wb` (SID, YM2149, POKEY, mixer, DAC on the audio jack) |

Build with `pio run -e fpga_oss` (open-source flow, needs GHDL on `PATH` or in the OSS CAD Suite) or `pio run -e fpga_gowin` inside `fpga/`, then load the bitstream into SRAM (`fpga_bitstream.bin` from the open-source flow). `fpga/fpga/constraints/audio.cst` is a copy of `gateware/constraints/papilio_retrocade.cst` (platform-gowin does not add library constraints); keep them in sync.

## ESP32 side

SPI pins: GPIO 1 (CLK), 2 (MOSI), 3 (CS), 4 (MISO). Do not use GPIO 10-13.

`pio run -e esp32` builds the test; `-e esp32_cli` adds the Papilio OS command line (`-DENABLE_PAPILIO_OS`): the tests run once, then you can type `audio help`. Open the serial monitor at 115200 baud.

The sketch prints `[PASS]` / `[FAIL]` lines and ends with `RESULT: PASS` or `RESULT: FAIL`:

1. the audio ID register (`0xA1`), the gateware version (0x02), the mixer MIXCFG reset value (0x31) and master volume readback, YM2149 register readback;
2. a tone from each chip in turn (SID sawtooth A4, YM2149 A4, POKEY divider 71): after each tone the gateware level meter (`0x0266`) must be at least 10, and 0 after the chip is silenced;
3. mute and unmute through the mixer: level 0 while muted, at least 10 after.
4. the capture buffer (gateware version 0x02, library 0.3.0): 1024 samples of the SID, the mix, the YM2149 and the POKEY are read with 32-bit reads and checked for swing and pitch (crossings of the mean); a muted mix captures silence, and the mix of a silent chip set captures 0 (within 2 counts) at master volume 255 and 128 and with the SID off (library 0.3.1).

The level meter measures the mixed signal inside the FPGA, just before the sigma-delta DAC. To hear it, plug headphones or an amplifier into the audio jack; the sketch prints `TONE:<chip>` before each tone so an audio capture can be lined up.
