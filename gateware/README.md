# papilio_wishbone_audio gateware

One canonical top module, `papilio_audio_wb`, holds everything: a SID 6581, a YM2149, a POKEY, a mixer, a level meter, a sigma-delta DAC for the audio jack, a 48 kHz PCM port and a capture buffer. It is one slave in a slot of the Papilio Wishbone bus.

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
| `papilio_audio_wb.v` | canonical top: bus slave, SID, YM2149, POKEY, mixer, level meter, DAC, PCM port, capture |
| `papilio_audio_mixer.v`, `papilio_audio_dac.v` | mixer (gain, SID boost, limiter) and sigma-delta DAC (plain Verilog) |
| `papilio_audio_pcm.v`, `papilio_audio_decim.v` | 48 kHz PCM output: window timer, accumulate-and-dump average with a serial divider |
| `papilio_audio_capture.v` | capture buffer (4096 samples, 4 block RAMs), triggers, PEAK and AVG |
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
| `0x30`-`0x3C` | audio capture (new in gateware version 2) |
| `0x3D`-`0x3F` | reserved (read 0, writes ignored) |
| `0x40`-`0x4F` | POKEY |
| `0x50`-`0x5F` | reserved |
| `0x60`-`0x67` | mixer (`0x67` MIXCFG is new in version 2) |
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

### Mixer (`0x60`-`0x67`)

| Offset | Name | Description | Reset |
|--------|------|-------------|-------|
| `0x60` | CONTROL | bit0 mixer on, bit1 SID on, bit2 YM2149 on, bit3 POKEY on, bit7 mute | `0x0F` |
| `0x61` | MASTER | master volume 0-255 | `0xFF` |
| `0x62` | SID volume | 0-255 | `0xFF` |
| `0x63` | YM volume | 0-255 | `0xFF` |
| `0x64` | POKEY volume | 0-255 | `0xFF` |
| `0x65` | STATUS (read) | bit0 mixer output on, bit1 SID on, bit2 YM2149 on, bit3 POKEY on | |
| `0x66` | LEVEL (read) | peak-to-peak level of the mixed signal over the last 9.7 ms, 0-255, 0 = silence | |
| `0x67` | MIXCFG | bit0 unity gain (1: each chip at full weight, `>>8`) or half gain (0: `>>9`, the level of library 0.2); bits2:1 SID boost x1, x2, x4, x8; bit3 DC removal for the SID, YM2149 and POKEY (1: only their swing around their own DC level is mixed, see below); bit4 jack output on; bit5 PCM output on (off sends zeros but `pcm_valid` keeps running); bits 6, 7 unused (read 0) | `0x39` |

The mixer scales each chip by its volume, adds the three, adds a constant mid-scale (2^17), limits the sum to the DAC range 0 to 2^18-1 (a loud mix clips, it never wraps), scales the swing around mid-scale by the master volume and feeds the DAC: `out = MID + (limited - MID) * master >> 8`. A muted or disabled mixer outputs mid-scale. LEVEL lets software (or an AI over the Papilio OS CLI) check that a tone reaches the output without a speaker.

**Silence (library 0.3.1).** Mid-scale is a constant that belongs to no chip, so silence is exactly mid-scale (0 in the PCM port and the capture buffer) at any master volume, any SID volume, with any chips enabled and in either gain mode. Library 0.3.0 carried mid-scale in the SID term (scaled by the SID volume, gone when the SID was disabled) and scaled it by the master volume, so silence sat at -256 counts (-0.8%) at full volume and moved with the volumes. The swing (loudness) and the positive clipping level are unchanged. The full-scale negative peak is now symmetric (mid-scale - 130560) and master volume 0 outputs mid-scale instead of the lower rail.

**Gain.** At the reset value (unity) every chip is twice as loud as in gateware version 1 and library 0.2. The YM2149 and POKEY outputs are unipolar (silence is 0, a full-volume square wave swings between 0 and full scale), so with unity gain they use a lot of the headroom: SID, YM2149 and POKEY all playing loudly will clip. Write `0x30` to MIXCFG to go back to the old level and the old (raw) chip outputs.

**SID boost.** The SID output is offset-binary, but its DC level is not mid-scale: it moves with the SID volume register (about 131072 at volume 0, 35349 at volume 15, linear) and a waveform such as a sawtooth sits on top of that. A boost about mid-scale would push the SID against the lower rail. With a boost above x1 the mixer therefore tracks the SID's DC level with a slow low-pass (time constant about 10 ms, 2^18 clocks) and multiplies only the AC part: `(sid - dc) * 2^boost + mid`. A silent SID stays at mid-scale at every boost (after the tracker settles, about 100 ms after the volume or boost changes). At boost x1 the fixed `sid - 2^17` of library 0.2 is used, so the boost x1 level is unchanged. The YM2149 and POKEY are not boosted (see DC removal). A boosted SID that exceeds full scale is clipped by the limiter on both sides. The STATUS bit CLIP (below) tells software that this happened.

