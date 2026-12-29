#!/usr/bin/env python3
"""
ECE447 2-Way Superscalar 32-bit RISC Processor — Regression Verification Runner
Owner: Member 3 (Branch: feat/m3-verification)

Workflow:
  1. Verifies the 48-vector FP bit-exact self-test (`golden_iss.py`).
  2. Assembles all directed tests (`programs/directed/test*.asm`), all mandatory
     benchmarks (`programs/prog1..prog4*.asm`), and seeded random tests
     (`scripts/gen_random.py`).
  3. Executes every test on `scripts/golden_iss.py`, checking architectural
     sanity invariants (including Program 4 x1/x2/x4 bit-identical DMEM).
  4. When RTL cores are implemented (or auto-detected beyond Wave 1 stubs),
     compiles `tb/tb_cpu_top.v` + `rtl/*.v` with `iverilog -g2005 -Wall -I rtl`
     and simulates every test across the selected policies, comparing ALL 32
     registers (R0..R31) and ALL DMEM[0..255] words bit-for-bit against the
     Golden ISS.

Usage:
    python3 scripts/run_regression.py --iss-only
    python3 scripts/run_regression.py --policies 0,1,2 --num-random 10
    python3 scripts/run_regression.py --include-scalar --policies 0,1
"""

from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from asm import AssemblerError, assemble_file  # noqa: E402
from gen_random import generate_program, write_reg_hex  # noqa: E402
from golden_iss import ISSError, run_iss_files, verify_fp_corner_cases  # noqa: E402

BUILD_DIR = REPO_ROOT / "build" / "regress"
PROGRAMS_DIR = REPO_ROOT / "programs"
DIRECTED_DIR = PROGRAMS_DIR / "directed"
RTL_DIR = REPO_ROOT / "rtl"
TB_TOP = REPO_ROOT / "tb" / "tb_cpu_top.v"


class TestCase:
    def __init__(
        self,
        name: str,
        asm_path: Path,
        reg_hex: Optional[Path] = None,
        dmem_hex: Optional[Path] = None,
    ) -> None:
        self.name = name
        self.asm_path = asm_path
        self.reg_hex = reg_hex
        self.dmem_hex = dmem_hex
        self.imem_hex: Optional[Path] = None
        self.iss_result: Optional[Dict[str, object]] = None


def is_rtl_stub(rtl_file: Path) -> bool:
    if not rtl_file.exists():
        return True
    text = rtl_file.read_text(encoding="utf-8", errors="ignore")
    return "STUB PLACEHOLDER" in text


def detect_implemented_policies() -> List[Tuple[int, int]]:
    """
    Auto-detect which (FETCH_WIDTH, POLICY) configurations have non-stub RTL.
    Returns list of (fetch_width, policy) tuples ready for RTL simulation.
    """
    required_common = [
        RTL_DIR / "imem.v",
        RTL_DIR / "dmem.v",
        RTL_DIR / "fetch_unit.v",
        RTL_DIR / "decoder.v",
        RTL_DIR / "branch_pred.v",
        RTL_DIR / "int_alu.v",
        RTL_DIR / "fp_alu.v",
        RTL_DIR / "lsu.v",
        RTL_DIR / "perf_counters.v",
    ]
    if any(is_rtl_stub(f) for f in required_common):
        return []

    ready: List[Tuple[int, int]] = []
    inorder_ready = not (
        is_rtl_stub(RTL_DIR / "inorder_core.v")
        or is_rtl_stub(RTL_DIR / "regfile_arch.v")
        or is_rtl_stub(RTL_DIR / "inorder_hazard_unit.v")
    )
    if inorder_ready:
        ready.append((1, 0))  # Scalar M1
        ready.append((2, 0))  # Policy A
        ready.append((2, 1))  # Policy B

    ooo_ready = not (
        is_rtl_stub(RTL_DIR / "ooo_core.v")
        or is_rtl_stub(RTL_DIR / "rename_unit.v")
        or is_rtl_stub(RTL_DIR / "prf.v")
        or is_rtl_stub(RTL_DIR / "rob.v")
        or is_rtl_stub(RTL_DIR / "issue_queue.v")
        or is_rtl_stub(RTL_DIR / "lsq.v")
    )
    if ooo_ready:
        ready.append((2, 2))  # Policy C

    return ready


