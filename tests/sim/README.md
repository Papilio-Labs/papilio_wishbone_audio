# Simulation tests

```
python run_all_sims.py            # from tests/sim, or: python run_all_tests.py --sim-only from the library root
```

| Test | What it checks |
|------|----------------|
| `tb_papilio_audio_mixer.v` | the mixer (volume, master, per-chip enable, mute, limiter) against the formula at half gain (bit-exact with library 0.2), unity gain, SID boost x1/x2/x4/x8 (with SID DC removal), clipping on both sides without wrap and the clip flag, the DC removal of the YM2149 and POKEY (constant level mixes to silence, swing about the DC level, volume, half gain), and the sigma-delta DAC (output density for four input levels) |
| `tb_papilio_audio_pcm.v` | the 48 kHz PCM port on its own: `pcm_valid` is one clock wide and 48 000 strobes in 27 000 000 clocks (windows of 562 and 563), mid-scale 0, full scale +32767 / -32768, steps, a 1 kHz sine, `pcm_on` = 0 sends zeros while the strobe keeps running. Simulates one second of the 27 MHz clock (about 2.5 minutes) |
| `tb_papilio_audio_capture.v` | the capture buffer with the real window timing: reset values, CAP_LEN and CAP_THRESH, immediate and threshold triggers (signed compare, already above, never), source select mix/SID/YM2149/POKEY, 8, 16 and 32-bit read-out (including an odd pointer across the two RAM banks), PTR_RST, a full 4096-sample capture, PEAK (read clears), AVG, the CLIP flag |
| `tb_papilio_audio_wb.v` | the whole top module `papilio_audio_wb` over the Wishbone interface: ID and mixer registers, reserved areas read 0, the SID plays 440 Hz (pitch measured on the chip output), the YM2149 plays 488 Hz, the POKEY plays 444 Hz, the level meter register reads non-zero while a chip plays and 0 when muted, unity gain is twice half gain, SID boost, the PCM port carries the SID tone at the right pitch and swing, captures of the SID, YM2149, POKEY and mix over the bus (32-bit reads) show the right pitch, a muted mix captures zeros, the jack and PCM switches |

Tools: Icarus Verilog (`iverilog`, `vvp`) and GHDL. The runner looks on `PATH`, then in the OSS CAD Suite (`OSS_CAD_SUITE` or `C:/oss-cad-suite`), then in the winget GHDL folder. The SID, YM2149 and POKEY are VHDL: the runner converts them to Verilog in a temporary folder with the same GHDL options the Papilio build uses (`--std=08 --ieee=synopsys -frelaxed`), so the test also proves that the VHDL converts. Nothing converted is kept.

The converted SID leaves some filter registers without a reset value (they are zero in an FPGA but unknown in a simulator), so the runner gives every flip-flop without an initial value the value 0, as the FPGA does. The system test takes tens of minutes because the SID core is large and the tests wait for the SID DC tracker; the whole suite (run in parallel) takes about 40 minutes.

Exit code 0 = all passed, 1 = a test failed or a tool is missing, 2 = the system test was skipped because GHDL is missing (`--allow-skip` makes that 0).
