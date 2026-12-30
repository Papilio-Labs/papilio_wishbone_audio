/**
 * AudioCLI.ino - Standard Papilio audio example
 *
 * Demonstrates:
 *   1. Programmatic API: SID6581, YM2149, POKEY and AudioMixer
 *   2. Optional CLI through PapilioAudioOS (needs ENABLE_PAPILIO_OS)
 *
 * Hardware:
 *   - Papilio RetroCade (GW2A-18C board)
 *   - FPGA design with papilio_audio_wb in slot 2 of the Papilio Wishbone bus
 *     (base address 0x0200, see tests/hw/fpga/src/top.v), audio out on the jack
 *   - ESP32 to FPGA SPI on GPIO 1 (CLK), 2 (MOSI), 3 (CS), 4 (MISO). Never use GPIO 10-13.
 *
 * Build flags for CLI mode (a build flag, not a #define in the sketch, because the
 * plugin is compiled with the library):
 *   build_flags = -DENABLE_PAPILIO_OS
 *   lib_deps    = papilio_os (>=0.4.0)
 *
 * CLI commands: audio help | status | sid <note|off> [wave] | ym <note|off> |
 *               pokey <divider|off> | volume <0-255> | mute [0|1] | stop | tutorial
 *
 * License: GPL-3.0
 */

#include <Arduino.h>
#include <SPI.h>
#include <WishboneSPI.h>
#include <PapilioAudio.h>

#ifdef ENABLE_PAPILIO_OS
#include <PapilioOS.h>
#include <PapilioAudioOS.h>
#endif

#define SPI_CLK   1
#define SPI_MOSI  2
#define SPI_CS    3
#define SPI_MISO  4

SPIClass fpgaSPI;
SID6581 sid(WB_AUDIO_SID_BASE);
YM2149 ym(WB_AUDIO_YM2149_BASE);
POKEY pokey(WB_AUDIO_POKEY_BASE);
AudioMixer mixer(WB_AUDIO_MIXER_BASE);

#ifdef ENABLE_PAPILIO_OS
PapilioAudioOS audioOs(&sid, &ym, &pokey, &mixer);
#endif

// A short tune for the SID and the YM2149 (MIDI note numbers)
static const uint8_t melody[] = {60, 64, 67, 72, 67, 64};

void setup() {
    Serial.begin(115200);
    delay(500);
    Serial.println("\nPapilio audio example (AudioCLI)");

    fpgaSPI.begin(SPI_CLK, SPI_MISO, SPI_MOSI, SPI_CS);
    wishboneInit(&fpgaSPI, SPI_CS);

    if (!papilioAudioPresent()) {
        Serial.println("Audio gateware not found at 0x0200 (ID register != 0xA1). Load the FPGA design with papilio_audio_wb.");
    }
    mixer.begin();
    sid.begin();
    ym.begin();
    pokey.begin();

#ifdef ENABLE_PAPILIO_OS
    PapilioOS.begin();
    Serial.println("CLI ready: type 'audio help' (or 'audio tutorial').");
#else
    // Without the CLI: play the melody once on the SID and the YM2149, then a POKEY tone
    sid.setVolume(15);
    sid.V1.setSawtooth(true);
    sid.V1.setEnvelopeAttack(0);
    sid.V1.setEnvelopeDecay(0);
    sid.V1.setEnvelopeSustain(15);
    sid.V1.setEnvelopeRelease(2);
    for (uint8_t n : melody) { sid.V1.setNote(n, true); delay(250); sid.V1.setGate(false); delay(50); }
    ym.V1.setTone(true);
    for (uint8_t n : melody) { ym.V1.setNote(n); ym.V1.setVolume(15); delay(250); ym.V1.setVolume(0); delay(50); }
    pokey.CH1.setDistortion(POKEY_DIST_PURE_TONE);
    pokey.CH1.setFrequency(71);
    pokey.CH1.setVolume(15);
    delay(500);
    pokey.CH1.setVolume(0);
    Serial.println("Done. (CLI disabled: define ENABLE_PAPILIO_OS to enable it)");
#endif
}

void loop() {
#ifdef ENABLE_PAPILIO_OS
    PapilioOS.handle();
#endif
}
