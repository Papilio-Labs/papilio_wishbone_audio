// PapilioAudioOS.cpp - CLI plugin implementation for papilio_wishbone_audio

#include "PapilioAudioOS.h"
#include <stdlib.h>
#include <string.h>

#ifdef ENABLE_PAPILIO_OS

PapilioAudioOS* PapilioAudioOS::_instance = nullptr;

// Parse a whole token as a decimal or 0x-hex number and check the range.
static bool parseRange(const char* token, long lo, long hi, long& out) {
    if (!token || !*token) return false;
    char* end = nullptr;
    long v = strtol(token, &end, 0);
    if (end == token || *end != '\0' || v < lo || v > hi) return false;
    out = v;
    return true;
}

PapilioAudioOS::PapilioAudioOS(SID6581* sid, YM2149* ym, POKEY* pokey, AudioMixer* mixer, uint16_t baseAddr)
    : _sid(sid), _ym(ym), _pokey(pokey), _mixer(mixer), _base(baseAddr), _sidReady(false), _ymReady(false), _hwReady(false) {
    _instance = this;
    registerCommands();
}

// The generated CLI setup only constructs the chips, so the first command sets up the YM2149,
// POKEY and mixer (channel addresses and the mixer control byte) once the bus is running.
// A sketch that already called begin() on them (AudioCLI) is unaffected.
void PapilioAudioOS::ensureReady() {
    if (_hwReady) return;
    if (_mixer) _mixer->begin();
    if (_ym) _ym->begin();
    if (_pokey) _pokey->begin();
    _hwReady = true;
}

void PapilioAudioOS::registerCommands() {
    static const PapilioArgSpec sidArgs[] = {
        {"note", PAPILIO_ARG_STRING, true, "MIDI note 0-127 (60 = middle C) or off"},
        {"wave", PAPILIO_ARG_STRING, false, "saw (default) | tri | pulse | noise"},
    };
    static const PapilioArgSpec ymArg[]     = {{"note", PAPILIO_ARG_STRING, true, "MIDI note 0-127 (60 = middle C) or off"}};
    static const PapilioArgSpec pokeyArg[]  = {{"divider", PAPILIO_ARG_STRING, true, "Frequency divider 0-255 (about 64000 / (2 * (divider + 1)) Hz) or off"}};
    static const PapilioArgSpec volumeArg[] = {{"level", PAPILIO_ARG_INT, true, "Master volume 0-255"}};
    static const PapilioArgSpec muteArg[]   = {{"on", PAPILIO_ARG_INT, false, "1 = mute (default), 0 = unmute"}};
    static const PapilioArgSpec gainArg[]   = {{"mode", PAPILIO_ARG_STRING, true, "unity (the default) | half (the level of library 0.2)"}};
    static const PapilioArgSpec boostArg[]  = {{"factor", PAPILIO_ARG_INT, true, "SID boost 1, 2, 4 or 8"}};
    static const PapilioArgSpec outArg[]    = {{"which", PAPILIO_ARG_STRING, true, "jack | pcm | both"}};
    static const PapilioArgSpec dcArg[]     = {{"mode", PAPILIO_ARG_STRING, true, "on | off"}};
    static const PapilioArgSpec capReadArgs[] = {
        {"offset", PAPILIO_ARG_INT, true, "First sample, 0-4095"},
        {"count", PAPILIO_ARG_INT, true, "Samples, 1-400 (machine mode replies hold 1200 bytes)"},
    };
    static const PapilioArgSpec captureArgs[] = {
        {"source", PAPILIO_ARG_STRING, false, "mix (default) | sid | ym | pokey"},
        {"length", PAPILIO_ARG_INT, false, "Samples 1-4096 (default 4096, 48 kHz)"},
        {"threshold", PAPILIO_ARG_INT, false, "Start when the signal rises through this sample value (-32768..32767); default: start at once"},
    };
    PapilioOS.registerCommand("audio", "tutorial", handleTutorial, "Interactive audio tutorial");
    PapilioOS.registerCommand("audio", "help",     handleHelp,     "Show all audio commands", nullptr, 0, true);
    PapilioOS.registerCommand("audio", "status",   handleStatus,   "Show audio gateware ID and mixer state", nullptr, 0, true);
    PapilioOS.registerCommand("audio", "sid",      handleSid,      "Play a note on the SID 6581: audio sid 60 saw", sidArgs, 2, false);
    PapilioOS.registerCommand("audio", "ym",       handleYm,       "Play a note on the YM2149: audio ym 69", ymArg, 1, false);
    PapilioOS.registerCommand("audio", "pokey",    handlePokey,    "Play a pure tone on the POKEY: audio pokey 71", pokeyArg, 1, false);
    PapilioOS.registerCommand("audio", "volume",   handleVolume,   "Set the master volume 0-255: audio volume 200", volumeArg, 1, false);
    PapilioOS.registerCommand("audio", "mute",     handleMute,     "Mute or unmute the output: audio mute 1", muteArg, 1, false);
    PapilioOS.registerCommand("audio", "stop",     handleStop,     "Silence every voice and channel of all chips", nullptr, 0, false);
    PapilioOS.registerCommand("audio", "gain",     handleGain,     "Set the output gain: audio gain unity", gainArg, 1, false);
    PapilioOS.registerCommand("audio", "boost",    handleBoost,    "Boost the SID swing x1, x2, x4 or x8: audio boost 4", boostArg, 1, false);
    PapilioOS.registerCommand("audio", "out",      handleOut,      "Choose the outputs: audio out both", outArg, 1, false);
    PapilioOS.registerCommand("audio", "dc",       handleDc,       "Remove the DC of the YM2149 and POKEY: audio dc on", dcArg, 1, false);
    PapilioOS.registerCommand("audio", "capture",  handleCapture,  "Record up to 4096 samples and print them as base64 with peak and average: audio capture sid", captureArgs, 3, false);
    PapilioOS.registerCommand("audio", "caparm",   handleCapArm,   "Arm a capture and return at once (for tools): audio caparm sid 4096", captureArgs, 3, false);
    PapilioOS.registerCommand("audio", "capstatus", handleCapStatus, "State, peak, average and clip of the capture", nullptr, 0, true);
    PapilioOS.registerCommand("audio", "capread",  handleCapRead,  "Print 1-400 captured samples from an offset as base64: audio capread 0 400", capReadArgs, 2, true);
    // Interactive tutorial: for people only, never listed or run in machine mode (papilio_os 0.4.0)
    PapilioOS.setHidden("audio", "tutorial");
}

