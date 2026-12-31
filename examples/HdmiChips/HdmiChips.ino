/**
 * HdmiChips.ino - SID, YM2149 and POKEY over HDMI
 *
 * The three sound chips play the same four notes in turn, then together. The sound comes out of the HDMI monitor or
 * TV and of the audio jack, and the screen shows which chip is playing.
 *
 * Load the FPGA design first:   cd fpga && pio run -e fpga_oss -t upload
 *
 * Libraries: papilio_wishbone_audio, papilio_wishbone_hdmi (0.3.1 or later), papilio_wishbone_bus, papilio_spi_slave,
 * Adafruit GFX Library.
 *
 * ESP32 to FPGA SPI: GPIO 1 (CLK), 2 (MOSI), 3 (CS), 4 (MISO). Never use GPIO 10-13.
 *
 * License: MIT
 */

#include <Arduino.h>
#include <SPI.h>
#include <WishboneSPI.h>
#include <PapilioAudio.h>
#include <PapilioHdmi.h>

#define SPI_CLK   1
#define SPI_MOSI  2
#define SPI_CS    3
#define SPI_MISO  4

SPIClass fpgaSPI;
SID6581 sid(WB_AUDIO_SID_BASE);
YM2149 ym(WB_AUDIO_YM2149_BASE);
POKEY pokey(WB_AUDIO_POKEY_BASE);
AudioMixer mixer(WB_AUDIO_MIXER_BASE);
PapilioHdmi hdmi(PAPILIO_HDMI_BASE_ADDR);

// A4, C5, E5, A5 as MIDI notes for the SID and YM2149, and as frequency dividers for the POKEY
static const uint8_t notes[]    = {69, 72, 76, 81};
static const uint8_t dividers[] = {71, 60, 47, 35};

// Chip volumes (0-15) that keep the sum of all three below the limit of the mixer. The master
// volume comes after that limit, so it cannot stop a loud mix from clipping.
static const uint8_t YM_VOLUME    = 11;
static const uint8_t POKEY_VOLUME = 5;

static bool ready = false;

static void play(const char* name, bool useSid, bool useYm, bool usePokey) {
    Serial.println(name);
    hdmi.setCursor(0, 2);
    hdmi.print("Playing: ");
    hdmi.print(name);
    hdmi.print("          ");          // clears the rest of a longer name

    for (uint8_t i = 0; i < sizeof(notes); i++) {
        if (useSid) sid.V1.setNote(notes[i], true);
        if (useYm) { ym.V1.setNote(notes[i]); ym.V1.setVolume(YM_VOLUME); }
        if (usePokey) { pokey.CH1.setFrequency(dividers[i]); pokey.CH1.setVolume(POKEY_VOLUME); }
        delay(350);
        sid.V1.setGate(false);
        ym.V1.setVolume(0);
        pokey.CH1.setVolume(0);
        delay(50);
    }
    delay(600);
}

void setup() {
    Serial.begin(115200);
    delay(500);
    fpgaSPI.begin(SPI_CLK, SPI_MISO, SPI_MOSI, SPI_CS);
    wishboneInit(&fpgaSPI, SPI_CS);

    hdmi.begin();
    hdmi.enableTextMode();
    hdmi.clearScreen();
    hdmi.setTextColor(HDMI_COLOR_YELLOW, HDMI_COLOR_BLUE);
    hdmi.setCursor(0, 0);
    hdmi.print(" Papilio sound chips over HDMI ");
    hdmi.setTextColor(HDMI_COLOR_WHITE, HDMI_COLOR_BLACK);

    if (!hdmi.hasAudio() || !papilioAudioPresent()) {
        Serial.println("Sound chips or HDMI audio not found. Load the design in HdmiChips/fpga.");
        hdmi.setCursor(0, 2);
        hdmi.print("Load the design in HdmiChips/fpga");
        return;
    }
    hdmi.setAudioMute(false);

    mixer.begin();
    sid.begin();
    ym.begin();
    pokey.begin();

    sid.setVolume(15);
    sid.V1.setSawtooth(true);
    sid.V1.setEnvelopeAttack(0);
    sid.V1.setEnvelopeDecay(4);
    sid.V1.setEnvelopeSustain(12);
    sid.V1.setEnvelopeRelease(2);
    ym.V1.setTone(true);
    ym.V1.setVolume(0);
    pokey.CH1.setDistortion(POKEY_DIST_PURE_TONE);
    pokey.CH1.setVolume(0);
    ready = true;
}

void loop() {
    if (!ready) { delay(1000); return; }
    play("SID 6581", true, false, false);
    play("YM2149", false, true, false);
    play("POKEY", false, false, true);
    play("all three", true, true, true);
}
