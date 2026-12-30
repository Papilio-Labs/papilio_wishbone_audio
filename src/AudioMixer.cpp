/**
 * @file AudioMixer.cpp
 * @brief Audio mixer implementation
 * 
 * @author GadgetFactory
 * @license GPL-3.0
 */

#include "AudioMixer.h"

AudioMixer::AudioMixer(uint16_t baseAddr)
    : _baseAddr(baseAddr), _control(0), _masterVolume(255), _config(MIXCFG_RESET), _capPos(0) {
}

void AudioMixer::begin() {
    reset();
    enable(true);
}

void AudioMixer::writeReg(uint8_t addr, uint8_t data) {
    wishboneWrite8(_baseAddr + addr, data);
}

uint8_t AudioMixer::readReg(uint8_t addr) {
    return wishboneRead8(_baseAddr + addr);
}

void AudioMixer::enable(bool enable) {
    if (enable) {
        _control |= MIXER_CTRL_ENABLE;
    } else {
        _control &= ~MIXER_CTRL_ENABLE;
    }
    writeReg(MIXER_REG_CONTROL, _control);
}

void AudioMixer::mute(bool mute) {
    if (mute) {
        _control |= MIXER_CTRL_MUTE;
    } else {
        _control &= ~MIXER_CTRL_MUTE;
    }
    writeReg(MIXER_REG_CONTROL, _control);
}

void AudioMixer::setMasterVolume(uint8_t volume) {
    _masterVolume = volume;
    writeReg(MIXER_REG_MASTER_VOL, volume);
}

uint8_t AudioMixer::getMasterVolume() {
    return _masterVolume;
}

void AudioMixer::enableSID(bool enable) {
    if (enable) {
        _control |= MIXER_CTRL_CH1_ENABLE;
    } else {
        _control &= ~MIXER_CTRL_CH1_ENABLE;
    }
    writeReg(MIXER_REG_CONTROL, _control);
}

void AudioMixer::enableYM2149(bool enable) {
    if (enable) {
        _control |= MIXER_CTRL_CH2_ENABLE;
    } else {
        _control &= ~MIXER_CTRL_CH2_ENABLE;
    }
    writeReg(MIXER_REG_CONTROL, _control);
}

void AudioMixer::enablePOKEY(bool enable) {
    if (enable) {
        _control |= MIXER_CTRL_CH3_ENABLE;
    } else {
        _control &= ~MIXER_CTRL_CH3_ENABLE;
    }
    writeReg(MIXER_REG_CONTROL, _control);
}

void AudioMixer::setSIDVolume(uint8_t volume) {
    writeReg(MIXER_REG_CH1_VOL, volume);
}

void AudioMixer::setYM2149Volume(uint8_t volume) {
    writeReg(MIXER_REG_CH2_VOL, volume);
}

void AudioMixer::setPOKEYVolume(uint8_t volume) {
    writeReg(MIXER_REG_CH3_VOL, volume);
}

void AudioMixer::reset() {
    _control = MIXER_CTRL_ENABLE | MIXER_CTRL_CH1_ENABLE | 
               MIXER_CTRL_CH2_ENABLE | MIXER_CTRL_CH3_ENABLE;
    _masterVolume = 255;
    
    writeReg(MIXER_REG_CONTROL, _control);
    writeReg(MIXER_REG_MASTER_VOL, _masterVolume);
    writeReg(MIXER_REG_CH1_VOL, 255);  // SID default volume
    writeReg(MIXER_REG_CH2_VOL, 255);  // YM2149 default volume
    writeReg(MIXER_REG_CH3_VOL, 255);  // POKEY default volume
    _config = MIXCFG_RESET;
    writeConfig();
}

void AudioMixer::writeConfig() {
    writeReg(MIXER_REG_MIXCFG, _config);
}

void AudioMixer::setGain(bool unity) {
    if (unity) _config |= MIXCFG_UNITY_GAIN;
    else       _config &= ~MIXCFG_UNITY_GAIN;
    writeConfig();
}

