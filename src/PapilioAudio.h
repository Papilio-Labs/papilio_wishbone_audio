/**
 * @file PapilioAudio.h
 * @brief Main header of the Papilio Audio library (papilio_wishbone_audio)
 *
 * Retro sound chips in the FPGA, played from the ESP32 over the Papilio Wishbone bus
 * (papilio_wishbone_bus): SID 6581, YM2149, POKEY and a mixer with a sigma-delta DAC.
 *
 * Call wishboneInit() (from papilio_wishbone_bus) before begin() of any chip.
 *
 * @license GPL-3.0
 */

#ifndef PAPILIO_AUDIO_H
#define PAPILIO_AUDIO_H

#include <Arduino.h>
#include <SPI.h>
#include <WishboneSPI.h>     // papilio_wishbone_bus

#include "SID6581.h"
#include "YM2149.h"
#include "POKEY.h"
#include "AudioMixer.h"
#include "SIDPlayer.h"
#include "YMPlayer.h"

// The audio block is one slot of the Wishbone bus (slot tier, 0x100 bytes per slot).
// Default is slot 2 (0x0200); slot 0 is the system peripheral and slot 1 the RGB LED in
// the standard designs. It never overlaps the HDMI window (0x2000-0x9FFF) or the
// DDR3/SDRAM windows. Change the slot with the gateware (SLOT_CONNECT) and define
// PAPILIO_AUDIO_BASE_ADDR to the same address, or use wishboneSlotBaseAddress(slot, addr).
#ifndef PAPILIO_AUDIO_BASE_ADDR
#define PAPILIO_AUDIO_BASE_ADDR 0x0200
#endif

// Offsets inside the audio block (see gateware/README.md for the register map)
#define PAPILIO_AUDIO_SID_OFFSET     0x00   // SID 6581 registers 0x00-0x1F
#define PAPILIO_AUDIO_YM2149_OFFSET  0x20   // YM2149 registers 0x20-0x2D
#define PAPILIO_AUDIO_POKEY_OFFSET   0x40   // POKEY registers 0x40-0x4F
#define PAPILIO_AUDIO_MIXER_OFFSET   0x60   // mixer registers 0x60-0x66
#define PAPILIO_AUDIO_ID_OFFSET      0x70   // reads 0xA1 when the audio gateware is present

#ifndef WB_AUDIO_SID_BASE
#define WB_AUDIO_SID_BASE     (PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_SID_OFFSET)
#endif
#ifndef WB_AUDIO_YM2149_BASE
#define WB_AUDIO_YM2149_BASE  (PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_YM2149_OFFSET)
#endif
#ifndef WB_AUDIO_POKEY_BASE
#define WB_AUDIO_POKEY_BASE   (PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_POKEY_OFFSET)
#endif
#ifndef WB_AUDIO_MIXER_BASE
#define WB_AUDIO_MIXER_BASE   (PAPILIO_AUDIO_BASE_ADDR + PAPILIO_AUDIO_MIXER_OFFSET)
#endif

/** True when the audio gateware answers at the given block base address (reads the ID register). */
inline bool papilioAudioPresent(uint16_t base = PAPILIO_AUDIO_BASE_ADDR) {
    return wishboneRead8(base + PAPILIO_AUDIO_ID_OFFSET) == 0xA1;
}

#endif // PAPILIO_AUDIO_H