void PapilioAudioOS::handleTutorial(int argc, char** argv) {
    static const PapilioTutorialStep steps[] = {
        {"Check that the audio gateware answers", "audio status"},
        {"Play middle C on the SID (sawtooth)", "audio sid 60 saw"},
        {"A softer triangle wave an octave up", "audio sid 72 tri"},
        {"Stop the SID note", "audio sid off"},
        {"Play A4 on the YM2149", "audio ym 69"},
        {"Stop the YM2149 note", "audio ym off"},
        {"Play a pure tone on the POKEY (divider 71 is about 444 Hz)", "audio pokey 71"},
        {"Stop the POKEY", "audio pokey off"},
        {"Turn the master volume down", "audio volume 100"},
        {"Play the SID again, quieter", "audio sid 64"},
        {"Mute the output", "audio mute 1"},
        {"Unmute (the SID note starts sounding again)", "audio mute 0"},
        {"Silence every voice and channel", "audio stop"},
        {"Play a SID note and record it (prints base64 samples, peak and average)", "audio sid 69"},
        {"Record 1024 samples of the SID", "audio capture sid 1024"},
        {"Boost the SID swing x2 (the limiter clips a loud mix)", "audio boost 2"},
        {"Back to the half-gain level of version 0.2", "audio gain half"},
        {"Stop again", "audio stop"},
    };
    PapilioOS.startTutorial("Audio tutorial", steps, sizeof(steps) / sizeof(steps[0]),
                            "Run 'audio help' for the full command list.");
}

