/**
 * @file AudioMixer.h
 * @brief Audio mixer for combining multiple sound chip outputs
 * 
 * The AudioMixer allows mixing outputs from multiple sound chips
 * (SID, YM2149, POKEY) into a single audio output via sigma-delta DAC.
 * It also sets the output gain and the output switches (jack, 48 kHz PCM port) and drives
 * the audio capture buffer, which lets software look at the audio without a speaker.
 * 
 * @author GadgetFactory
 * @license GPL-3.0
 */

#ifndef AUDIO_MIXER_H
#define AUDIO_MIXER_H

#include <Arduino.h>
#include "WishboneSPI.h"

// Audio Mixer Register addresses
#define MIXER_REG_CONTROL       0x00    // Control register
#define MIXER_REG_MASTER_VOL    0x01    // Master volume
#define MIXER_REG_CH1_VOL       0x02    // Channel 1 (SID) volume
#define MIXER_REG_CH2_VOL       0x03    // Channel 2 (YM2149) volume
#define MIXER_REG_CH3_VOL       0x04    // Channel 3 (POKEY) volume
#define MIXER_REG_STATUS        0x05    // Status register
#define MIXER_REG_LEVEL         0x06    // Level meter (read only)
#define MIXER_REG_MIXCFG        0x07    // Gain, SID boost and output switches (gateware version 2)

// MIXCFG bits
#define MIXCFG_UNITY_GAIN       0x01    // 1 = unity gain (>>8), 0 = half gain (>>9, the 0.2 level)
#define MIXCFG_BOOST_SHIFT      1       // bits 2:1 SID boost: x1, x2, x4, x8
#define MIXCFG_BOOST_MASK       0x06
#define MIXCFG_DC_REMOVE        0x08    // 1 = remove the DC of the YM2149 and POKEY (a tone is centred on zero)
#define MIXCFG_JACK_ON          0x10    // audio jack output
#define MIXCFG_PCM_ON           0x20    // PCM port (off sends zeros, pcm_valid keeps running)
#define MIXCFG_RESET            0x39    // unity gain, boost x1, DC removal on, jack on, PCM on

// Capture registers, offsets from the audio block base (0x0230 in slot 2). The mixer base is
// block base + 0x60, so the capture base is the mixer base - AUDIO_CAP_FROM_MIXER.
#define AUDIO_CAP_FROM_MIXER    0x30
#define CAP_REG_CTRL            0x00    // bit0 ARM, bit1 threshold trigger, bits 3:2 source
#define CAP_REG_STATUS          0x01    // bit0 armed, bit1 capturing, bit2 done, bit3 clip
#define CAP_REG_THRESH          0x02    // signed 16-bit threshold (low byte; high byte at 0x03)
#define CAP_REG_LEN             0x04    // samples to capture 1-4096 (low byte; high byte at 0x05)
#define CAP_REG_PTR_RST         0x06    // write: read pointer to sample 0
#define CAP_REG_DATA            0x07    // sample data (read; a 32-bit read gives two samples)
#define CAP_REG_PEAK            0x09    // 16-bit peak |sample|, read clears
#define CAP_REG_AVG             0x0B    // 16-bit mean |sample| over 4096 samples
#define CAP_STATUS_ARMED        0x01
#define CAP_STATUS_CAPTURING    0x02
#define CAP_STATUS_DONE         0x04
#define CAP_STATUS_CLIP         0x08
#define CAP_MAX_SAMPLES         4096
#define CAP_SAMPLE_RATE         48000

/** What the capture buffer records (CAP_CTRL bits 3:2). */
enum AudioCaptureSource : uint8_t {
    CAP_SOURCE_MIX   = 0,   ///< mixer output (what the jack and the PCM port carry)
    CAP_SOURCE_SID   = 1,   ///< SID core output, before the mixer
    CAP_SOURCE_YM    = 2,   ///< YM2149 core output, before the mixer
    CAP_SOURCE_POKEY = 3    ///< POKEY core output, before the mixer
};

// Control register bits
#define MIXER_CTRL_ENABLE       0x01    // Enable mixer output
#define MIXER_CTRL_CH1_ENABLE   0x02    // Enable channel 1 (SID)
#define MIXER_CTRL_CH2_ENABLE   0x04    // Enable channel 2 (YM2149)
#define MIXER_CTRL_CH3_ENABLE   0x08    // Enable channel 3 (POKEY)
#define MIXER_CTRL_MUTE         0x80    // Mute all output

/**
 * @class AudioMixer
 * @brief Controls audio mixing from multiple sound sources
 */
class AudioMixer {
public:
    /**
     * @brief Constructor
     * @param baseAddr Base address for mixer (default 0x0260)
     */
    AudioMixer(uint16_t baseAddr = 0x0260);
    
    /**
     * @brief Initialize the mixer
     */
    void begin();
    
    /**
     * @brief Enable the mixer output
     * @param enable True to enable
     */
    void enable(bool enable = true);
    