bool AudioMixer::setSidBoost(uint8_t boost) {
    uint8_t code;
    switch (boost) {
        case 1: code = 0; break;
        case 2: code = 1; break;
        case 4: code = 2; break;
        case 8: code = 3; break;
        default: return false;
    }
    _config = (_config & ~MIXCFG_BOOST_MASK) | (code << MIXCFG_BOOST_SHIFT);
    writeConfig();
    return true;
}

void AudioMixer::setDcRemoval(bool on) {
    if (on) _config |= MIXCFG_DC_REMOVE;
    else    _config &= ~MIXCFG_DC_REMOVE;
    writeReg(MIXER_REG_MIXCFG, _config);
}

void AudioMixer::setOutputs(bool jack, bool pcm) {
    _config &= ~(MIXCFG_JACK_ON | MIXCFG_PCM_ON);
    if (jack) _config |= MIXCFG_JACK_ON;
    if (pcm)  _config |= MIXCFG_PCM_ON;
    writeConfig();
}

uint8_t AudioMixer::getConfig() {
    return readReg(MIXER_REG_MIXCFG);
}

uint8_t AudioMixer::level() {
    return readReg(MIXER_REG_LEVEL);
}

void AudioMixer::captureArm(AudioCaptureSource source, bool threshold, int16_t thresh, uint16_t length) {
    if (length < 1) length = 1;
    if (length > CAP_MAX_SAMPLES) length = CAP_MAX_SAMPLES;
    writeCap8(CAP_REG_THRESH,     (uint8_t)(thresh & 0xFF));
    writeCap8(CAP_REG_THRESH + 1, (uint8_t)((uint16_t)thresh >> 8));
    writeCap8(CAP_REG_LEN,        (uint8_t)(length & 0xFF));
    writeCap8(CAP_REG_LEN + 1,    (uint8_t)(length >> 8));
    // source and trigger mode are set by the same write that arms
    writeCap8(CAP_REG_CTRL, 0x01 | (threshold ? 0x02 : 0x00) | ((uint8_t)source << 2));
    _capPos = 0;                                                  // ARM resets the read pointer
    // PEAK and the CLIP flag run all the time, so they still hold the old source until the source switch
    // is done (the gateware drops the two windows around it). Read PEAK once now to start them afresh.
    wishboneRead16(capBase() + CAP_REG_PEAK);
}

uint16_t AudioMixer::captureLength() {
    return wishboneRead16(capBase() + CAP_REG_LEN) & 0x1FFF;
}

uint8_t AudioMixer::captureStatus() {
    return readCap8(CAP_REG_STATUS);
}

bool AudioMixer::captureDone() {
    return (captureStatus() & CAP_STATUS_DONE) != 0;
}

uint16_t AudioMixer::captureRead(int16_t* buf, uint16_t count, uint16_t offset) {
    if (offset >= CAP_MAX_SAMPLES) return 0;
    if (count > CAP_MAX_SAMPLES - offset) count = CAP_MAX_SAMPLES - offset;
    if (offset != _capPos) {
        writeCap8(CAP_REG_PTR_RST, 0);                             // skip ahead from sample 0
        uint16_t skip = offset;
        while (skip >= 2) { wishboneRead32(capBase() + CAP_REG_DATA); skip -= 2; }
        if (skip) wishboneRead16(capBase() + CAP_REG_DATA);
    }
    _capPos = offset;
    uint16_t i = 0;
    // A 32-bit read returns two samples {s[p+1], s[p]} and advances the pointer by two.
    for (; i + 1 < count; i += 2) {
        uint32_t two = wishboneRead32(capBase() + CAP_REG_DATA);
        buf[i]     = (int16_t)(two & 0xFFFF);
        buf[i + 1] = (int16_t)(two >> 16);
    }
    if (i < count) {
        buf[i] = (int16_t)wishboneRead16(capBase() + CAP_REG_DATA);    // 16-bit read: one sample
        i++;
    }
    _capPos = (uint16_t)((_capPos + i) & (CAP_MAX_SAMPLES - 1));
    return i;
}

uint16_t AudioMixer::peak() {
    return wishboneRead16(capBase() + CAP_REG_PEAK);
}

uint16_t AudioMixer::average() {
    return wishboneRead16(capBase() + CAP_REG_AVG);
}
