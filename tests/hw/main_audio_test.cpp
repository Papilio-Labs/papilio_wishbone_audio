// Hardware test for papilio_wishbone_audio on the Papilio RetroCade.
// FPGA: tests/hw/fpga (register block slot 0, audio block in slot 2 at 0x0200).
// SPI pins: GPIO 1 (CLK), 2 (MOSI), 3 (CS), 4 (MISO). Never use GPIO 10-13.
//
// Part 1 checks the registers over the bus (ID, mixer, YM2149 readback).
// Part 2 plays a tone from each chip in turn and reads the gateware level meter
// (register 0x66, peak-to-peak of the mixed signal): it must be well above zero while a
// tone plays and zero when it is silent. Prints [PASS]/[FAIL] lines and "TONE:<chip>"
// markers (for an audio capture on the jack), then RESULT: PASS or RESULT: FAIL.
// The esp32_cli build (-DENABLE_PAPILIO_OS) runs the tests once and then the audio command line.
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
#define TONE_MS   1500
#define LEVEL_REG (PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_MIXER_OFFSET + 6)

SPIClass fpgaSPI;
SID6581 sid(WB_AUDIO_SID_BASE);
YM2149 ym(WB_AUDIO_YM2149_BASE);
POKEY pokey(WB_AUDIO_POKEY_BASE);
AudioMixer mixer(WB_AUDIO_MIXER_BASE);
#ifdef ENABLE_PAPILIO_OS
PapilioAudioOS audioOs(&sid, &ym, &pokey, &mixer);
#endif

static uint32_t gPass = 0, gFail = 0;

static void check(const char* what, uint32_t got, uint32_t want) {
  if (got == want) { gPass++; Serial.printf("[PASS] %s = 0x%02lX\n", what, (unsigned long)got); }
  else { gFail++; Serial.printf("[FAIL] %s: got 0x%02lX want 0x%02lX\n", what, (unsigned long)got, (unsigned long)want); }
}

static void checkLevel(const char* what, bool wantSound) {
  delay(30);                                  // let the 9.7 ms window pass twice
  uint8_t level = wishboneRead8(LEVEL_REG);
  bool ok = wantSound ? (level >= 10) : (level == 0);
  if (ok) gPass++; else gFail++;
  Serial.printf("[%s] %s: level %u (%s)\n", ok ? "PASS" : "FAIL", what, level, wantSound ? "expect >= 10" : "expect 0");
}

static void runTests() {
  gPass = gFail = 0;
  check("audio ID", wishboneRead8(PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_ID_OFFSET), 0xA1);
  check("gateware version", wishboneRead8(PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_ID_OFFSET + 1), 0x01);

  mixer.begin();
  check("mixer control", mixer.readReg(MIXER_REG_CONTROL), 0x0F);
  mixer.setMasterVolume(200);
  check("mixer master readback", mixer.readReg(MIXER_REG_MASTER_VOL), 200);
  mixer.setMasterVolume(255);

  ym.begin();
  ym.writeReg(0, 0x5A);
  ym.writeReg(1, 0x03);
  check("YM2149 period lo readback", ym.readReg(0), 0x5A);
  check("YM2149 period hi readback", ym.readReg(1), 0x03);
  ym.writeReg(7, 0x3F);                       // all channels off

  pokey.begin();
  sid.begin();
  checkLevel("silence at start", false);

  Serial.println("TONE:SID");
  sid.setVolume(15);
  sid.V1.setSawtooth(true);
  sid.V1.setEnvelopeAttack(0);
  sid.V1.setEnvelopeDecay(0);
  sid.V1.setEnvelopeSustain(15);
  sid.V1.setEnvelopeRelease(0);
  sid.V1.setNote(69, true);                   // A4
  delay(TONE_MS);
  checkLevel("SID tone", true);
  sid.V1.setGate(false);
  sid.setVolume(0);
  checkLevel("silence after SID", false);

  Serial.println("TONE:YM2149");
  ym.V1.setTone(true);
  ym.V1.setNote(69);
  ym.V1.setVolume(15);
  delay(TONE_MS);
  checkLevel("YM2149 tone", true);
  ym.V1.setVolume(0);
  checkLevel("silence after YM2149", false);

  Serial.println("TONE:POKEY");
  pokey.CH1.setDistortion(POKEY_DIST_PURE_TONE);
  pokey.CH1.setFrequency(71);                 // about 444 Hz
  pokey.CH1.setVolume(15);
  delay(TONE_MS);
  checkLevel("POKEY tone", true);
  pokey.CH1.setVolume(0);
  checkLevel("silence after POKEY", false);

  Serial.println("TONE:MIXER_MUTE");
  sid.setVolume(15);
  sid.V1.setNote(69, true);
  mixer.mute(true);
  delay(100);
  checkLevel("muted", false);
  mixer.mute(false);
  checkLevel("unmuted", true);
  sid.V1.setGate(false);
  sid.setVolume(0);

  Serial.printf("RESULT: %s (%lu passed, %lu failed)\n", gFail == 0 ? "PASS" : "FAIL", (unsigned long)gPass, (unsigned long)gFail);
}

void setup() {
  Serial.begin(115200);
  delay(1000);
  Serial.println("\npapilio_wishbone_audio hardware test");
  fpgaSPI.begin(SPI_CLK, SPI_MISO, SPI_MOSI, SPI_CS);
  wishboneInit(&fpgaSPI, SPI_CS);
  runTests();
#ifdef ENABLE_PAPILIO_OS
  PapilioOS.begin();
  Serial.println("CLI ready: type 'audio help'.");
#endif
}

void loop() {
#ifdef ENABLE_PAPILIO_OS
  PapilioOS.handle();
#else
  delay(10000);
  runTests();
#endif
}