**Jack and PCM switches.** `jack off` gives the sigma-delta DAC mid-scale (silence on the jack) while PCM and capture still see the mix. `PCM off` makes `pcm_l` and `pcm_r` zero.

### PCM port (contract for the HDMI audio)

`papilio_audio_wb` has three extra output ports next to `AUDIO_T` and `AUDIO_R1`:

| Port | Description |
|------|-------------|
| `pcm_l[15:0]`, `pcm_r[15:0]` | signed 16-bit samples of the mixed signal. Mono: `pcm_l` = `pcm_r`. They change on the clock edge where `pcm_valid` rises and hold until the next sample. All zero while MIXCFG bit5 (PCM on) is 0 |
| `pcm_valid` | one-clock strobe in the 27 MHz bus clock domain, 48 000 per second on average (windows of 562 and 563 clocks alternate: 27 000 000 / 48 000 = 562.5) |

How the sample is made: the mixer output (18-bit unsigned, mid-scale 131072) is summed over each window (accumulate and dump), divided by the window length (562 or 563, exact, by a serial divider), and the result is `(average - 131072)` with its top 16 bits kept (`{~avg[17], avg[16:2]}`). Full scale is +32767 / -32768; silence (muted mixer) is 0. The jack switch does not matter for PCM. A constant input gives exactly that constant, a 1 kHz tone comes out as a 1 kHz tone (tests `tb_papilio_audio_pcm.v`).

Hand-off to the HDMI audio: connect `pcm_l`, `pcm_r` and `pcm_valid` to the ports of the same name on `papilio_hdmi_wb` (`papilio_wishbone_hdmi` 0.3 or later, `ENABLE_AUDIO = 1`) and the bus clock to its `audio_clk`; that library moves the samples to the pixel clock. `examples/HdmiChips/fpga` is a complete design. For other video code, take the sample with an asynchronous FIFO written when `pcm_valid` is high, and do not use `pcm_valid` as a clock. The ports are optional: an existing design that does not connect them still works.

