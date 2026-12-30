# Integration guide: papilio_wishbone_audio

How to put the audio block in an FPGA design and use it from the ESP32.

## 1. Libraries (platformio.ini)

FPGA project (open-source flow; needs GHDL for the VHDL sound chips):

```ini
[env:fpga_oss]
platform = https://github.com/Papilio-Labs/platform-gowin.git
board = papilio_retrocade_fpga
framework = hdl
board_build.fpga_toolchain = oss
board_build.use_sspi_as_gpio = 1
board_build.fpga_exclude_sources = */gateware/archive/*
lib_deps =
    https://github.com/Papilio-Labs/papilio_spi_slave.git
    https://github.com/Papilio-Labs/papilio_wishbone_bus.git
    https://github.com/Papilio-Labs/papilio_wishbone_audio.git
```

ESP32 project:

```ini
[env:esp32]
platform = espressif32
board = esp32-s3-devkitc-1
framework = arduino
lib_deps =
    https://github.com/Papilio-Labs/papilio_spi_slave.git
    https://github.com/Papilio-Labs/papilio_wishbone_bus.git
    https://github.com/Papilio-Labs/papilio_wishbone_audio.git
; optional command line:
; build_flags = -DENABLE_PAPILIO_OS
; and add https://github.com/Papilio-Labs/papilio_os.git (>= 0.4.0)
```

## 2. FPGA design

Put `papilio_audio_wb` in a slot of the bus (see `tests/hw/fpga/fpga/src/top.v` for a complete design):

```verilog
`SLOT_CONNECT(2, papilio_audio_wb, slot2_audio),
    .AUDIO_T(AUDIO_T),
    .AUDIO_R1(AUDIO_R1)
);
```

Copy `gateware/constraints/papilio_retrocade.cst` to `fpga/constraints/`. The audio block, slot 2, answers at `0x0200`-`0x027F`. It can share a design with HDMI (extended tier `0x2000`), the RGB LED (slot 1) and the register block (slot 0).

## 3. ESP32 firmware

```cpp
#include <SPI.h>
#include <WishboneSPI.h>
#include <PapilioAudio.h>

SPIClass fpgaSPI;                       // GPIO 1 CLK, 2 MOSI, 3 CS, 4 MISO. Never 10-13.
SID6581 sid(WB_AUDIO_SID_BASE);
YM2149 ym(WB_AUDIO_YM2149_BASE);
POKEY pokey(WB_AUDIO_POKEY_BASE);
AudioMixer mixer(WB_AUDIO_MIXER_BASE);