def discover_tests(num_random: int, seed: int, name_filter: Optional[str]) -> List[TestCase]:
    tests: List[TestCase] = []

    def add_asm(asm_path: Path, prefix: str) -> None:
        stem = asm_path.stem
        reg_p = asm_path.with_name(f"{stem}.reg.hex")
        dmem_p = asm_path.with_name(f"{stem}.dmem.hex")
        tc = TestCase(
            name=f"{prefix}/{stem}",
            asm_path=asm_path,
            reg_hex=reg_p if reg_p.exists() else None,
            dmem_hex=dmem_p if dmem_p.exists() else None,
        )
        if name_filter is None or name_filter.lower() in tc.name.lower():
            tests.append(tc)

    # 1. Directed hazard tests
    if DIRECTED_DIR.exists():
        for p in sorted(DIRECTED_DIR.glob("test*.asm")):
            add_asm(p, "directed")

    # 2. Mandatory course benchmark programs
    for p in sorted(PROGRAMS_DIR.glob("prog*.asm")):
        add_asm(p, "benchmarks")

    # 3. Seeded random programs (written into build/regress/random/)
    rand_dir = BUILD_DIR / "random"
    rand_dir.mkdir(parents=True, exist_ok=True)
    for i in range(num_random):
        s = seed + i
        name = f"random/rand_seed{s}"
        if name_filter is not None and name_filter.lower() not in name.lower():
            continue
        asm_text, regs_init = generate_program(seed=s, length=60)
        asm_p = rand_dir / f"rand_seed{s}.asm"
        reg_p = rand_dir / f"rand_seed{s}.reg.hex"
        asm_p.write_text(asm_text, encoding="utf-8")
        write_reg_hex(reg_p, regs_init)
        tests.append(TestCase(name=name, asm_path=asm_p, reg_hex=reg_p, dmem_hex=None))

    return tests


