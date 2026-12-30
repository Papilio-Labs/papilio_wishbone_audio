# AI_SKILL.md - papilio_wishbone_audio

> **Scope:** library-specific guidance only.
> For general Papilio and Wishbone patterns see `papilio_dev_tools/AI_SKILL.md`; for simulation, testing and VCD analysis see `papilio_dev_tools/docs/`.

## Library purpose

Retro sound chips for the Papilio RetroCade: **SID 6581**, **YM2149** and **POKEY** in the FPGA, a **mixer** (unity or half gain, SID boost, limiter), a **level meter**, a **sigma-delta DAC** on the audio jack, a **48 kHz PCM port** (for the HDMI audio) and a **4096-sample capture buffer**. The ESP32 plays them over the Papilio Wishbone bus (`papilio_wishbone_bus`). The optional `audio` command group (`PapilioAudioOS`, papilio_os >= 0.4.0) lets an AI assistant play notes and check the result through the Papilio Loader MCP.

## Architecture

```
ESP32 (SPI, GPIO 1-4) -> WishboneSPI -> pwb_wb_system -> SLOT_CONNECT slot 2 (0x0200)
    papilio_audio_wb
      |- wb_sid6581_simple (VHDL) -> sid_6581 + sid_voice + sid_filters + sid_coeffs + sid_components
      |- wb_ym2149_simple  (VHDL)
      |- wb_pokey_simple   (VHDL)
      |- papilio_audio_mixer (3 inputs, gain, SID boost, limiter, master volume, mute) -> level meter
      |- papilio_audio_pcm + papilio_audio_decim -> pcm_l, pcm_r, pcm_valid (48 kHz, signed 16-bit, mono)
      |- papilio_audio_capture (4096 x 16-bit RAM, triggers, source select, PEAK, AVG)
      `- papilio_audio_dac (sigma-delta) -> AUDIO_T, AUDIO_R1 (pins R13, T14)
