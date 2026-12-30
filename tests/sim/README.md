# Simulation tests

```
python run_all_sims.py            # from tests/sim, or: python run_all_tests.py --sim-only from the library root
```

| Test | What it checks |
|------|----------------|
| `tb_papilio_audio_mixer.v` | the mixer (volume, master, per-chip enable, mute, limiter) against the formula, and the sigma-delta DAC (output density for four input levels) |
| `tb_papilio_audio_wb.v` | the whole top module `papilio_audio_wb` over the Wishbone interface: ID and mixer registers, reserved areas read 0, the SID plays 440 Hz (pitch measured on the chip output), the YM2149 plays 488 Hz, the POKEY plays 444 Hz, the level meter register reads non-zero while a chip plays and 0 when muted |

Tools: Icarus Verilog (`iverilog`, `vvp`) and GHDL. The runner looks on `PATH`, then in the OSS CAD Suite (`OSS_CAD_SUITE` or `C:/oss-cad-suite`), then in the winget GHDL folder. The SID, YM2149 and POKEY are VHDL: the runner converts them to Verilog in a temporary folder with the same GHDL options the Papilio build uses (`--std=08 --ieee=synopsys -frelaxed`), so the test also proves that the VHDL converts. Nothing converted is kept.

The converted SID leaves some filter registers without a reset value (they are zero in an FPGA but unknown in a simulator), so the runner gives every flip-flop without an initial value the value 0, as the FPGA does. The system test takes about two minutes because the SID core is large.

Exit code 0 = all passed, 1 = a test failed or a tool is missing, 2 = the system test was skipped because GHDL is missing (`--allow-skip` makes that 0).