void PapilioAudioOS::handleHelp(int argc, char** argv) {
    PapilioOS.out().println("\nAudio Commands:");
    PapilioOS.out().println("  audio tutorial                       - Interactive tutorial");
    PapilioOS.out().println("  audio status                         - Gateware ID and mixer state");
    PapilioOS.out().println("  audio sid <note|off> [saw|tri|pulse|noise] - Note on SID voice 1 (MIDI 0-127)");
    PapilioOS.out().println("  audio ym <note|off>                  - Note on YM2149 channel A");
    PapilioOS.out().println("  audio pokey <divider|off>            - Pure tone on POKEY channel 1 (divider 0-255)");
    PapilioOS.out().println("  audio volume <0-255>                 - Master volume");
    PapilioOS.out().println("  audio mute [0|1]                     - Mute (1) or unmute (0)");
    PapilioOS.out().println("  audio stop                           - Silence every voice and channel");
    PapilioOS.out().println("  audio gain <unity|half>              - Output gain (unity = twice the 0.2 level)");
    PapilioOS.out().println("  audio boost <1|2|4|8>                - Boost the SID swing (the limiter clips a loud mix)");
    PapilioOS.out().println("  audio out <jack|pcm|both>            - Which outputs are on");
    PapilioOS.out().println("  audio dc <on|off>                    - Remove the DC of the YM2149 and POKEY (default on)");
    PapilioOS.out().println("  audio capture [mix|sid|ym|pokey] [length] [threshold] - Record up to 4096 samples (48 kHz), print base64");
    PapilioOS.out().println("  audio caparm | capstatus | capread <offset> <count> - the same in steps (tools: 1200-byte replies)");
    PapilioOS.out().println("\nMIDI note 60 is middle C, 69 is A4 (440 Hz).");
}

void PapilioAudioOS::handleStatus(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    uint16_t base = _instance->_base;
    uint8_t id = wishboneRead8(base + PAPILIO_AUDIO_ID_OFFSET);
    PapilioOS.out().printf("\nAudio block at 0x%04X: ID 0x%02X (%s)\n", base, id,
                           id == 0xA1 ? "papilio_audio_wb present" : "NOT FOUND, check the FPGA design");
    AudioMixer* mx = _instance->_mixer;
    uint8_t ctrl = mx->readReg(MIXER_REG_CONTROL);
    PapilioOS.out().printf("  Mixer: %s%s, SID %s, YM2149 %s, POKEY %s\n", (ctrl & MIXER_CTRL_ENABLE) ? "on" : "off",
                           (ctrl & MIXER_CTRL_MUTE) ? " (muted)" : "",
                           (ctrl & MIXER_CTRL_CH1_ENABLE) ? "on" : "off",
                           (ctrl & MIXER_CTRL_CH2_ENABLE) ? "on" : "off",
                           (ctrl & MIXER_CTRL_CH3_ENABLE) ? "on" : "off");
    PapilioOS.out().printf("  Master volume %u, SID volume %u, YM2149 volume %u, POKEY volume %u\n",
                           mx->readReg(MIXER_REG_MASTER_VOL), mx->readReg(MIXER_REG_CH1_VOL),
                           mx->readReg(MIXER_REG_CH2_VOL), mx->readReg(MIXER_REG_CH3_VOL));
    uint8_t cfg = mx->getConfig();
    PapilioOS.out().printf("  Gain %s, SID boost x%u, YM/POKEY DC removal %s, jack %s, PCM %s, level %u, gateware version %u\n",
                           (cfg & MIXCFG_UNITY_GAIN) ? "unity" : "half",
                           1u << ((cfg & MIXCFG_BOOST_MASK) >> MIXCFG_BOOST_SHIFT),
                           (cfg & MIXCFG_DC_REMOVE) ? "on" : "off",
                           (cfg & MIXCFG_JACK_ON) ? "on" : "off", (cfg & MIXCFG_PCM_ON) ? "on" : "off",
                           mx->level(), wishboneRead8(base + PAPILIO_AUDIO_ID_OFFSET + 1));
}