**DC removal (MIXCFG bit3, on by default).** The SID has a DC level that moves with its volume register (35349 at volume 15), so even a silent SID at full volume sits a quarter of the range below mid-scale; the YM2149 and POKEY cores are unipolar: silence is 0 and a tone swings between 0 and a positive peak, so without DC removal a silent chip reads -32768 in the PCM samples and a tone rides on that offset (it wastes headroom, clicks when a chip starts or stops, and some HDMI sinks dislike a DC level). With bit3 set each of the three chips has its own DC tracker (the same slow low-pass as the SID's, time constant about 10 ms) and only the swing around it is mixed: `(chip - dc) * vol >> g`, signed, with no mid-scale of its own (the mixer adds one constant mid-scale for all three). A silent chip adds nothing, a tone is centred on zero, and the mix keeps headroom on both sides. The capture sources YM2149 and POKEY see the same centred signal (18-bit around mid-scale, `chip - dc + 2^17`, limited). A note that starts is followed by a short transient (a high-pass of about 16 Hz): the tone is centred after about 30 ms. The SID (mix and capture source) follows the same tracker at every boost, so a silent SID is mid-scale whatever its volume register. Clear bit3 (write `0x31`) for the raw unipolar behaviour of library 0.2.

### Capture (`0x30`-`0x3C`)

The capture buffer records up to 4096 samples (85 ms at 48 kHz, signed 16-bit) of one signal into four block RAMs, so software can check what the chips really produce, without a speaker. The samples are made like the PCM samples (window average of `value - 2^17`, top 16 bits). 16-bit values are little-endian register pairs: the low byte at the lower address; a 16-bit access at the low address gets the whole pair.

| Offset | Name | Description | Reset |
|--------|------|-------------|-------|
| `0x30` | CAP_CTRL | bit0 ARM: write 1 to clear the buffer and start (reads 0); bit1 trigger mode: 0 immediate, 1 threshold; bits3:2 SOURCE: 0 mix (mixer output, what the jack and PCM carry; PCM on or off does not matter), 1 SID, 2 YM2149, 3 POKEY (the chip core outputs before the mixer) | `0x00` |
| `0x31` | CAP_STATUS (read) | bit0 ARMED (waiting for the trigger), bit1 CAPTURING, bit2 DONE, bit3 CLIP (the limiter clipped the mix since the last PEAK read) | `0x00` |
| `0x32`, `0x33` | CAP_THRESH | signed 16-bit threshold for the threshold trigger | `0x0000` |
| `0x34`, `0x35` | CAP_LEN | number of samples, 1-4096 (0 or more than 4096 reads and works as 4096) | `0x1000` |
| `0x36` | CAP_PTR_RST | any write: read pointer to sample 0 (ARM does it too) | |
| `0x37` | CAP_DATA_LO | next sample. 8-bit read: the low byte, pointer stays. 16-bit read: the sample, pointer +1. 32-bit read: two samples, `{sample p+1, sample p}`, pointer +2 | |
| `0x38` | CAP_DATA_HI | 8-bit read: the high byte of the next sample, pointer +1 | |
| `0x39`, `0x3A` | PEAK (read) | largest absolute sample of the selected source since the last read, 0-32768. Reading `0x39` returns the low byte (a 16-bit read returns both bytes), latches the high byte for `0x3A` and clears the peak | |
| `0x3B`, `0x3C` | AVG (read) | mean absolute sample of the selected source over the last 4096 samples, 0-32768. Reading `0x3B` latches the high byte for `0x3C` | |

- **Immediate:** the first sample after ARM is sample 0. **Threshold:** sample 0 is the first sample that is greater than or equal to CAP_THRESH after one below it (the first sample after ARM counts as coming from below, so a signal that is already above the threshold starts at once). Until then CAP_STATUS says ARMED. Writing ARM again cancels a wait.
- **Source change:** the two 48 kHz windows after a change of SOURCE are dropped (the decimator window that was running mixes the old and the new source), so a capture begins about 40 ms later after a source change.
- **Reading:** the bus carries 8, 16 or 32 bits per access, and a burst always steps the address, so the pointer advance is tied to the access width at `0x37` (a 32-bit read returns two samples). Reads wait (no ack) for about three clocks after the pointer moved so the RAM output is settled. Read the samples after DONE.
- **YM2149 and POKEY** are unipolar cores. With MIXCFG bit3 set (the default) the YM2149 and POKEY sources are centred (DC removed, see above), so silence reads about 0 after the tracker has settled. With bit3 clear their silence reads -32768 and a full square wave swings between -32768 and about +32767: remove the average in software. PEAK and AVG follow the source, offset included.
- **PEAK and AVG** run all the time on the selected source, also when no capture is armed. With SOURCE = mix, PEAK shows 0 for a muted mixer. PEAK is the largest absolute sample since its last read, so right after a SOURCE change it can still hold the old source: read PEAK once after arming to start afresh (the `AudioMixer` driver does this in `captureArm`). AVG is the mean of the last *complete* block of 4096 samples (85 ms): after a source change, or in a capture shorter than 4096 samples, it can still describe the previous source. Use the captured samples themselves for exact statistics.

Example (slot 2): `wishboneWrite8(0x0234, 0x00); wishboneWrite8(0x0235, 0x04);` (1024 samples), `wishboneWrite8(0x0230, 0x05)` (arm, immediate, SID), poll `wishboneRead8(0x0231) & 4`, then `wishboneWrite8(0x0236, 0)` and `wishboneRead32(0x0237)` 512 times. The `AudioMixer` driver does this (`captureArm`, `captureDone`, `captureRead`).

### ID (`0x70`, `0x71`)

`0x70` reads `0xA1` when this gateware is loaded, `0x71` is the gateware version (`0x02`: gain, PCM port and capture; version `0x01` was library 0.2).

## Licences

The SID VHDL is open source. This is what is known about each file:

| File | Author and terms |
|------|------------------|
| `sid_6581.vhd`, `sid_voice.vhd`, `sid_coeffs.vhd`, `sid_components.vhd` | Jan Derogee's SID VHDL implementation. His terms, as recorded in the ZPUino-HDL NetSID `CREDITS` file (quoting an email from him): "everyone may use it, when changes are made make them public for the benefit of all, keeping it open source". These files carry no header upstream; Papilio Labs added the notice at the top. They match the copies in `alvieboy/ZPUino-HDL` (`zpu/hdl/zpuino/contrib/NetSID/src/`) except for the notice and the `release` rename in `sid_voice.vhd`. |
| `sid_filters.vhd` | (C) Alvaro Lopes (alvieboy), FreeBSD licence. The header is the one published in `alvieboy/ZPUino-HDL`; the code is byte for byte the published code. (An older copy of this file circulated with only an "All Rights Reserved" line; the author has since released it under the FreeBSD licence.) |
| `wb_ym2149_simple.vhd` | derived from the YM2149 model by MikeJ (fpgaarcade.com), copyright 2005, BSD-style licence; the notice is at the top of the file. |
| `wb_pokey_simple.vhd` | derived from the POKEY model in MikeJ's Asteroids Deluxe design (copyright May 2004, BSD-style licence, notice at the top of the file). Papilio Labs removed the ZPUino packages and the packed Wishbone vectors and changed the clock divider; the sound model is unchanged. |
| `wb_sid6581_simple.vhd`, `papilio_audio_*.v` | Papilio Labs, MIT like the rest of this library. |

The Derogee terms are not a standard licence text. They ask for open-source use and for changes to be published, which this repository does.