void setup() {
    fpgaSPI.begin(1, 4, 2, 3);          // SCK, MISO, MOSI, CS
    wishboneInit(&fpgaSPI, 3);
    if (!papilioAudioPresent()) { /* load the FPGA design with papilio_audio_wb */ }
    mixer.begin(); sid.begin(); ym.begin(); pokey.begin();
}
```

To move the block to another slot, change the number in `SLOT_CONNECT` and compile with `-DPAPILIO_AUDIO_BASE_ADDR=0x0300` (slot 3).

## SID6581 API

### Voice methods (`sid.V1`, `V2`, `V3`)
- `setNote(note, active)` - MIDI note (0-127) and gate
- `setFreq(freq)` - frequency register (`f = freq * 1 MHz / 2^24`)
- `setTriangle(active)`, `setSawtooth(active)`, `setSquare(active, pwm)`, `setNoise(active)` - waveform
- `setPulseWidth(pw)` - 12-bit pulse width
- `setEnvelopeAttack(rate)`, `setEnvelopeDecay(rate)`, `setEnvelopeSustain(level)`, `setEnvelopeRelease(rate)` - ADSR (0-15)
- `setGate(active)`, `setSync(active)`, `setRingMod(active)`, `setTest(active)`
- `reset()`

### Global methods
- `begin()` - clears every SID register (call it first: the filter registers have no reset value)
- `setVolume(volume)` - master volume 0-15
- `setFilterCutoff(freq)`, `setFilterResonance(res)`, `setFilterEnable(voice, enable)`, `setFilterMode(lp, bp, hp)`
- `writeReg(addr, data)`, `readReg(addr)` - raw access to the 32 SID registers
- `reset()`

## YM2149 API (`ym.V1`, `V2`, `V3`)

- `setNote(note, active)`, `setFreq(period)`, `setVolume(0-15)`, `setTone(active)`, `setNoise(active)`, `setEnvelope(active)`
- global: `begin()`, `setNoiseFrequency(f)`, `setEnvelopeFrequency(f)`, `setEnvelopeShape(cont, att, alt, hold)`, `writeReg`, `readReg`, `reset()`

## POKEY API (`pokey.CH1` ... `CH4`)

- `setFrequency(divider)`, `setVolume(0-15)`, `setDistortion(POKEY_DIST_*)`, `setVolumeOnly(active)`
- global: `begin()`, `setAUDCTL(value)`, `setPoly9(enable)`, `set15kHz(enable)`, `joinChannels12(enable)`, `joinChannels34(enable)`, `writeReg`, `readReg`, `reset()`

## AudioMixer API

- `begin()` (all chips on, volumes 255), `enable(on)`, `mute(on)`
- `setMasterVolume(0-255)`, `getMasterVolume()`
- `enableSID(on)`, `enableYM2149(on)`, `enablePOKEY(on)`
- `setSIDVolume(v)`, `setYM2149Volume(v)`, `setPOKEYVolume(v)` (0-255)
- `writeReg(addr, data)`, `readReg(addr)`; register `0x66` is the level meter (peak-to-peak of the mixed signal, 0 = silence), `level()` reads it
- Gain and outputs (gateware version 2): `setGain(unity)` (unity is the default and twice as loud as library 0.2; `false` gives the old level), `setSidBoost(1|2|4|8)` (multiplies the SID swing after removing its DC level, the limiter clips), `setOutputs(jack, pcm)`, `setDcRemoval(on)` (on by default: the DC of the SID, YM2149 and POKEY is removed so PCM and capture are zero-mean), `getConfig()`
- Capture buffer: `captureArm(source, threshold, thresh, length)` with `CAP_SOURCE_MIX|SID|YM|POKEY`, `captureDone()`, `captureStatus()`, `captureRead(buf, count)` (signed 16-bit, 48 kHz, up to 4096 samples, read with 32-bit bus reads), `peak()` (clears), `average()`

## Players

`SIDPlayer`: `begin()`, `loadFromMemory(data, length, subSong)`, `loadFile(filename, subSong)`, `play(active)`, `isPlaying()`, `timerCallback()` (call at 50 Hz), `update()` (call from `loop()`), `getTitle()`, `getAuthor()`, `getCopyright()`, `getNumSongs()`, `nextSong()`, `prevSong()`.

`YMPlayer`: `begin()`, `loadFile(filename)`, `play()`, `stop()`, `pause()`, `resume()`, `update()` (call at 50 Hz), `setVolume(v)`.

## Command line (`PapilioAudioOS`)

See the table in [README.md](README.md). All commands are also available to an AI assistant through the Papilio Loader MCP when the firmware runs Papilio OS 0.4.0 or later.

## Clocks

| Chip | Clock | How it is made |
|------|-------|----------------|
| SID 6581 | 1 MHz | 27 MHz bus clock divided by 27 |
| YM2149 | 2 MHz | fractional clock enable, exact on average |
| POKEY | 1.79 MHz | fractional clock enable (NTSC) |

The bus clock must be 27 MHz.

## Audio output

`AUDIO_T` and `AUDIO_R1` (pins R13 and T14 on the RetroCade) carry the same mono sigma-delta stream. The board has the filter and amplifier between those pins and the jack. On another board put a low-pass (10 kOhm and 100 nF) on the pin.

## License

GPL-3.0. See the licence notes in [gateware/README.md](gateware/README.md#licences).