void PapilioAudioOS::handleSid(int argc, char** argv) {
    if (!_instance || !_instance->_sid) {
        PapilioOS.out().println("Error: SID not initialized");
        return;
    }
    _instance->ensureReady();
    if (argc < 2) {
        PapilioOS.out().println("Usage: audio sid <note|off> [saw|tri|pulse|noise]");
        return;
    }
    SID6581* sid = _instance->_sid;
    if (!_instance->_sidReady) {
        sid->setVolume(15);
        sid->V1.setEnvelopeAttack(0);
        sid->V1.setEnvelopeDecay(0);
        sid->V1.setEnvelopeSustain(15);
        sid->V1.setEnvelopeRelease(2);
        _instance->_sidReady = true;
    }
    if (strcmp(argv[1], "off") == 0) {
        sid->V1.setGate(false);
        PapilioOS.out().println("SID off");
        return;
    }
    long note;
    if (!parseRange(argv[1], 0, 127, note)) {
        PapilioOS.out().println("Error: note must be 0-127 or off");
        return;
    }
    const char* wave = (argc > 2) ? argv[2] : "saw";
    if (strcmp(wave, "tri") != 0 && strcmp(wave, "saw") != 0 && strcmp(wave, "pulse") != 0 && strcmp(wave, "noise") != 0) {
        PapilioOS.out().println("Error: wave must be saw, tri, pulse or noise");
        return;   // validated before touching the SID, so a playing note is left alone
    }
    sid->V1.setGate(false);
    sid->V1.setTriangle(false);
    sid->V1.setSawtooth(false);
    sid->V1.setSquare(false);
    sid->V1.setNoise(false);
    if (strcmp(wave, "tri") == 0)        sid->V1.setTriangle(true);
    else if (strcmp(wave, "saw") == 0)   sid->V1.setSawtooth(true);
    else if (strcmp(wave, "pulse") == 0) sid->V1.setSquare(true, 2048);
    else sid->V1.setNoise(true);
    sid->V1.setNote((uint8_t)note, true);
    PapilioOS.out().printf("SID note %ld (%s)\n", note, wave);
}

void PapilioAudioOS::handleYm(int argc, char** argv) {
    if (!_instance || !_instance->_ym) {
        PapilioOS.out().println("Error: YM2149 not initialized");
        return;
    }
    _instance->ensureReady();
    if (argc < 2) {
        PapilioOS.out().println("Usage: audio ym <note|off>");
        return;
    }
    YM2149* ym = _instance->_ym;
    if (strcmp(argv[1], "off") == 0) {
        ym->V1.setVolume(0);
        PapilioOS.out().println("YM2149 off");
        return;
    }
    long note;
    if (!parseRange(argv[1], 0, 127, note)) {
        PapilioOS.out().println("Error: note must be 0-127 or off");
        return;
    }
    if (!_instance->_ymReady) {
        ym->V1.setTone(true);
        _instance->_ymReady = true;
    }
    ym->V1.setNote((uint8_t)note);
    ym->V1.setVolume(15);
    PapilioOS.out().printf("YM2149 note %ld\n", note);
}

void PapilioAudioOS::handlePokey(int argc, char** argv) {
    if (!_instance || !_instance->_pokey) {
        PapilioOS.out().println("Error: POKEY not initialized");
        return;
    }
    _instance->ensureReady();
    if (argc < 2) {
        PapilioOS.out().println("Usage: audio pokey <divider 0-255|off>");
        return;
    }
    POKEY* pokey = _instance->_pokey;
    if (strcmp(argv[1], "off") == 0) {
        pokey->CH1.setVolume(0);
        PapilioOS.out().println("POKEY off");
        return;
    }
    long divider;
    if (!parseRange(argv[1], 0, 255, divider)) {
        PapilioOS.out().println("Error: divider must be 0-255 or off");
        return;
    }
    pokey->CH1.setDistortion(POKEY_DIST_PURE_TONE);
    pokey->CH1.setFrequency((uint8_t)divider);
    pokey->CH1.setVolume(15);
    PapilioOS.out().printf("POKEY divider %ld\n", divider);
}

