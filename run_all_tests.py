#!/usr/bin/env python3
"""
Top-level test runner for papilio_wishbone_audio.

Runs all simulation tests (needs Icarus Verilog and GHDL, see tests/sim/README.md).
The hardware test is in tests/hw/ (see tests/hw/README.md), it needs the board.

Usage:
    python run_all_tests.py           # run all tests
    python run_all_tests.py --sim-only

Author: Papilio Labs
License: GPL-3.0
"""

import sys
import subprocess
from pathlib import Path

lib_root  = Path(__file__).parent
sim_runner = lib_root / "tests" / "sim" / "run_all_sims.py"

def run_sim_tests():
    print("=" * 60)
    print("Running Simulation Tests")
    print("=" * 60)
    result = subprocess.run(
        [sys.executable, str(sim_runner)],
        cwd=str(lib_root / "tests" / "sim")
    )
    return result.returncode


if __name__ == "__main__":
    args = sys.argv[1:]
    exit_code = 0

    sim_only = "--sim-only" in args
    hw_only  = "--hw-only"  in args

    if not hw_only:
        exit_code |= run_sim_tests()

    if hw_only:
        print("The hardware test needs the board: load tests/hw/fpga into the FPGA, then run")
        print("'pio run -e esp32 -t upload' in tests/hw and read RESULT: PASS in the serial monitor.")
        print("See tests/hw/README.md.")

    sys.exit(exit_code)
