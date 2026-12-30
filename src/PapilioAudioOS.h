// PapilioAudioOS.h - CLI plugin for papilio_wishbone_audio
// Provides the 'audio' command group when ENABLE_PAPILIO_OS is defined.

#ifndef PAPILIO_AUDIO_OS_H
#define PAPILIO_AUDIO_OS_H

#ifdef ENABLE_PAPILIO_OS

#include <PapilioOS.h>
#include "PapilioAudio.h"

// CLI plugin for the audio block. Auto-registers the 'audio' commands when constructed.
//
// Required commands (Papilio Library Standards):
//   audio tutorial          - Interactive step-by-step guide (people only, hidden in machine mode)
//   audio help              - Show all commands
//   audio status            - Gateware ID and mixer state
//
// Functional commands:
//   audio sid <note|off> [saw|tri|pulse|noise]  - Play a MIDI note (0-127) on SID voice 1
//   audio ym <note|off>                         - Play a MIDI note on YM2149 channel A
//   audio pokey <divider|off>                   - Pure tone on POKEY channel 1 (frequency divider 0-255)
//   audio volume <0-255>                        - Master volume
//   audio mute [0|1]                            - Mute (1, default) or unmute (0)
//   audio stop                                  - Silence both chips
//   audio gain <unity|half>                     - Output gain (unity = twice the 0.2 level)
//   audio boost <1|2|4|8>                       - Boost the SID swing (the limiter clips a loud mix)
//   audio out <jack|pcm|both>                   - Which outputs are on
//   audio capture [mix|sid|ym|pokey] [len] [thresh] - Record up to 4096 samples (48 kHz) and print
//                                                  them as base64 with peak and average
//   audio caparm [source] [len] [thresh]        - Arm a capture and return at once (for tools)
//   audio capstatus                             - State of the capture, peak, average, clip
//   audio capread <offset> <count>              - Print count samples (1-400) from offset as base64
//
// Papilio OS machine mode returns at most 1200 bytes of output per command, so a tool reads
// a capture with caparm, capstatus and capread blocks of 400 samples; `capture` prints it all.
class PapilioAudioOS {
public:
    PapilioAudioOS(SID6581* sid, YM2149* ym, POKEY* pokey, AudioMixer* mixer, uint16_t baseAddr = PAPILIO_AUDIO_BASE_ADDR);

private:
    SID6581* _sid;
    YM2149* _ym;
    POKEY* _pokey;
    AudioMixer* _mixer;
    uint16_t _base;
    bool _sidReady;
    bool _ymReady;
    bool _hwReady;
    void ensureReady();
    void registerCommands();

    static void handleTutorial(int argc, char** argv);
    static void handleHelp(int argc, char** argv);
    static void handleStatus(int argc, char** argv);
    static void handleSid(int argc, char** argv);
    static void handleYm(int argc, char** argv);
    static void handlePokey(int argc, char** argv);
    static void handleVolume(int argc, char** argv);
    static void handleMute(int argc, char** argv);
    static void handleStop(int argc, char** argv);
    static void handleGain(int argc, char** argv);
    static void handleBoost(int argc, char** argv);
    static void handleOut(int argc, char** argv);
    static void handleDc(int argc, char** argv);
    static void handleCapture(int argc, char** argv);
    static void handleCapArm(int argc, char** argv);
    static void handleCapStatus(int argc, char** argv);
    static void handleCapRead(int argc, char** argv);

    static PapilioAudioOS* _instance;
};

#endif // ENABLE_PAPILIO_OS
#endif // PAPILIO_AUDIO_OS_H