def check_iss_invariants(tests_by_name: Dict[str, TestCase]) -> List[str]:
    """Verify architectural invariants on mandatory & directed Golden ISS outputs."""
    errors: List[str] = []

    def check_reg(tname: str, reg_idx: int, expected: int, desc: str) -> None:
        tc = tests_by_name.get(tname)
        if tc is None or tc.iss_result is None:
            return
        regs: List[int] = tc.iss_result["regs"]  # type: ignore[assignment]
        got = regs[reg_idx]
        if got != expected:
            errors.append(
                f"{tname} ({desc}): R{reg_idx} got 0x{got:08X}, expected 0x{expected:08X}"
            )

    # Program 1: exact 12 instructions, clean FP & integer results, R0 writable
    p1 = tests_by_name.get("benchmarks/prog1_dep_12inst")
    if p1 and p1.iss_result:
        if p1.iss_result["inst_count"] != 12:
            errors.append(f"prog1 inst_count={p1.iss_result['inst_count']}, expected 12")
        check_reg("benchmarks/prog1_dep_12inst", 5, 0x40A00000, "R5 = 3.0f + 2.0f = 5.0f")
        check_reg("benchmarks/prog1_dep_12inst", 10, 0x40C00000, "R10 = 5.0f + 1.0f = 6.0f")
        check_reg("benchmarks/prog1_dep_12inst", 12, 0x41F00000, "R12 = 6.0f * 5.0f = 30.0f")
        check_reg("benchmarks/prog1_dep_12inst", 0, 0x7F00001D, "R0 writable in prog1")
        check_reg("benchmarks/prog1_dep_12inst", 20, 0x40400007, "R20 = R14 + 8 - 1")

    # Program 2: exact 8 instructions, WAR on R0 and WAW on R7
    p2 = tests_by_name.get("benchmarks/prog2_rename_8inst")
    if p2 and p2.iss_result:
        if p2.iss_result["inst_count"] != 8:
            errors.append(f"prog2 inst_count={p2.iss_result['inst_count']}, expected 8")
        check_reg("benchmarks/prog2_rename_8inst", 0, 86, "R0 final = 20 + 66")
        check_reg("benchmarks/prog2_rename_8inst", 5, 13, "R5 = 10 + 3")
        check_reg("benchmarks/prog2_rename_8inst", 7, 50, "R7 final = 25 * 2 (WAW)")
        check_reg("benchmarks/prog2_rename_8inst", 8, 114, "R8 = old_R0(100) + old_R7(14) (WAR)")
        check_reg("benchmarks/prog2_rename_8inst", 6, 97, "R6 = 47 + 50")

    # Program 3: Bubble-sort single pass moves max element (99) to DMEM[15]
    p3 = tests_by_name.get("benchmarks/prog3_bubblesort")
    if p3 and p3.iss_result:
        dmem3: List[int] = p3.iss_result["dmem"]  # type: ignore[assignment]
        if dmem3[15] != 99:
            errors.append(f"prog3_bubblesort: DMEM[15] got {dmem3[15]}, expected 99 (max bubbled to end)")
        check_reg("benchmarks/prog3_bubblesort", 6, 15, "R6 completed 15 comparisons")

    # Program 4: x1, x2, x4 MUST produce bit-identical DMEM
    p4_1 = tests_by_name.get("benchmarks/prog4_array_x1")
    p4_2 = tests_by_name.get("benchmarks/prog4_array_x2")
    p4_4 = tests_by_name.get("benchmarks/prog4_array_x4")
    if p4_1 and p4_2 and p4_4 and p4_1.iss_result and p4_2.iss_result and p4_4.iss_result:
        d1 = p4_1.iss_result["dmem"]
        d2 = p4_2.iss_result["dmem"]
        d4 = p4_4.iss_result["dmem"]
        if d1 != d2:
            errors.append("prog4_array_x1 vs prog4_array_x2 DMEM mismatch!")
        if d1 != d4:
            errors.append("prog4_array_x1 vs prog4_array_x4 DMEM mismatch!")

    # Key directed invariants
    check_reg("directed/test02_r0_writable_war", 0, 126, "R0 loaded from DMEM")
    check_reg("directed/test02_r0_writable_war", 8, 127, "Load-use on R0")
    check_reg("directed/test04_waw_war_scoreboard", 5, 105, "WAW on R5 after FMUL")
    check_reg("directed/test04_waw_war_scoreboard", 9, 0x41600000, "R9 = 14.0f (WAR preserved)")
    check_reg("directed/test04_waw_war_scoreboard", 12, 304, "R12 = 105 + 199")
    check_reg("directed/test05_load_store_fwd", 15, 888, "Store-to-load fwd chain")
    check_reg("directed/test06_fp_edge_cases", 25, 0x407FFFFE, "RTZ FMUL truncation")
    check_reg("directed/test06_fp_edge_cases", 0, 0x40E00000, "FP write to R0 (7.0f)")
    check_reg("directed/test07_branches_signed", 20, 0x000003FF, "All 10 branch checks passed")
    check_reg("directed/test08_branch_mispredict", 10, 0x000000AA, "Speculative store squashed")
    check_reg("directed/test09_nested_loop", 5, 48, "Nested loop sum == 48")
    check_reg("directed/test09_nested_loop", 6, 10, "Nested loop (i<=j) count == 10")
    check_reg("directed/test09_nested_loop", 7, 6, "Nested loop (i>j) count == 6")
    check_reg("directed/test10_halt_drain", 0, 99, "R0 updated before HALT")
    check_reg("directed/test10_halt_drain", 7, 0x422E0000, "FMUL drained before HALT")

    return errors