void PapilioAudioOS::handleVolume(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    long level;
    if (argc < 2 || !parseRange(argv[1], 0, 255, level)) {
        PapilioOS.out().println("Usage: audio volume <0-255>");
        return;
    }
    _instance->_mixer->setMasterVolume((uint8_t)level);
    PapilioOS.out().printf("Master volume %ld\n", level);
}

void PapilioAudioOS::handleMute(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    long on = 1;
    if (argc > 1 && !parseRange(argv[1], 0, 1, on)) {
        PapilioOS.out().println("Usage: audio mute [0|1]");
        return;
    }
    _instance->_mixer->mute(on != 0);
    PapilioOS.out().println(on ? "Muted" : "Unmuted");
}

void PapilioAudioOS::handleStop(int argc, char** argv) {
    if (!_instance) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    if (_instance->_sid) {
        _instance->_sid->V1.setGate(false);
        _instance->_sid->V2.setGate(false);
        _instance->_sid->V3.setGate(false);
    }
    if (_instance->_ym) {
        _instance->_ym->V1.setVolume(0);
        _instance->_ym->V2.setVolume(0);
        _instance->_ym->V3.setVolume(0);
    }
    if (_instance->_pokey) {
        _instance->_pokey->CH1.setVolume(0);
        _instance->_pokey->CH2.setVolume(0);
        _instance->_pokey->CH3.setVolume(0);
        _instance->_pokey->CH4.setVolume(0);
    }
    PapilioOS.out().println("Stopped");
}

void PapilioAudioOS::handleGain(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    if (argc < 2 || (strcmp(argv[1], "unity") != 0 && strcmp(argv[1], "half") != 0)) {
        PapilioOS.out().println("Usage: audio gain <unity|half>");
        return;
    }
    bool unity = strcmp(argv[1], "unity") == 0;
    _instance->_mixer->setGain(unity);
    PapilioOS.out().printf("Gain %s\n", unity ? "unity" : "half");
}

void PapilioAudioOS::handleBoost(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    long factor;
    if (argc < 2 || !parseRange(argv[1], 1, 8, factor) || !_instance->_mixer->setSidBoost((uint8_t)factor)) {
        PapilioOS.out().println("Usage: audio boost <1|2|4|8>");
        return;
    }
    PapilioOS.out().printf("SID boost x%ld\n", factor);
}

void PapilioAudioOS::handleDc(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    bool on;
    if (argc >= 2 && strcmp(argv[1], "on") == 0)       on = true;
    else if (argc >= 2 && strcmp(argv[1], "off") == 0) on = false;
    else {
        PapilioOS.out().println("Usage: audio dc <on|off>");
        return;
    }
    _instance->_mixer->setDcRemoval(on);
    PapilioOS.out().printf("YM2149/POKEY DC removal %s\n", on ? "on" : "off");
}

void PapilioAudioOS::handleOut(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    bool jack, pcm;
    if (argc >= 2 && strcmp(argv[1], "jack") == 0)      { jack = true;  pcm = false; }
    else if (argc >= 2 && strcmp(argv[1], "pcm") == 0)  { jack = false; pcm = true; }
    else if (argc >= 2 && strcmp(argv[1], "both") == 0) { jack = true;  pcm = true; }
    else {
        PapilioOS.out().println("Usage: audio out <jack|pcm|both>");
        return;
    }
    _instance->_mixer->setOutputs(jack, pcm);
    PapilioOS.out().printf("Outputs: jack %s, PCM %s\n", jack ? "on" : "off", pcm ? "on" : "off");
}

// Base64 of a byte block, printed in pieces so no big string is built.
static void printBase64(Print& out, const uint8_t* data, size_t len) {
    static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    char piece[257];
    size_t n = 0;
    for (size_t i = 0; i < len; i += 3) {
        uint32_t v = (uint32_t)data[i] << 16;
        if (i + 1 < len) v |= (uint32_t)data[i + 1] << 8;
        if (i + 2 < len) v |= data[i + 2];
        piece[n++] = tbl[(v >> 18) & 63];
        piece[n++] = tbl[(v >> 12) & 63];
        piece[n++] = (i + 1 < len) ? tbl[(v >> 6) & 63] : '=';
        piece[n++] = (i + 2 < len) ? tbl[v & 63] : '=';
        if (n >= 256) { piece[n] = 0; out.print(piece); n = 0; }
    }
    if (n) { piece[n] = 0; out.print(piece); }
}

