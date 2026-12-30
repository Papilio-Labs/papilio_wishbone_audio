# papilio_wishbone_audio gateware

One canonical top module, `papilio_audio_wb`, holds everything: a SID 6581, a YM2149, a POKEY, a mixer, a level meter and a sigma-delta DAC for the audio jack. It is one slave in a slot of the Papilio Wishbone bus.

```verilog
`SLOT_CONNECT(2, papilio_audio_wb, slot2_audio),
    .AUDIO_T(AUDIO_T),
    .AUDIO_R1(AUDIO_R1)
);
```

Slot 2 puts the block at bus address `0x0200`. Any free slot works (`wishboneSlotBaseAddress(slot, base)` gives the address; define `PAPILIO_AUDIO_BASE_ADDR` to match in the firmware). The block uses slot-tier addresses only, so it never overlaps the HDMI window (`0x2000`-`0x9FFF`) or the SDRAM and DDR3 windows. The bus clock must be 27 MHz (the RetroCade clock).

## Files

| File | What it is |
|------|------------|
| `papilio_audio_wb.v` | canonical top: bus slave, SID, YM2149, mixer, level meter, DAC |
| `papilio_audio_mixer.v`, `papilio_audio_dac.v` | mixer and sigma-delta DAC (plain Verilog) |
| `wb_sid6581_simple.vhd` | SID wrapper (VHDL) |
| `sid_6581.vhd`, `sid_voice.vhd`, `sid_filters.vhd`, `sid_coeffs.vhd`, `sid_components.vhd` | the SID core (VHDL) |
| `wb_ym2149_simple.vhd` | YM2149 core (VHDL) |
| `wb_pokey_simple.vhd` | POKEY core (VHDL) |
| `constraints/papilio_retrocade.cst` | audio jack pins of the RetroCade (`AUDIO_T` R13, `AUDIO_R1` T14) |
| `archive/` | ZPUino wrappers and old test variants, not built |

The VHDL files are converted to Verilog by GHDL while the project builds (open-source flow: Yosys + nextpnr + Apicula; Gowin EDA reads VHDL itself). No converted Verilog is stored in the repository. The platform builder converts the VHDL with `--std=08`; for that, `sid_voice.vhd` renames its state `release` to `release_st` (`release` is a reserved word in VHDL-2008).

platform-gowin does not add library constraints for you: copy `gateware/constraints/papilio_retrocade.cst` to your project's `fpga/constraints/`.

## Register map

All registers are bytes. Use 8-bit bus accesses (`wishboneWrite8` / `wishboneRead8`); the value is in the low byte. Offsets are from the block base address (`0x0200` in slot 2).

| Offset | Block |
|--------|-------|
| `0x00`-`0x1F` | SID 6581 |
| `0x20`-`0x2F` | YM2149 |
| `0x30`-`0x3F` | reserved (read 0, writes ignored) |
| `0x40`-`0x4F` | POKEY |
| `0x50`-`0x5F` | reserved |
| `0x60`-`0x66` | mixer |
| `0x70`, `0x71` | ID and version |

### SID 6581 (`0x00`-`0x1C`)

The standard SID layout. Write-only unless noted.

| Offset | Register |
|--------|----------|
| `0x00`, `0x01` | voice 1 frequency low, high |
| `0x02`, `0x03` | voice 1 pulse width low, high (12 bits) |
| `0x04` | voice 1 control (bit0 gate, 1 sync, 2 ring mod, 3 test, 4 triangle, 5 saw, 6 pulse, 7 noise) |
| `0x05`, `0x06` | voice 1 attack/decay, sustain/release |
| `0x07`-`0x0D` | voice 2, same layout |
| `0x0E`-`0x14` | voice 3, same layout |
| `0x15`, `0x16` | filter cutoff low (3 bits), high |
| `0x17` | filter resonance (high nibble) and voice routing (low bits) |
| `0x18` | filter mode (high nibble) and master volume (low nibble) |
| `0x19`, `0x1A` | paddles (read, always 0 here) |
| `0x1B`, `0x1C` | voice 3 oscillator and envelope (read) |

Frequency register: `f = value * 1 MHz / 2^24`, so A4 (440 Hz) is `0x1CD6`. The core runs on a 1 MHz clock that the top module makes by dividing the bus clock by 27. The filter registers have no reset value inside the core; write all registers once after power-up (`SID6581::begin()` does).

### YM2149 (`0x20`-`0x2D`)

| Offset | Register |
|--------|----------|
| `0x20`, `0x21` | channel A tone period low, high (4 bits) |
| `0x22`, `0x23` | channel B tone period |
| `0x24`, `0x25` | channel C tone period |
| `0x26` | noise period (5 bits) |
| `0x27` | mixer: bits 0-2 tone off for A-C, bits 3-5 noise off for A-C (0 = on) |
| `0x28`-`0x2A` | amplitude A-C (bits 0-3 level, bit 4 envelope) |
| `0x2B`, `0x2C` | envelope period low, high |
| `0x2D` | envelope shape (writing restarts the envelope) |

Tone frequency is `2 MHz / (16 * period)`; the 2 MHz clock is made from the 27 MHz bus clock with a fractional divider, so it is exact on average.

### POKEY (`0x40`-`0x4F`)

| Offset | Register |
|--------|----------|
| `0x40`, `0x42`, `0x44`, `0x46` | AUDF1-4: channel frequency dividers |
| `0x41`, `0x43`, `0x45`, `0x47` | AUDC1-4: distortion (bits 5-7), volume-only (bit 4), volume (bits 0-3) |
| `0x48` | AUDCTL: clock selection, channel joining, high-pass filters, poly 9 |
| `0x4A` | RANDOM (read) |
| `0x49`, `0x4B`-`0x4F` | STIMER, SKRES, POTGO, SEROUT, IRQEN, SKCTL are accepted but have no effect here (no keyboard, serial, pots or interrupts) |

The core runs from a 1.79 MHz clock enable made from the 27 MHz bus clock. A pure tone is about `64 kHz / (2 * (AUDF + 1))`: divider 71 gives 444 Hz.

### Mixer (`0x60`-`0x66`)

| Offset | Name | Description | Reset |
|--------|------|-------------|-------|
| `0x60` | CONTROL | bit0 mixer on, bit1 SID on, bit2 YM2149 on, bit3 POKEY on, bit7 mute | `0x0F` |
| `0x61` | MASTER | master volume 0-255 | `0xFF` |
| `0x62` | SID volume | 0-255 | `0xFF` |
| `0x63` | YM volume | 0-255 | `0xFF` |
| `0x64` | POKEY volume | 0-255 | `0xFF` |
| `0x65` | STATUS (read) | bit0 mixer output on, bit1 SID on, bit2 YM2149 on, bit3 POKEY on | |
| `0x66` | LEVEL (read) | peak-to-peak level of the mixed signal over the last 9.7 ms, 0-255, 0 = silence | |

The mixer adds the three chips at half weight each, limits the sum to the DAC range (it can only clip when all three play at full scale), scales by the master volume and feeds the DAC. A muted or disabled mixer outputs mid-scale. LEVEL lets software (or an AI over the Papilio OS CLI) check that a tone reaches the output without a speaker.

### ID (`0x70`, `0x71`)

`0x70` reads `0xA1` when this gateware is loaded, `0x71` is the gateware version (`0x01`).

## Licences

The SID VHDL is open source. This is what is known about each file:

| File | Author and terms |
|------|------------------|
| `sid_6581.vhd`, `sid_voice.vhd`, `sid_coeffs.vhd`, `sid_components.vhd` | Jan Derogee's SID VHDL implementation. His terms, as recorded in the ZPUino-HDL NetSID `CREDITS` file (quoting an email from him): "everyone may use it, when changes are made make them public for the benefit of all, keeping it open source". These files carry no header upstream; Papilio Labs added the notice at the top. They match the copies in `alvieboy/ZPUino-HDL` (`zpu/hdl/zpuino/contrib/NetSID/src/`) except for the notice and the `release` rename in `sid_voice.vhd`. |
| `sid_filters.vhd` | (C) Alvaro Lopes (alvieboy), FreeBSD licence. The header is the one published in `alvieboy/ZPUino-HDL`; the code is byte for byte the published code. (An older copy of this file circulated with only an "All Rights Reserved" line; the author has since released it under the FreeBSD licence.) |
| `wb_ym2149_simple.vhd` | derived from the YM2149 model by MikeJ (fpgaarcade.com), copyright 2005, BSD-style licence; the notice is at the top of the file. |
| `wb_pokey_simple.vhd` | derived from the POKEY model in MikeJ's Asteroids Deluxe design (copyright May 2004, BSD-style licence, notice at the top of the file). Papilio Labs removed the ZPUino packages and the packed Wishbone vectors and changed the clock divider; the sound model is unchanged. |
| `wb_sid6581_simple.vhd`, `papilio_audio_*.v` | Papilio Labs, GPL-3.0 like the rest of this library. |

The Derogee terms are not a standard licence text. They ask for open-source use and for changes to be published, which this repository does.