def compile_tb(
    fetch_width: int,
    policy: int,
    num_int_alu: int = 2,
    fp_latency: int = 3,
    iq_size: int = 16,
    rob_size: int = 32,
    num_pregs: int = 64,
    bp_mode: int = 1,
    reg_init_hex: Optional[Path] = None,
    max_cycles: int = 20000,
    vvp_cache: Optional[Dict[str, Path]] = None,
) -> Path:
    """Compile tb/tb_cpu_top.v + rtl/*.v using iverilog -g2005 -Wall -I rtl."""
    reg_str = reg_init_hex.as_posix() if reg_init_hex is not None else ""
    key_raw = (
        f"fw{fetch_width}_p{policy}_alu{num_int_alu}_fp{fp_latency}"
        f"_iq{iq_size}_rob{rob_size}_pr{num_pregs}_bp{bp_mode}_mc{max_cycles}_r{reg_str}"
    )
    key_hash = hashlib.md5(key_raw.encode("utf-8")).hexdigest()[:10]
    vvp_path = BUILD_DIR / f"sim_fw{fetch_width}_p{policy}_{key_hash}.vvp"

    if vvp_cache is not None and key_raw in vvp_cache and vvp_cache[key_raw].exists():
        return vvp_cache[key_raw]

    rtl_srcs = sorted(str(p) for p in RTL_DIR.glob("*.v"))
    cmd = [
        "iverilog",
        "-g2005",
        "-Wall",
        "-I",
        str(RTL_DIR),
        f"-Ptb_cpu_top.FETCH_WIDTH={fetch_width}",
        f"-Ptb_cpu_top.POLICY={policy}",
        f"-Ptb_cpu_top.NUM_INT_ALU={num_int_alu}",
        f"-Ptb_cpu_top.FP_LATENCY={fp_latency}",
        f"-Ptb_cpu_top.IQ_SIZE={iq_size}",
        f"-Ptb_cpu_top.ROB_SIZE={rob_size}",
        f"-Ptb_cpu_top.NUM_PREGS={num_pregs}",
        f"-Ptb_cpu_top.BP_MODE={bp_mode}",
        f"-Ptb_cpu_top.MAX_CYCLES={max_cycles}",
    ]
    if reg_str:
        cmd.append(f'-Ptb_cpu_top.REG_INIT_HEX="{reg_str}"')
    cmd += ["-o", str(vvp_path), str(TB_TOP)] + rtl_srcs

    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True)
    if proc.returncode != 0:
        raise RuntimeError(
            f"iverilog failed (rc={proc.returncode}):\nSTDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    if proc.stderr.strip():
        print(f"[IVERILOG WARNING]\n{proc.stderr.strip()}", file=sys.stderr)

    if vvp_cache is not None:
        vvp_cache[key_raw] = vvp_path
    return vvp_path


def parse_tb_dump(dump_path: Path) -> Dict[str, object]:
    """Parse KEY=VALUE dump produced by tb_cpu_top.v +DUMP_OUT."""
    regs = [0] * 32
    dmem = [0] * 256
    perf: Dict[str, int] = {}
    halted = 0

    for raw in dump_path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        k = k.strip()
        v = v.strip()
        if k == "HALTED":
            halted = int(v, 0)
        elif k.startswith("R") and k[1:].isdigit():
            idx = int(k[1:])
            if 0 <= idx < 32:
                regs[idx] = int(v, 16)
        elif k.startswith("DMEM[") and k.endswith("]"):
            idx = int(k[5:-1])
            if 0 <= idx < len(dmem):
                dmem[idx] = int(v, 16)
        else:
            try:
                perf[k] = int(v, 0)
            except ValueError:
                pass

    return {"halted": halted, "regs": regs, "dmem": dmem, "perf": perf}


def run_rtl_test(
    tc: TestCase,
    fetch_width: int,
    policy: int,
    vvp_cache: Dict[str, Path],
    num_int_alu: int = 2,
    fp_latency: int = 3,
    iq_size: int = 16,
    rob_size: int = 32,
    bp_mode: int = 1,
    max_cycles: int = 20000,
    dump_vcd: bool = False,
) -> Tuple[bool, str, Dict[str, int]]:
    assert tc.imem_hex is not None and tc.iss_result is not None
    vvp_path = compile_tb(
        fetch_width=fetch_width,
        policy=policy,
        num_int_alu=num_int_alu,
        fp_latency=fp_latency,
        iq_size=iq_size,
        rob_size=rob_size,
        bp_mode=bp_mode,
        reg_init_hex=tc.reg_hex,
        max_cycles=max_cycles,
        vvp_cache=vvp_cache,
    )
    safe_name = tc.name.replace("/", "_")
    dump_path = BUILD_DIR / f"dump_{safe_name}_fw{fetch_width}_p{policy}.txt"
    if dump_path.exists():
        dump_path.unlink()

    cmd = [
        "vvp",
        str(vvp_path),
        f"+IMEM_HEX={tc.imem_hex.as_posix()}",
        f"+DUMP_OUT={dump_path.as_posix()}",
    ]
    if tc.dmem_hex is not None:
        cmd.append(f"+DMEM_HEX={tc.dmem_hex.as_posix()}")
    if dump_vcd:
        vcd_path = BUILD_DIR / f"wave_{safe_name}_fw{fetch_width}_p{policy}.vcd"
        cmd.append(f"+VCD={vcd_path.as_posix()}")

    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True)
    if proc.returncode != 0 or not dump_path.exists():
        return (
            False,
            f"vvp failed (rc={proc.returncode}): {proc.stdout.strip()} {proc.stderr.strip()}",
            {},
        )

    rtl = parse_tb_dump(dump_path)
    if rtl["halted"] != 1:
        return False, f"RTL did not halt cleanly: {proc.stdout.strip()}", rtl["perf"]  # type: ignore[return-value]

    iss_regs: List[int] = tc.iss_result["regs"]  # type: ignore[assignment]
    iss_dmem: List[int] = tc.iss_result["dmem"]  # type: ignore[assignment]
    rtl_regs: List[int] = rtl["regs"]  # type: ignore[assignment]
    rtl_dmem: List[int] = rtl["dmem"]  # type: ignore[assignment]

    mismatches: List[str] = []
    for i in range(32):
        if rtl_regs[i] != iss_regs[i]:
            mismatches.append(f"R{i}: RTL=0x{rtl_regs[i]:08X} != ISS=0x{iss_regs[i]:08X}")
    for i in range(min(len(rtl_dmem), len(iss_dmem))):
        if rtl_dmem[i] != iss_dmem[i]:
            mismatches.append(f"DMEM[{i}]: RTL=0x{rtl_dmem[i]:08X} != ISS=0x{iss_dmem[i]:08X}")

    if mismatches:
        preview = "; ".join(mismatches[:6])
        if len(mismatches) > 6:
            preview += f" (+{len(mismatches) - 6} more)"
        return False, preview, rtl["perf"]  # type: ignore[return-value]

    return True, "OK", rtl["perf"]  # type: ignore[return-value]


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ECE447 Golden ISS & RTL Bit-Exact Regression Runner"
    )
    parser.add_argument(
        "--iss-only",
        action="store_true",
        help="Run assembler + Golden ISS + FP self-test only (Wave 1 CI mode)",
    )
    parser.add_argument(
        "--policies",
        type=str,
        default="0,1,2",
        help="Comma-separated POLICY values to test when RTL is active (default: 0,1,2)",
    )
    parser.add_argument(
        "--include-scalar",
        action="store_true",
        help="Also simulate scalar baseline (FETCH_WIDTH=1, POLICY=0)",
    )
    parser.add_argument(
        "--num-random",
        type=int,
        default=5,
        help="Number of seeded random programs to generate and verify (default: 5)",
    )
    parser.add_argument("--seed", type=int, default=447, help="Base PRNG seed for random tests")
    parser.add_argument("--filter", type=str, default=None, help="Only run tests matching substring")
    parser.add_argument("--vcd", action="store_true", help="Emit .vcd waveforms into build/regress/")
    parser.add_argument(
        "--force-rtl",
        action="store_true",
        help="Force RTL simulation even if stub auto-detect reports stubs",
    )
    args = parser.parse_args(argv)

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    hex_dir = BUILD_DIR / "hex"
    hex_dir.mkdir(parents=True, exist_ok=True)

    # -------------------------------------------------------------------------
    # Stage 1: FP Bit-Exact Self-Test (48 vectors vs Member 2's rtl/fp_alu.v)
    # -------------------------------------------------------------------------
    fp_pass, fp_total = verify_fp_corner_cases()
    print(f"[STAGE 1] FP Bit-Exact Self-Test: {fp_pass}/{fp_total} PASS")
    if fp_pass != fp_total:
        return 1

    # -------------------------------------------------------------------------
    # Stage 2: Assemble & Execute All Tests on Golden ISS
    # -------------------------------------------------------------------------
    tests = discover_tests(args.num_random, args.seed, args.filter)
    if not tests:
        print("[REGRESS ERROR] No test programs found!", file=sys.stderr)
        return 1

    iss_failures = 0
    tests_by_name: Dict[str, TestCase] = {}
    print(f"[STAGE 2] Assembling & running {len(tests)} programs on Golden ISS...")

    for tc in tests:
        safe_name = tc.name.replace("/", "_")
        imem_hex = hex_dir / f"{safe_name}.hex"
        try:
            words, _labels, _listing = assemble_file(tc.asm_path, imem_hex)
            tc.imem_hex = imem_hex
            tc.iss_result = run_iss_files(
                imem_hex=imem_hex,
                reg_init_hex=tc.reg_hex,
                dmem_init_hex=tc.dmem_hex,
            )
            tests_by_name[tc.name] = tc
            print(
                f"  [ISS PASS] {tc.name:<36s} ({len(words):3d} words, "
                f"{tc.iss_result['inst_count']:4d} dyn insts)"
            )
        except (OSError, AssemblerError, ISSError, ValueError) as exc:
            iss_failures += 1
            print(f"  [ISS FAIL] {tc.name:<36s} -> {exc}", file=sys.stderr)

    inv_errors = check_iss_invariants(tests_by_name)
    for err in inv_errors:
        iss_failures += 1
        print(f"  [INVARIANT FAIL] {err}", file=sys.stderr)

    if iss_failures > 0:
        print(f"[REGRESS FAIL] {iss_failures} ISS/assembler failure(s).", file=sys.stderr)
        return 1
    print(f"[STAGE 2] All {len(tests)} programs assembled & passed Golden ISS + invariants.")

    # -------------------------------------------------------------------------
    # Stage 3: RTL Simulation vs Golden ISS (or Wave 1 auto-detect / --iss-only)
    # -------------------------------------------------------------------------
    has_iverilog = shutil.which("iverilog") is not None and shutil.which("vvp") is not None

    if args.iss_only:
        print("[STAGE 3] --iss-only specified — skipping RTL simulation.")
        print("[REGRESS PASS] 100% PASS (ISS-only mode).")
        return 0

    if not has_iverilog:
        print("[STAGE 3] iverilog/vvp not found on PATH — skipping RTL simulation.")
        print("[REGRESS PASS] 100% PASS (ISS verified; install iverilog for RTL co-sim).")
        return 0

    req_policies = [int(p.strip()) for p in args.policies.split(",") if p.strip() != ""]
    requested_configs: List[Tuple[int, int]] = []
    if args.include_scalar:
        requested_configs.append((1, 0))
    for p in req_policies:
        requested_configs.append((2, p))

    if args.force_rtl:
        active_configs = requested_configs
    else:
        detected = set(detect_implemented_policies())
        # Auto-include scalar M1 if Policy A is ready and not explicitly excluded
        if (1, 0) in detected and (1, 0) not in requested_configs and 0 in req_policies:
            requested_configs.insert(0, (1, 0))
        active_configs = [cfg for cfg in requested_configs if cfg in detected]

    if not active_configs:
        print(
            "[STAGE 3] Auto-detected Wave 1 stub RTL cores — compile-checking tb/tb_cpu_top.v only..."
        )
        try:
            compile_tb(fetch_width=2, policy=2)
            compile_tb(fetch_width=2, policy=0)
            print("  [TB COMPILE PASS] tb/tb_cpu_top.v compiled cleanly for Policy A & Policy C.")
        except RuntimeError as exc:
            print(f"  [TB COMPILE FAIL] {exc}", file=sys.stderr)
            return 1
        print("[REGRESS PASS] 100% PASS (Wave 1 ISS + TB compile verified).")
        return 0

    # Run bit-exact RTL vs Golden ISS comparison across all active configs!
    vvp_cache: Dict[str, Path] = {}
    rtl_failures = 0
    total_runs = 0

    for fw, pol in active_configs:
        label = "Scalar-M1" if fw == 1 else f"2Way-Policy{['A', 'B', 'C'][pol]}"
        print(f"[STAGE 3] Running RTL vs Golden ISS for {label} (FETCH_WIDTH={fw}, POLICY={pol})...")
        for tc in tests:
            total_runs += 1
            ok, msg, perf = run_rtl_test(
                tc=tc,
                fetch_width=fw,
                policy=pol,
                vvp_cache=vvp_cache,
                dump_vcd=args.vcd,
            )
            if ok:
                cyc = perf.get("TOTAL_CYCLES", 0)
                cmt = perf.get("COMMITTED_INSTS", 0)
                ipc = (cmt / cyc) if cyc > 0 else 0.0
                print(
                    f"  [RTL PASS] {label:<12s} | {tc.name:<34s} | "
                    f"cycles={cyc:5d} insts={cmt:5d} IPC={ipc:.3f}"
                )
            else:
                rtl_failures += 1
                print(f"  [RTL FAIL] {label:<12s} | {tc.name:<34s} | {msg}", file=sys.stderr)

    if rtl_failures > 0:
        print(
            f"[REGRESS FAIL] {rtl_failures}/{total_runs} RTL simulation(s) failed!",
            file=sys.stderr,
        )
        return 1

    print(f"[REGRESS PASS] All {total_runs}/{total_runs} RTL vs Golden ISS checks matched bit-for-bit!")
    return 0


if __name__ == "__main__":
    sys.exit(main())