// Parse "[source] [length] [threshold]" (argv[1..]) for capture and caparm.
static bool parseCaptureArgs(int argc, char** argv, AudioCaptureSource& src, const char*& srcName,
                             long& length, long& thresh, bool& useThreshold) {
    src = CAP_SOURCE_MIX; srcName = "mix";
    length = CAP_MAX_SAMPLES; thresh = 0; useThreshold = false;
    if (argc > 1) {
        if (strcmp(argv[1], "mix") == 0)        { src = CAP_SOURCE_MIX;   srcName = "mix"; }
        else if (strcmp(argv[1], "sid") == 0)   { src = CAP_SOURCE_SID;   srcName = "sid"; }
        else if (strcmp(argv[1], "ym") == 0)    { src = CAP_SOURCE_YM;    srcName = "ym"; }
        else if (strcmp(argv[1], "pokey") == 0) { src = CAP_SOURCE_POKEY; srcName = "pokey"; }
        else return false;
    }
    if (argc > 2 && !parseRange(argv[2], 1, CAP_MAX_SAMPLES, length)) return false;
    if (argc > 3) {
        if (!parseRange(argv[3], -32768, 32767, thresh)) return false;
        useThreshold = true;
    }
    return true;
}

static const char* const kCaptureUsage = "Usage: audio capture [mix|sid|ym|pokey] [length 1-4096] [threshold]";

// audio capture [mix|sid|ym|pokey] [length] [threshold]
// Output (one item per line, DATA is one line):
//   CAPTURE source=<s> rate=48000 samples=<n> status=0x<hex> clip=<0|1> trigger=<now|threshold>
//   PEAK <0-32768>
//   AVG <0-32768>
//   DATA <base64 of the samples, signed 16-bit little-endian>
//   END
// PEAK is the largest |sample| during the capture, AVG the mean |sample| of the last 4096 samples.
void PapilioAudioOS::handleCapture(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    AudioCaptureSource src;
    const char* srcName;
    long length, thresh;
    bool useThreshold;
    if (!parseCaptureArgs(argc, argv, src, srcName, length, thresh, useThreshold)) {
        PapilioOS.out().println(kCaptureUsage);
        return;
    }
    AudioMixer* mx = _instance->_mixer;
    mx->peak();                                   // clear the peak: it should cover the capture
    mx->captureArm(src, useThreshold, (int16_t)thresh, (uint16_t)length);
    // 4096 samples take 85 ms; a threshold trigger may wait for the signal, give it two seconds
    unsigned long start = millis();
    unsigned long limit = useThreshold ? 2500 : 500;
    while (!mx->captureDone() && millis() - start < limit) delay(5);
    uint8_t status = mx->captureStatus();
    if (!(status & CAP_STATUS_DONE)) {
        PapilioOS.out().printf("CAPTURE source=%s status=0x%02X timeout (%s)\n", srcName, status,
                               useThreshold ? "the signal never rose through the threshold" : "no samples");
        return;
    }
    uint16_t peak = mx->peak();
    uint16_t avg = mx->average();
    int16_t* buf = (int16_t*)malloc(sizeof(int16_t) * length);
    if (!buf) {
        PapilioOS.out().println("Error: out of memory");
        return;
    }
    uint16_t got = mx->captureRead(buf, (uint16_t)length);
    PapilioOS.out().printf("CAPTURE source=%s rate=%d samples=%u status=0x%02X clip=%d trigger=%s\n", srcName,
                           CAP_SAMPLE_RATE, got, status, (status & CAP_STATUS_CLIP) ? 1 : 0,
                           useThreshold ? "threshold" : "now");
    PapilioOS.out().printf("PEAK %u\nAVG %u\n", peak, avg);
    PapilioOS.out().print("DATA ");
    // little-endian int16 on the ESP32: the buffer bytes are already in wire order
    printBase64(PapilioOS.out(), (const uint8_t*)buf, (size_t)got * 2);
    PapilioOS.out().println();
    PapilioOS.out().println("END");
    free(buf);
}

