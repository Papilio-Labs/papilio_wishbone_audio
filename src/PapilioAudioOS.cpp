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
    PapilioOS.registerCommand("audio", "tutorial", handleTutorial, "Interactive audio tutorial");
    PapilioOS.registerCommand("audio", "help",     handleHelp,     "Show all audio commands", nullptr, 0, true);
    PapilioOS.registerCommand("audio", "status",   handleStatus,   "Show audio gateware ID and mixer state", nullptr, 0, true);
    PapilioOS.registerCommand("audio", "sid",      handleSid,      "Play a note on the SID 6581: audio sid 60 saw", sidArgs, 2, false);
    PapilioOS.registerCommand("audio", "ym",       handleYm,       "Play a note on the YM2149: audio ym 69", ymArg, 1, false);
    PapilioOS.registerCommand("audio", "pokey",    handlePokey,    "Play a pure tone on the POKEY: audio pokey 71", pokeyArg, 1, false);
    PapilioOS.registerCommand("audio", "volume",   handleVolume,   "Set the master volume 0-255: audio volume 200", volumeArg, 1, false);
    PapilioOS.registerCommand("audio", "mute",     handleMute,     "Mute or unmute the output: audio mute 1", muteArg, 1, false);
    PapilioOS.registerCommand("audio", "stop",     handleStop,     "Silence every voice and channel of all chips", nullptr, 0, false);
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

#endif // ENABLE_PAPILIO_OS
