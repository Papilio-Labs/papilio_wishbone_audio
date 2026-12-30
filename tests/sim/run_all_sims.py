#!/usr/bin/env python3
"""
Run the papilio_wishbone_audio simulations with Icarus Verilog (iverilog / vvp).

  tb_papilio_audio_mixer    mixer (gain, SID boost, limiter) and sigma-delta DAC (plain Verilog)
  tb_papilio_audio_pcm      48 kHz PCM port: rate (48 000 per second), values, tone, pcm_on
  tb_papilio_audio_capture  capture buffer: triggers, source select, readout, PEAK, AVG
  tb_papilio_audio_wb       the canonical top: bus accesses, SID 6581, YM2149 and POKEY audio,
                            gain and boost, PCM port and capture over the bus

The tests run in parallel (the PCM rate test simulates one second of the 27 MHz clock).
The SID, YM2149 and POKEY cores are VHDL. They are converted to Verilog in a temporary
folder with GHDL, the same way the Papilio build does it, and the result is not kept.
If GHDL is not installed the system test is skipped (exit code 2 unless --allow-skip).

Tools are looked up on PATH, then in the OSS CAD Suite (OSS_CAD_SUITE or C:/oss-cad-suite),
then GHDL in the winget folder.

Usage:  python run_all_sims.py [--allow-skip] [--keep] [--only mixer|pcm|capture|system]
License: GPL-3.0
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent
GATEWARE = HERE.parent.parent / "gateware"

SID_FILES = ["sid_components.vhd", "sid_coeffs.vhd", "sid_filters.vhd", "sid_voice.vhd",
             "sid_6581.vhd", "wb_sid6581_simple.vhd"]
YM_FILES = ["wb_ym2149_simple.vhd"]
POKEY_FILES = ["wb_pokey_simple.vhd"]
CORE_VERILOG = ["papilio_audio_wb.v", "papilio_audio_mixer.v", "papilio_audio_dac.v",
                "papilio_audio_pcm.v", "papilio_audio_decim.v", "papilio_audio_capture.v"]


def find_tool(name):
    exe = name + (".exe" if os.name == "nt" else "")
    found = shutil.which(name)
    if found:
        return found
    suite = Path(os.environ.get("OSS_CAD_SUITE", "C:/oss-cad-suite"))
    for sub in ("bin", "lib"):
        cand = suite / sub / exe
        if cand.exists():
            return str(cand)
    if name == "ghdl":
        base = Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "WinGet" / "Packages"
        for cand in base.glob("ghdl.ghdl*/bin/ghdl.exe"):
            return str(cand)
    return None


def run(cmd, **kw):
    # The OSS CAD Suite tools need the suite's bin and lib folders on PATH to find their DLLs.
    env = dict(os.environ)
    suite = Path(os.environ.get("OSS_CAD_SUITE", "C:/oss-cad-suite"))
    extra = [str(suite / "bin"), str(suite / "lib")] if suite.exists() else []
    env["PATH"] = os.pathsep.join(extra + [env.get("PATH", "")])
    return subprocess.run(cmd, capture_output=True, text=True, env=env, **kw)


def vvp_test(iverilog, vvp, tmp, name, sources):
    """Compile and run one testbench. Returns (passed, output); the caller prints the output."""
    out = tmp / (name + ".vvp")
    r = run([iverilog, "-g2012", "-o", str(out), *map(str, sources)])
    if r.returncode != 0:
        return False, r.stdout + r.stderr
    try:
        r = run([vvp, str(out)], timeout=1800)
    except subprocess.TimeoutExpired:
        return False, f"FAIL {name}: simulation timed out after 1800 s"
    return r.returncode == 0 and f"PASS {name}" in r.stdout, r.stdout


def ghdl_to_verilog(ghdl, files, top, out):
    cmd = [ghdl, "--synth", "--std=08", "--ieee=synopsys", "-frelaxed", "--out=verilog",
           *[str(GATEWARE / f) for f in files], "-e", top]
    r = run(cmd)
    if r.returncode != 0:
        print(r.stderr)
        return False
    out.write_text(power_up_zero(r.stdout))
    return True


def power_up_zero(text):
    """Give every flip-flop without an initial value the value 0.

    FPGA flip-flops start at 0 after configuration, but a simulator starts them as X
    (a few SID filter registers have no reset in the VHDL, so X would spread to the output)."""
    blocks = text.split("endmodule")
    fixed = []
    for block in blocks:
        declared = re.findall(r"^\s*reg\s*(?:\[[^\]]*\]\s*)?(\\?[\w.$]+)\s*;", block, re.M)
        initialised = set(re.findall(r"^\s*initial\s+(\\?[\w.$]+)\s*=", block, re.M))
        extra = "".join(f"  initial {n} = 0;\n" for n in declared if n not in initialised)
        fixed.append(block + extra)
    return "endmodule".join(fixed)


def main():
    allow_skip = "--allow-skip" in sys.argv
    iverilog, vvp, ghdl = find_tool("iverilog"), find_tool("vvp"), find_tool("ghdl")
    if not iverilog or not vvp:
        print("iverilog/vvp not found (install the OSS CAD Suite or Icarus Verilog)")
        return 1
    results = {}
    tmp = Path(tempfile.mkdtemp(prefix="papilio_audio_sim_"))
    try:
        jobs = {}
        pool = ThreadPoolExecutor(max_workers=4)
        only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None

        def want(name):
            return only is None or name.startswith(only)
        if want("mixer"):
          jobs["mixer+dac"] = pool.submit(vvp_test, iverilog, vvp, tmp, "tb_papilio_audio_mixer", [
            HERE / "tb_papilio_audio_mixer.v", GATEWARE / "papilio_audio_mixer.v", GATEWARE / "papilio_audio_dac.v"])
        if want("pcm"):
          jobs["pcm"] = pool.submit(vvp_test, iverilog, vvp, tmp, "tb_papilio_audio_pcm", [
            HERE / "tb_papilio_audio_pcm.v", GATEWARE / "papilio_audio_pcm.v", GATEWARE / "papilio_audio_decim.v"])
        if want("capture"):
          jobs["capture"] = pool.submit(vvp_test, iverilog, vvp, tmp, "tb_papilio_audio_capture", [
            HERE / "tb_papilio_audio_capture.v", GATEWARE / "papilio_audio_capture.v",
            GATEWARE / "papilio_audio_pcm.v", GATEWARE / "papilio_audio_decim.v"])
        if not want("system"):
            pass
        elif not ghdl:
            print("SKIPPED tb_papilio_audio_wb: GHDL not found (winget install ghdl.ghdl.ucrt64.mcode)")
            results["system"] = None
        else:
            ok = (ghdl_to_verilog(ghdl, SID_FILES, "wb_sid6581_simple", tmp / "sid.v") and
                  ghdl_to_verilog(ghdl, YM_FILES, "wb_ym2149_simple", tmp / "ym.v") and
                  ghdl_to_verilog(ghdl, POKEY_FILES, "wb_pokey_simple", tmp / "pokey.v"))
            if ok:
                jobs["system"] = pool.submit(vvp_test, iverilog, vvp, tmp, "tb_papilio_audio_wb", [
                    HERE / "tb_papilio_audio_wb.v", HERE / "bufg_sim.v", *[GATEWARE / f for f in CORE_VERILOG],
                    tmp / "sid.v", tmp / "ym.v", tmp / "pokey.v"])
            else:
                results["system"] = False
        for name, job in jobs.items():
            ok, output = job.result()
            print(f"=== {name} ===")
            print(output)
            results[name] = ok
        pool.shutdown()
    finally:
        if "--keep" not in sys.argv:
            shutil.rmtree(tmp, ignore_errors=True)
    print("=" * 50)
    for k, v in results.items():
        print(f"{k:12s} {'PASS' if v else 'SKIPPED' if v is None else 'FAIL'}")
    if any(v is False for v in results.values()):
        return 1
    if any(v is None for v in results.values()) and not allow_skip:
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
