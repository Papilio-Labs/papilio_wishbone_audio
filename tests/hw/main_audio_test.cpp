// Hardware test for papilio_wishbone_audio on the Papilio RetroCade.
// FPGA: tests/hw/fpga (register block slot 0, audio block in slot 2 at 0x0200).
// SPI pins: GPIO 1 (CLK), 2 (MOSI), 3 (CS), 4 (MISO). Never use GPIO 10-13.
//
// Part 1 checks the registers over the bus (ID, mixer, YM2149 readback).
// Part 2 plays a tone from each chip in turn and reads the gateware level meter
// (register 0x66, peak-to-peak of the mixed signal): it must be well above zero while a
// tone plays and zero when it is silent. Prints [PASS]/[FAIL] lines and "TONE:<chip>"
// markers (for an audio capture on the jack), then RESULT: PASS or RESULT: FAIL.
// Part 3 records 1024 samples of each chip and of the mix with the capture buffer and checks
// the pitch (zero crossings) and the swing of what the FPGA really produces; a muted mix must
// record zeros.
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
  // two 9.7 ms windows; after a tone stops the YM2149/POKEY DC trackers (time constant 9.7 ms) need
  // about 100 ms to follow the chip back to zero
  delay(wantSound ? 30 : 150);
  uint8_t level = wishboneRead8(LEVEL_REG);
  bool ok = wantSound ? (level >= 10) : (level == 0);
  if (ok) gPass++; else gFail++;
  Serial.printf("[%s] %s: level %u (%s)\n", ok ? "PASS" : "FAIL", what, level, wantSound ? "expect >= 10" : "expect 0");
}

static int16_t capBuf[1024];

// Record 1024 samples (21 ms) of `src`, check the swing and the pitch (rising crossings of the mean).
// wantHz = 0 means the capture must be silent (all samples equal); wantHz = -1 means it must be
// at zero (silence is 0 at any master volume since library 0.3.1; +-2 counts of SID tracker residue).
static void checkCapture(const char* what, AudioCaptureSource src, int wantHz) {
  mixer.captureArm(src, false, 0, 1024);
  mixer.peak();                                   // clear the peak after the arm: until the source switch is done PEAK still
                                                  // sees the old source (a silent YM2149 or POKEY reads -32768, it is unipolar)
  unsigned long t0 = millis();
  while (!mixer.captureDone() && millis() - t0 < 500) delay(2);
  bool done = mixer.captureDone();
  uint16_t n = mixer.captureRead(capBuf, 1024);
  uint16_t pk = mixer.peak();
  int32_t sum = 0;
  int16_t lo = 32767, hi = -32768;
  for (uint16_t i = 0; i < n; i++) { sum += capBuf[i]; if (capBuf[i] < lo) lo = capBuf[i]; if (capBuf[i] > hi) hi = capBuf[i]; }
  int32_t mean = n ? sum / n : 0;
  int crossings = 0, first = -1, last = -1;
  for (uint16_t i = 1; i < n; i++) {
    if (capBuf[i - 1] < mean && capBuf[i] >= mean) { crossings++; if (first < 0) first = i; last = i; }
  }
  float hz = (crossings >= 3) ? (float)(crossings - 1) * 48000.0f / (float)(last - first) : 0.0f;
  bool ok;
  if (wantHz == 0) ok = done && n == 1024 && lo == hi;
  else if (wantHz < 0) ok = done && n == 1024 && lo >= -2 && hi <= 2;
  else ok = done && n == 1024 && (hi - lo) > 1000 && hz > wantHz * 0.93f && hz < wantHz * 1.07f;
  if (ok) gPass++; else gFail++;
  Serial.printf("[%s] %s: %u samples, range %d..%d, %d crossings, %.1f Hz (want %d), peak %u\n",
                ok ? "PASS" : "FAIL", what, n, lo, hi, crossings, hz, wantHz, pk);
}

static void runTests() {
  gPass = gFail = 0;
  check("audio ID", wishboneRead8(PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_ID_OFFSET), 0xA1);
  check("gateware version", wishboneRead8(PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_ID_OFFSET + 1), 0x02);

  mixer.begin();
  check("mixer control", mixer.readReg(MIXER_REG_CONTROL), 0x0F);
  check("mixer config (unity gain, DC removal, jack and PCM on)", mixer.getConfig(), 0x39);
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
  checkCapture("capture SID", CAP_SOURCE_SID, 440);
  checkCapture("capture mix (SID playing)", CAP_SOURCE_MIX, 440);
  sid.V1.setGate(false);
  sid.setVolume(0);
  checkLevel("silence after SID", false);

  Serial.println("TONE:YM2149");
  ym.V1.setTone(true);
  ym.V1.setNote(69);
  ym.V1.setVolume(15);
  delay(TONE_MS);
  checkLevel("YM2149 tone", true);
  checkCapture("capture YM2149", CAP_SOURCE_YM, 440);
  ym.V1.setVolume(0);
  checkLevel("silence after YM2149", false);

  Serial.println("TONE:POKEY");
  pokey.CH1.setDistortion(POKEY_DIST_PURE_TONE);
  pokey.CH1.setFrequency(71);                 // about 444 Hz
  pokey.CH1.setVolume(15);
  delay(TONE_MS);
  checkLevel("POKEY tone", true);
  checkCapture("capture POKEY", CAP_SOURCE_POKEY, 444);
  pokey.CH1.setVolume(0);
  checkLevel("silence after POKEY", false);

  Serial.println("TONE:MIXER_MUTE");
  sid.setVolume(15);
  sid.V1.setNote(69, true);
  mixer.mute(true);
  delay(100);
  checkLevel("muted", false);
  checkCapture("capture muted mix is silent", CAP_SOURCE_MIX, 0);
  mixer.mute(false);
  checkLevel("unmuted", true);
  sid.V1.setGate(false);
  sid.setVolume(0);

  // Silence is 0 at any master volume, with the SID on or off (0.3.0: -256 at master 255, the
  // mid-scale moved with the master volume and vanished when the SID was off).
  Serial.println("TONE:SILENCE_OFFSET");
  mixer.setMasterVolume(255);
  delay(300);                                 // the DC trackers settle
  checkCapture("capture silence at master 255 is 0", CAP_SOURCE_MIX, -1);
  mixer.setMasterVolume(128);
  delay(100);
  checkCapture("capture silence at master 128 is 0", CAP_SOURCE_MIX, -1);
  mixer.setMasterVolume(255);
  mixer.enableSID(false);
  delay(100);
  checkCapture("capture silence with the SID off is 0", CAP_SOURCE_MIX, -1);
  mixer.enableSID(true);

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