    /**
     * @brief Mute all audio output
     * @param mute True to mute
     */
    void mute(bool mute = true);
    
    /**
     * @brief Set master volume
     * @param volume Volume level (0-255)
     */
    void setMasterVolume(uint8_t volume);
    
    /**
     * @brief Get master volume
     * @return Current master volume
     */
    uint8_t getMasterVolume();
    
    /**
     * @brief Enable/disable SID input
     * @param enable True to enable
     */
    void enableSID(bool enable = true);
    
    /**
     * @brief Enable/disable YM2149 input
     * @param enable True to enable
     */
    void enableYM2149(bool enable = true);
    
    /**
     * @brief Enable/disable POKEY input
     * @param enable True to enable
     */
    void enablePOKEY(bool enable = true);
    
    /**
     * @brief Set SID channel volume
     * @param volume Volume level (0-255)
     */
    void setSIDVolume(uint8_t volume);
    
    /**
     * @brief Set YM2149 channel volume
     * @param volume Volume level (0-255)
     */
    void setYM2149Volume(uint8_t volume);
    
    /**
     * @brief Set POKEY channel volume
     * @param volume Volume level (0-255)
     */
    void setPOKEYVolume(uint8_t volume);
    
    /**
     * @brief Write to a mixer register
     * @param addr Register address
     * @param data Data to write
     */
    void writeReg(uint8_t addr, uint8_t data);
    
    /**
     * @brief Read from a mixer register
     * @param addr Register address
     * @return Register value
     */
    uint8_t readReg(uint8_t addr);
    
    /**
     * @brief Reset mixer to default state
     */
    void reset();

    // ---- gain and outputs (gateware version 2 and later)

    /**
     * @brief Set the output gain
     * @param unity True for unity gain (the default, twice as loud), false for the half gain of
     *              library version 0.2
     */
    void setGain(bool unity);

    /**
     * @brief Boost the SID swing around mid-scale
     * @param boost 1, 2, 4 or 8 (anything else is ignored). The limiter clips a loud mix.
     * @return True when the value was accepted
     */
    bool setSidBoost(uint8_t boost);

    /**
     * @brief Remove the DC level of the YM2149 and the POKEY
     * @param on True (the default) mixes only their swing around a slowly tracked DC level, so a
     *           silent chip adds nothing and a tone is centred (PCM, capture and the mix); false mixes
     *           the raw unipolar output as library 0.2 did
     */
    void setDcRemoval(bool on);

    /**
     * @brief Switch the outputs
     * @param jack True to drive the audio jack
     * @param pcm  True to send samples on the PCM port (false sends zeros, the strobe keeps running)
     */
    void setOutputs(bool jack, bool pcm);

    /** @brief Read the MIXCFG register */
    uint8_t getConfig();

    /** @brief Peak-to-peak level meter, 0 = silence (register 0x66) */
    uint8_t level();

    // ---- capture buffer: 4096 samples, signed 16-bit, 48 kHz

    /**
     * @brief Arm the capture buffer and start recording
     * @param source    Which signal to record
     * @param threshold False: start at once. True: start when the signal rises through thresh
     * @param thresh    Threshold for the threshold trigger (signed 16-bit sample value)
     * @param length    Samples to record, 1-4096
     */
    void captureArm(AudioCaptureSource source = CAP_SOURCE_MIX, bool threshold = false,
                    int16_t thresh = 0, uint16_t length = CAP_MAX_SAMPLES);

    /** @brief True when the recording is finished */
    bool captureDone();

    /** @brief Capture status byte (CAP_STATUS_* bits) */
    uint8_t captureStatus();

    /**
     * @brief Read recorded samples
     * @param buf    Destination
     * @param count  Number of samples
     * @param offset First sample to read (0 = start of the buffer). Reading the samples one
     *               block after the other (offset = the end of the last read) keeps the
     *               read pointer going; any other offset resets it and skips ahead.
     * @return Samples read
     */
    uint16_t captureRead(int16_t* buf, uint16_t count, uint16_t offset = 0);

    /** @brief Number of samples the next (or last) capture records, 1-4096 (CAP_LEN) */
    uint16_t captureLength();

    /** @brief Largest |sample| of the capture source since the last call, 0-32768 (clears it) */
    uint16_t peak();

    /** @brief Mean |sample| of the capture source over the last 4096 samples, 0-32768 */
    uint16_t average();

private:
    uint16_t _baseAddr;
    uint8_t _control;
    uint8_t _masterVolume;
    uint8_t _config;
    uint16_t _capPos;                // sample the hardware read pointer is at (after arm: 0)
    uint16_t capBase() const { return _baseAddr - AUDIO_CAP_FROM_MIXER; }
    void writeConfig();
    void writeCap8(uint8_t reg, uint8_t data) { wishboneWrite8(capBase() + reg, data); }
    uint8_t readCap8(uint8_t reg) { return wishboneRead8(capBase() + reg); }
};

#endif // AUDIO_MIXER_H