```

* One canonical top, `gateware/papilio_audio_wb.v`. The old ZPUino wrappers and test variants are in `gateware/archive/` (not built; exclude them with `board_build.fpga_exclude_sources = */gateware/archive/*`).
* The VHDL cores are converted by GHDL while the project builds (`--std=08`). No converted Verilog is stored. The converted cores have no parameters: the clock numbers (27 MHz) are constants in `wb_ym2149_simple.vhd`, `wb_pokey_simple.vhd` and the 1 MHz divider in `papilio_audio_wb.v`.
* Slot tier, slot 2, base `0x0200`, 128 bytes. It does not overlap HDMI (`0x2000`-`0x9FFF`), the SDRAM (`0x8000`) or DDR3 windows.
* The bus carries a byte in the low data byte: always use `wishboneWrite8` / `wishboneRead8` (the audio classes do).
* Firmware classes: `SID6581` (`V1`-`V3`), `YM2149` (`V1`-`V3`), `POKEY` (`CH1`-`CH4`), `AudioMixer`, `SIDPlayer`, `YMPlayer`, `PapilioAudioOS`. Constants: `WB_AUDIO_SID_BASE`, `WB_AUDIO_YM2149_BASE`, `WB_AUDIO_POKEY_BASE`, `WB_AUDIO_MIXER_BASE`, `PAPILIO_AUDIO_BASE_ADDR`.

## Register map (offsets from the block base, bytes)

| Offset | Name | Access | Description |
|--------|------|--------|-------------|
| `0x00`-`0x1C` | SID registers | W (read for `0x19`-`0x1C`) | standard SID layout: voice 1 `0x00`-`0x06`, voice 2 `0x07`-`0x0D`, voice 3 `0x0E`-`0x14`, filter `0x15`-`0x18` |
| `0x20`-`0x2D` | YM2149 registers 0-13 | R/W | tone periods, noise, mixer (`0x27`, active low), amplitudes (`0x28`-`0x2A`), envelope |
| `0x30` | CAP_CTRL | R/W | bit0 ARM (write 1, reads 0), bit1 threshold trigger, bits3:2 source (0 mix, 1 SID, 2 YM, 3 POKEY) |
| `0x31` | CAP_STATUS | RO | bit0 armed, bit1 capturing, bit2 done, bit3 clip (limiter clipped since the last PEAK read) |
| `0x32`-`0x33` | CAP_THRESH | R/W | signed 16-bit threshold |
| `0x34`-`0x35` | CAP_LEN | R/W | 1-4096 samples (reset 4096) |
| `0x36` | CAP_PTR_RST | W | read pointer to 0 |
| `0x37` | CAP_DATA_LO | RO | next sample: 8-bit read = low byte; 16-bit read = sample, +1; 32-bit read = two samples, +2 |
| `0x38` | CAP_DATA_HI | RO | high byte, pointer +1 |
| `0x39`-`0x3A` | PEAK | RO | largest abs sample since the last read (read of 0x39 clears), 0-32768 |
| `0x3B`-`0x3C` | AVG | RO | mean abs sample over 4096 samples |
| `0x40`-`0x4F` | POKEY registers | W, `0x4A` RANDOM read | AUDF1/AUDC1 ... AUDF4/AUDC4, AUDCTL `0x48` |
| `0x60` | MIX_CONTROL | R/W | bit0 mixer on, bit1 SID on, bit2 YM on, bit3 POKEY on, bit7 mute (reset `0x0F`) |
| `0x61` | MIX_MASTER | R/W | 0-255 (reset `0xFF`) |
| `0x62` | MIX_SID_VOL | R/W | 0-255 |
| `0x63` | MIX_YM_VOL | R/W | 0-255 |
| `0x64` | MIX_POKEY_VOL | R/W | 0-255 |
| `0x65` | MIX_STATUS | RO | bit0 output on, bit1 SID on, bit2 YM on, bit3 POKEY on |
| `0x66` | MIX_LEVEL | RO | peak-to-peak of the mixed signal over the last 9.7 ms, 0 = silence |
| `0x67` | MIXCFG | R/W | bit0 unity gain (1) or half gain (0), bits2:1 SID boost x1/x2/x4/x8, bit3 DC removal for YM/POKEY, bit4 jack on, bit5 PCM on (reset `0x39`) |
| `0x70` | ID | RO | `0xA1` |
| `0x71` | VERSION | RO | `0x02` |

Everything else (`0x3D`-`0x3F`, `0x50`-`0x5F`, `0x68`-`0x6F`, `0x72`-`0x7F`) reads 0 and ignores writes. Full register description in `gateware/README.md`.

PCM port (ports of `papilio_audio_wb`, not registers): `pcm_l`, `pcm_r` signed 16-bit, mono, `pcm_valid` one-clock strobe in the 27 MHz domain at 48 kHz on average; HDMI audio takes it with an async FIFO. Details in `gateware/README.md`.

## How to play and check (CLI / MCP)

```
audio status               # ID 0xA1 = gateware present
audio sid 60 saw           # middle C on the SID
wishbone_read 0x0266       # level meter: >= 10 while a tone plays, 0 when silent
audio ym 69                # A4 on the YM2149
audio pokey 71             # about 444 Hz on the POKEY
audio stop
audio gain half            # back to the 0.2 level (unity is the default, twice as loud)
audio boost 4              # SID swing x4 (its DC level is removed first), the limiter clips what does not fit
audio out jack             # jack|pcm|both
audio dc off               # raw unipolar YM2149/POKEY (default on: DC removed, tones centred)
audio capture sid          # 4096 samples of the SID: CAPTURE/PEAK/AVG/DATA(base64 int16 LE)/END lines
```

`audio capture` is how to hear the result without a speaker: it records what the gateware really produces (source `mix` is what the jack and PCM carry; `sid`, `ym`, `pokey` are the chip outputs before the mixer) and the Loader MCP tool `audio_capture` turns it into peak, RMS, dominant frequency and a clipping count. The YM2149 and POKEY are unipolar: remove the mean before judging them.

With the loader MCP the tools are `audio_status`, `audio_sid`, `audio_ym`, `audio_pokey`, `audio_volume`, `audio_mute`, `audio_stop`, `audio_help` (`audio_gain`, `audio_boost`, `audio_out` and the analysing `audio_capture` tool when the firmware has papilio_wishbone_audio 0.3.0); `wishbone_read` / `wishbone_write` give raw access. Check sound without a speaker by reading `0x0266` (`wishbone_read 0x0266`). `audio tutorial` is hidden in machine mode.

## Adding a feature

* **New register:** add it in `papilio_audio_wb.v` (write decode, read mux, header comment), then in `library.json` (`papilio.wishbone.registers`), the register tables in `gateware/README.md` and here, and the matching constant in `AudioMixer.h` / the class that uses it. The simulation test (`tests/sim/tb_papilio_audio_wb.v`) and the hardware test (`tests/hw/main_audio_test.cpp`) should read it back.
* **New chip:** add a `wb_<chip>_simple` core with the same simple 8-bit ports (`wb_adr_i[4:0]`, `wb_dat_i`, `wb_dat_o`, `wb_we_i`, `wb_cyc_i`, `wb_stb_i`, 18-bit unsigned `audio_data`), decode a 16-byte or 32-byte area in `papilio_audio_wb.v` (free: `0x3D`-`0x3F`, `0x50`-`0x5F`), add an input to the mixer, a firmware class, an OS command, and a tone to the hardware test. Add the VHDL file to `run_all_sims.py`.
* **Different slot:** change the number in `SLOT_CONNECT` and define `PAPILIO_AUDIO_BASE_ADDR`.

## Keeping firmware and gateware in step

The register offsets live in three places that must agree: `papilio_audio_wb.v` (header comment and decode), the firmware headers (`PapilioAudio.h` offsets; `SID6581.h`, `YM2149.h`, `POKEY.h`, `AudioMixer.h` register constants) and the tables in `library.json`, `gateware/README.md`, `README.md` and this file. Change all together and run `python run_all_tests.py`.

## Build and test

```
python run_all_tests.py --sim-only          # needs iverilog and GHDL; about 40 minutes (the PCM rate test simulates one second of the clock)
cd tests/hw/fpga && pio run -e fpga_oss     # open-source flow, GHDL on PATH
cd tests/hw/fpga && pio run -e fpga_gowin   # Gowin EDA
cd tests/hw && pio run -e esp32             # test sketch (esp32_cli adds the command line)
```

Load the FPGA design into SRAM first (`fpga_bitstream.bin`, never write the FPGA flash for tests), then flash the ESP32 sketch and read `RESULT: PASS` on the serial port.

## Troubleshooting

| Symptom | Likely cause |
|---------|--------------|
| `audio status` says ID NOT FOUND | the FPGA design has no `papilio_audio_wb` in slot 2, or `PAPILIO_AUDIO_BASE_ADDR` does not match the slot, or the SPI link is down (GPIO 1-4; never 10-13) |
| Level meter is 0 while a note plays | mixer muted or the chip disabled in `MIX_CONTROL` (`0x60`), master volume 0, SID volume register (`0x18`) 0, or the YM2149 mixer register `0x27` still has the channel's tone bit set |
| SID is silent after power-up | `sid.begin()` was not called (the filter registers must be written once), or the voice gate is off |
| Build: "VHDL sources found but GHDL was not found" | install GHDL (winget `ghdl.ghdl.ucrt64.mcode`) or put the OSS CAD Suite on `PATH` |
| Build: unconstrained `AUDIO_T` | copy `gateware/constraints/papilio_retrocade.cst` into the project's `fpga/constraints/` |
| Build: duplicate modules | exclude `gateware/archive/` (`board_build.fpga_exclude_sources = */gateware/archive/*`) |
| Simulation shows `X` on the SID output | the SID filter registers were never written; write all SID registers once, or use the runner (it zeroes the flip-flops like an FPGA) |
| Notes are about 4 % sharp or flat | the bus clock is not 27 MHz |
