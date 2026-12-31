# papilio_wishbone_audio

Retro sound chips in the FPGA of a Papilio RetroCade, played from the ESP32 over the [Papilio Wishbone bus](https://github.com/Papilio-Labs/papilio_wishbone_bus).

| Chip | From | Voices |
|------|------|--------|
| **SID 6581** | Commodore 64 | 3 voices, ADSR, triangle / saw / pulse / noise, ring mod and sync, multimode filter |
| **YM2149** (AY-3-8910) | Atari ST, ZX Spectrum 128 | 3 square tone channels, noise, envelope |
| **POKEY** | Atari 8-bit, arcade | 4 channels, polynomial distortions, joinable 16-bit counters |

A mixer with per-chip volume, master volume, mute, unity or half gain and a SID boost feeds a sigma-delta DAC on the audio jack and a 48 kHz PCM port (for the HDMI audio). A level meter register and a 4096-sample capture buffer tell software what really reaches the output, so a test (or an AI assistant) can check it without a speaker. The library also plays `.sid` files (6502 emulation) and `.ymd` register dumps. The library also plays `.sid` files (6502 emulation) and `.ymd` register dumps.

* Gateware: one module, `papilio_audio_wb` ([gateware/README.md](gateware/README.md) has the register map and the licence notes). Open-source toolchain (GHDL, Yosys, nextpnr) or Gowin EDA.
* Firmware: `SID6581`, `YM2149`, `POKEY`, `AudioMixer`, `SIDPlayer`, `YMPlayer`, and the optional `PapilioAudioOS` command line.
* Needs `papilio_wishbone_bus` (the SPI link) and, for the command line, `papilio_os` 0.4.0 or later.

## Where it sits on the bus

The audio block is one slot of the bus, slot 2, base address `0x0200` (slot tier, `0x100` bytes per slot):

| Address | Block |
|---------|-------|
| `0x0200`-`0x021F` | SID 6581 |
| `0x0220`-`0x022F` | YM2149 |
| `0x0240`-`0x024F` | POKEY |
| `0x0260`-`0x0266` | mixer |
| `0x0270` | ID, reads `0xA1` |

It never overlaps the HDMI window (`0x2000`-`0x9FFF`) or the SDRAM and DDR3 windows. To use another slot, change the number in `SLOT_CONNECT` and define `PAPILIO_AUDIO_BASE_ADDR` (for example `wishboneSlotBaseAddress(3, base)`). The SPI link between the ESP32 and the FPGA is on GPIO 1 (CLK), 2 (MOSI), 3 (CS) and 4 (MISO). Never use GPIO 10-13.

## FPGA side

```verilog
`SLOT_CONNECT(2, papilio_audio_wb, slot2_audio),
    .AUDIO_T(AUDIO_T),
    .AUDIO_R1(AUDIO_R1)
);
```

Copy `gateware/constraints/papilio_retrocade.cst` into your project's `fpga/constraints/` (the platform does not add library constraint files). A complete reference design is in `tests/hw/fpga/`. In the PlatformIO project use `board_build.fpga_exclude_sources = */gateware/archive/*`.

## ESP32 side: programmatic API

```cpp
#include <SPI.h>
#include <WishboneSPI.h>
#include <PapilioAudio.h>

SPIClass fpgaSPI;
SID6581 sid(WB_AUDIO_SID_BASE);
YM2149 ym(WB_AUDIO_YM2149_BASE);
POKEY pokey(WB_AUDIO_POKEY_BASE);
AudioMixer mixer(WB_AUDIO_MIXER_BASE);

void setup() {
    fpgaSPI.begin(1, 4, 2, 3);          // SCK, MISO, MOSI, CS
    wishboneInit(&fpgaSPI, 3);

    mixer.begin();
    sid.begin();
    sid.setVolume(15);
    sid.V1.setSawtooth(true);
    sid.V1.setEnvelopeSustain(15);
    sid.V1.setNote(60, true);           // middle C

    ym.begin();
    ym.V1.setTone(true);
    ym.V1.setNote(69);                  // A4
    ym.V1.setVolume(15);
}
void loop() {}
```

`papilioAudioPresent()` reads the ID register (`0xA1`) and tells you whether the audio gateware is loaded. The API is described in [INTEGRATION.md](INTEGRATION.md).

## ESP32 side: command line (Papilio OS)

Add `-DENABLE_PAPILIO_OS` to the build flags and `papilio_os` (>= 0.4.0) to the libraries, then create the plugin after the chips:

```cpp
#include <PapilioOS.h>
#include <PapilioAudioOS.h>
PapilioAudioOS audioOs(&sid, &ym, &pokey, &mixer);   // registers the 'audio' commands
// setup(): PapilioOS.begin();   loop(): PapilioOS.handle();
```

| Command | What it does |
|---------|--------------|
| `audio status` | gateware ID and mixer state |
| `audio sid <note\|off> [saw\|tri\|pulse\|noise]` | play a MIDI note on SID voice 1 |
| `audio ym <note\|off>` | play a MIDI note on YM2149 channel A |
| `audio pokey <divider\|off>` | pure tone on POKEY channel 1 (divider 0-255) |
| `audio volume <0-255>` | master volume |
| `audio mute [0\|1]` | mute (1) or unmute (0) |
| `audio stop` | silence all chips |
| `audio gain <unity\|half>` | output gain: unity (default, twice as loud as 0.2) or half |
| `audio boost <1\|2\|4\|8>` | boost the SID swing (the limiter clips a loud mix) |
| `audio out <jack\|pcm\|both>` | which outputs are on |
| `audio dc <on\|off>` | remove the DC of the three chips (on by default, for clean PCM and capture) |
| `audio capture [mix\|sid\|ym\|pokey] [length] [threshold]` | record up to 4096 samples (48 kHz) and print them as base64 with peak and average |
| `audio help` | list the commands |
| `audio tutorial` | step-by-step guide for people (hidden from machine mode) |

`audio capture` prints five lines: `CAPTURE source=... rate=48000 samples=N status=0x.. clip=0|1 trigger=now|threshold`, `PEAK n`, `AVG n`, `DATA <base64>` (signed 16-bit little-endian samples) and `END`. With a threshold the capture waits for the signal to rise through it (two seconds at most).

The same commands are what an AI assistant calls through the Papilio Loader MCP (`audio_sid`, `audio_status`, `audio_capture`, ...). The example `examples/AudioCLI` shows both modes in one sketch.

## Examples

| Example | Shows |
|---------|-------|
| `AudioCLI` | API and command line together (start here) |
| `sid_demo`, `ym2149_demo`, `pokey_demo` | one chip each |
| `HdmiChips` | the three chips over HDMI and the audio jack, with its FPGA design (`fpga/`). Needs `papilio_wishbone_hdmi` 0.3.1 and platform-gowin 1.4.0 or later |
| `sid_player`, `sid_player_fs` | `.sid` playback from memory or from LittleFS |
| `ym_player_demo` | `.ymd` playback from LittleFS |

## SID File Player

The library includes a complete .sid file player with 6502 CPU emulation:

```cpp
#include <PapilioAudio.h>
#include <LittleFS.h>
#include <Ticker.h>

SPIClass fpgaSPI;
SID6581 sid(WB_AUDIO_SID_BASE);
SIDPlayer player(&sid);
Ticker playTimer;

void onTimer() { player.timerCallback(); }

void setup() {
    LittleFS.begin(true);
    fpgaSPI.begin(1, 4, 2, 3);   // SCK, MISO, MOSI, CS: GPIO 1-4, never 10-13
    wishboneInit(&fpgaSPI, 3);
    
    player.begin();
    player.loadFile("/music.sid");
    playTimer.attach_ms(20, onTimer);  // 50Hz for PAL
    player.play(true);
}

void loop() {
    player.update();
}
```

## Tests

```
python run_all_tests.py            # simulations (needs Icarus Verilog and GHDL)
python run_all_tests.py --sim-only
```

* `tests/sim`: mixer and DAC unit test (gain, boost, limiter), PCM port test (48 000 samples per second), capture buffer test (triggers, sources, read-out, PEAK, AVG) and a system test that drives the real top module over the bus and checks the pitch, level, gain, PCM samples and captures of the SID, YM2149 and POKEY.
* `tests/hw`: reference FPGA design and an ESP32 test that plays a tone from each chip, reads the level meter and records each chip with the capture buffer.

## Licence

MIT for the library (see [LICENSE](LICENSE)). The SID, YM2149 and POKEY gateware files keep their own terms and are not relicensed: they carry the notices from their authors (details in [gateware/README.md](gateware/README.md#licences)): the SID VHDL is open source (Jan Derogee, filters by Alvaro Lopes under the FreeBSD licence), the YM2149 and POKEY are MikeJ's models (BSD-style licence).

The tune in `examples/sid_player/sidtune_Layla_Mix.h` ("Layla Mix", Edwin van Santen, 1988) is a ripped C64 tune, and its redistribution terms are not established. It stays in the repository for the `sid_player` example until that is settled; replace it with a tune you may redistribute if you build on this library.

## Migrating from papilio_audio 0.1

* Library name is `papilio_wishbone_audio` (was `papilio_audio`) and it needs `papilio_wishbone_bus` instead of `papilio_wishbone_spi_master`.
* Addresses moved from `0x8200`-`0x827F` to the slot-2 block `0x0200`-`0x027F`. Use the `WB_AUDIO_*_BASE` macros.
* The ESP32 to FPGA SPI is on GPIO 1-4. The old examples used GPIO 10-13, which must not be used.
* `wishboneWrite16` / `wishboneRead16` in the old library meant "16-bit address, 8-bit data". The new bus library has real 16-bit transfers, so the audio classes use `wishboneWrite8` / `wishboneRead8`.
* The ZPUino wrappers and the old test variants are in `gateware/archive/` and are not built.