// Capture state kept between caparm / capstatus / capread (a tool calls them one by one).
static const char* gCapSource = "mix";
static bool gCapThreshold = false;
static bool gCapSettled = false;               // the finished capture's peak and clip have been read
static uint16_t gCapPeak = 0;
static bool gCapClip = false;

// audio caparm [source] [length] [threshold]: start a capture and return at once
//   CAPARM source=<s> samples=<n> trigger=<now|threshold>
void PapilioAudioOS::handleCapArm(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    AudioCaptureSource src;
    const char* srcName;
    long length, thresh;
    bool useThreshold;
    if (!parseCaptureArgs(argc, argv, src, srcName, length, thresh, useThreshold)) {
        PapilioOS.out().println("Usage: audio caparm [mix|sid|ym|pokey] [length 1-4096] [threshold]");
        return;
    }
    AudioMixer* mx = _instance->_mixer;
    mx->peak();                                   // clears the peak and the clip flag
    mx->captureArm(src, useThreshold, (int16_t)thresh, (uint16_t)length);
    gCapSource = srcName;
    gCapThreshold = useThreshold;
    gCapSettled = false;
    PapilioOS.out().printf("CAPARM source=%s samples=%ld trigger=%s\n", srcName, length, useThreshold ? "threshold" : "now");
}

// audio capstatus
//   CAPSTATUS state=<idle|armed|capturing|done> source=<s> samples=<n> clip=<0|1> peak=<n> avg=<n> dc=<0|1>
// dc=1: the DC of the YM2149 and POKEY is removed (MIXCFG bit3), so their captures are centred
// peak and clip are read once when the state is done and kept until the next caparm (reading the
// peak register clears it). Before that peak is -1. AVG is the mean |sample| of the last 4096 samples.
void PapilioAudioOS::handleCapStatus(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    AudioMixer* mx = _instance->_mixer;
    uint8_t status = mx->captureStatus();
    const char* state = (status & CAP_STATUS_DONE) ? "done" : (status & CAP_STATUS_CAPTURING) ? "capturing"
                        : (status & CAP_STATUS_ARMED) ? "armed" : "idle";
    long peak = -1;
    if (status & CAP_STATUS_DONE) {
        if (!gCapSettled) {
            gCapClip = (status & CAP_STATUS_CLIP) != 0;
            gCapPeak = mx->peak();
            gCapSettled = true;
        }
        peak = gCapPeak;
    }
    PapilioOS.out().printf("CAPSTATUS state=%s source=%s samples=%u clip=%d peak=%ld avg=%u dc=%d\n", state, gCapSource,
                           mx->captureLength(), gCapClip ? 1 : 0, peak, mx->average(),
                           (mx->getConfig() & MIXCFG_DC_REMOVE) ? 1 : 0);
}

// audio capread <offset> <count>   (count 1-400: the reply of machine mode holds 1200 bytes)
//   CAPDATA <offset> <count> <base64 of count signed 16-bit little-endian samples>
void PapilioAudioOS::handleCapRead(int argc, char** argv) {
    if (!_instance || !_instance->_mixer) {
        PapilioOS.out().println("Error: audio not initialized");
        return;
    }
    _instance->ensureReady();
    long offset, count;
    if (argc < 3 || !parseRange(argv[1], 0, CAP_MAX_SAMPLES - 1, offset) || !parseRange(argv[2], 1, 400, count)) {
        PapilioOS.out().println("Usage: audio capread <offset 0-4095> <count 1-400>");
        return;
    }
    int16_t buf[400];
    uint16_t got = _instance->_mixer->captureRead(buf, (uint16_t)count, (uint16_t)offset);
    PapilioOS.out().printf("CAPDATA %ld %u ", offset, got);
    printBase64(PapilioOS.out(), (const uint8_t*)buf, (size_t)got * 2);
    PapilioOS.out().println();
}

#endif // ENABLE_PAPILIO_OS
