#!/usr/bin/env python3
"""
ECE447 2-Way Superscalar 32-bit RISC Processor — Bit-Exact Golden ISS
Owner: Member 3 (Branch: feat/m3-verification)

Architectural reference simulator executing assembled `$readmemh` `.hex`
programs starting at PC = 0 until `HALT` (or `--max-insts` timeout).

Key Contracts:
  - 32 unified writable 32-bit registers R0..R31 (R0 IS WRITABLE!).
  - Separate Harvard IMEM & DMEM (default 1024 x 32-bit words, word-aligned).
  - Optional `--reg-init` and `--dmem-init` matching RTL `REG_INIT_HEX` / `DMEM_INIT_HEX`.
  - Simplified IEEE-754 Binary32 FP model (normal + signed zero, flush subnormals
    to signed zero, round-toward-zero truncation, overflow clamp to max finite
    `{sign, 8'hFE, 23'h7FFFFF}`) matching Member 2's `rtl/fp_alu.v` BIT-FOR-BIT!

Usage:
    python3 scripts/golden_iss.py prog.hex [--reg-init r.hex] [--dmem-init d.hex]
                                  [--max-insts 100000] [--json] [--output out.json]
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# Ensure sibling imports work when invoked as `python3 scripts/golden_iss.py`
SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from asm import (  # noqa: E402
    OP_ADDI,
    OP_ALU_R,
    OP_ANDI,
    OP_BEQ,
    OP_BGEZ,
    OP_BLE,
    OP_BLT,
    OP_BNE,
    OP_FP_R,
    OP_HALT,
    OP_JMP,
    OP_LOAD,
    OP_MULI,
    OP_NOP,
    OP_ORI,
    OP_STORE,
    disassemble_word,
)

MASK32 = 0xFFFFFFFF


class ISSError(RuntimeError):
    """Raised on illegal instruction or max-instruction timeout."""


def u32(val: int) -> int:
    return val & MASK32


def s32(val: int) -> int:
    val &= MASK32
    return val - 0x100000000 if (val & 0x80000000) else val


def sext16(imm16: int) -> int:
    imm16 &= 0xFFFF
    return imm16 - 0x10000 if (imm16 & 0x8000) else imm16


# -----------------------------------------------------------------------------
# Simplified IEEE-754 Binary32 FP Model (BIT-EXACT match to rtl/fp_alu.v)
# -----------------------------------------------------------------------------
def fp_zero(sign: int) -> int:
    return (sign & 1) << 31


def fp_max_finite(sign: int) -> int:
    return ((sign & 1) << 31) | (0xFE << 23) | 0x7FFFFF


def fp32_add_sub(a: int, b: int, is_sub: bool) -> int:
    a &= MASK32
    b &= MASK32

    sa = (a >> 31) & 1
    ea = (a >> 23) & 0xFF
    fa = a & 0x7FFFFF

    sb = (b >> 31) & 1
    eb = (b >> 23) & 0xFF
    fb = b & 0x7FFFFF

    a_zero = ea == 0
    b_zero = eb == 0
    ma = 0 if a_zero else ((1 << 23) | fa)
    mb = 0 if b_zero else ((1 << 23) | fb)

    sb_eff = (sb ^ 1) if is_sub else sb

    if a_zero and b_zero:
        # Only (-0) + (-0) or (-0) - (+0) produces -0; all other zero-zero
        # combinations (including (-0) - (-0)) return +0.
        return fp_zero(sa & sb_eff)
    if a_zero:
        return fp_max_finite(sb_eff) if eb == 0xFF else ((sb_eff << 31) | (eb << 23) | fb)
    if b_zero:
        return fp_max_finite(sa) if ea == 0xFF else ((sa << 31) | (ea << 23) | fa)

    if ((ea << 23) | fa) >= ((eb << 23) | fb):
        big_s, big_e, big_m = sa, ea, ma
        small_s, small_e, small_m = sb_eff, eb, mb
    else:
        big_s, big_e, big_m = sb_eff, eb, mb
        small_s, small_e, small_m = sa, ea, ma

    exp_diff = big_e - small_e
    small_aligned = 0 if exp_diff >= 25 else (small_m >> exp_diff)

    if big_s == small_s:
        sum_m = big_m + small_aligned
        if (sum_m >> 24) & 1:
            res_frac = (sum_m >> 1) & 0x7FFFFF
            res_e = big_e + 1
        else:
            res_frac = sum_m & 0x7FFFFF
            res_e = big_e

        if res_e <= 0:
            return fp_zero(big_s)
        if res_e >= 255:
            return fp_max_finite(big_s)
        return (big_s << 31) | ((res_e & 0xFF) << 23) | res_frac

    # Opposite signs -> subtract magnitudes
    diff_m = big_m - small_aligned
    if diff_m == 0:
        # Exact cancellation always returns +0
        return 0x00000000

    lzc = 24 - diff_m.bit_length()
    norm_m = (diff_m << lzc) & 0xFFFFFF
    res_e = big_e - lzc

    if res_e <= 0:
        return fp_zero(big_s)
    if res_e >= 255:
        return fp_max_finite(big_s)
    return (big_s << 31) | ((res_e & 0xFF) << 23) | (norm_m & 0x7FFFFF)


def fp32_mul(a: int, b: int) -> int:
    a &= MASK32
    b &= MASK32

    sa = (a >> 31) & 1
    ea = (a >> 23) & 0xFF
    fa = a & 0x7FFFFF

    sb = (b >> 31) & 1
    eb = (b >> 23) & 0xFF
    fb = b & 0x7FFFFF

    res_sign = sa ^ sb
    a_zero = ea == 0
    b_zero = eb == 0
    if a_zero or b_zero:
        return fp_zero(res_sign)

    ma = (1 << 23) | fa
    mb = (1 << 23) | fb
    prod = ma * mb
    exp_sum = ea + eb - 127

    if (prod >> 47) & 1:
        res_frac = (prod >> 24) & 0x7FFFFF
        res_e = exp_sum + 1
    else:
        res_frac = (prod >> 23) & 0x7FFFFF
        res_e = exp_sum

    if res_e <= 0:
        return fp_zero(res_sign)
    if res_e >= 255:
        return fp_max_finite(res_sign)
    return (res_sign << 31) | ((res_e & 0xFF) << 23) | res_frac


def fp32_add(a: int, b: int) -> int:
    return fp32_add_sub(a, b, is_sub=False)


def fp32_sub(a: int, b: int) -> int:
    return fp32_add_sub(a, b, is_sub=True)


# -----------------------------------------------------------------------------
# Verilog `$readmemh`-Compatible Hex Loader
# -----------------------------------------------------------------------------
def load_hex_mem(path: Path, depth: int, default_val: int = 0) -> List[int]:
    """Load a `$readmemh`-compatible file into a fixed-depth 32-bit word array."""
    mem = [default_val & MASK32] * depth
    raw = Path(path).read_text(encoding="utf-8")
    # Strip C-style block comments and line comments
    raw = re.sub(r"/\*.*?\*/", " ", raw, flags=re.DOTALL)
    raw = re.sub(r"//.*", "", raw)
    raw = re.sub(r"#.*", "", raw)

    addr = 0
    for tok in raw.split():
        if tok.startswith("@"):
            addr = int(tok[1:].replace("_", ""), 16)
            continue
        val = int(tok.replace("_", ""), 16) & MASK32
        if 0 <= addr < depth:
            mem[addr] = val
        addr += 1
    return mem


# -----------------------------------------------------------------------------
# Architectural Reference Simulator
# -----------------------------------------------------------------------------
def run_iss(
    imem: List[int],
    regs_init: Optional[List[int]] = None,
    dmem_init: Optional[List[int]] = None,
    dmem_depth: int = 1024,
    max_insts: int = 100000,
    trace: bool = False,
) -> Dict[str, object]:
    """
    Execute program in `imem` starting at PC = 0 until HALT.

    Returns dict with:
        halted:     bool
        pc:         final PC (byte address of HALT)
        inst_count: number of dynamic instructions executed prior to HALT
        regs:       list of 32 uint32 register values (R0..R31)
        dmem:       full DMEM word array
        dmem_nz:    dict of {word_index_str: hex_value} for non-zero DMEM words
        trace_log:  optional list of per-instruction trace strings
    """
    regs = [0] * 32
    if regs_init is not None:
        for i in range(min(32, len(regs_init))):
            regs[i] = regs_init[i] & MASK32

    dmem = [0] * dmem_depth
    if dmem_init is not None:
        for i in range(min(dmem_depth, len(dmem_init))):
            dmem[i] = dmem_init[i] & MASK32

    imem_depth = len(imem)
    pc = 0
    inst_count = 0
    halted = False
    trace_log: List[str] = []

    while inst_count < max_insts:
        word_idx = (pc >> 2) & 0x3FFFFFFF
        inst = imem[word_idx] if word_idx < imem_depth else 0x00000000

        op = (inst >> 26) & 0x3F
        rd = (inst >> 21) & 0x1F
        rs1 = (inst >> 16) & 0x1F
        rs2_r = (inst >> 11) & 0x1F
        rs2_i = (inst >> 21) & 0x1F
        shamt = (inst >> 6) & 0x1F
        funct = inst & 0x3F
        imm16 = inst & 0xFFFF
        sext = sext16(imm16)
        target26 = inst & 0x03FFFFFF

        if trace:
            trace_log.append(
                f"#{inst_count:05d} PC=0x{pc:04X} [{inst:08X}] {disassemble_word(inst, pc)}"
            )

        if op == OP_HALT:
            halted = True
            break

        next_pc = u32(pc + 4)

        if op == OP_NOP:
            pass

        elif op == OP_ALU_R:
            a = regs[rs1]
            b = regs[rs2_r]
            if funct == 0x00:    # ADD
                res = u32(a + b)
            elif funct == 0x01:  # SUB
                res = u32(a - b)
            elif funct == 0x02:  # AND
                res = a & b
            elif funct == 0x03:  # OR
                res = a | b
            elif funct == 0x04:  # XOR
                res = a ^ b
            elif funct == 0x05:  # SLL
                res = u32(a << shamt)
            elif funct == 0x06:  # SRL
                res = a >> shamt
            elif funct == 0x07:  # SRA
                res = u32(s32(a) >> shamt)
            elif funct == 0x08:  # SLLV
                res = u32(a << (b & 0x1F))
            elif funct == 0x09:  # SRLV
                res = a >> (b & 0x1F)
            elif funct == 0x0A:  # MUL (low 32 bits)
                res = u32(a * b)
            else:
                raise ISSError(f"Illegal ALU_R funct 0x{funct:02X} at PC=0x{pc:08X}")
            regs[rd] = res  # R0 IS WRITABLE!

        elif op == OP_FP_R:
            a = regs[rs1]
            b = regs[rs2_r]
            if funct == 0x00:    # FADD
                res = fp32_add(a, b)
            elif funct == 0x01:  # FSUB
                res = fp32_sub(a, b)
            elif funct == 0x02:  # FMUL
                res = fp32_mul(a, b)
            else:
                raise ISSError(f"Illegal FP_R funct 0x{funct:02X} at PC=0x{pc:08X}")
            regs[rd] = res  # R0 IS WRITABLE!

        elif op == OP_ADDI:
            regs[rd] = u32(regs[rs1] + sext)

        elif op == OP_MULI:
            regs[rd] = u32(regs[rs1] * sext)

        elif op == OP_ANDI:
            regs[rd] = regs[rs1] & imm16

        elif op == OP_ORI:
            regs[rd] = regs[rs1] | imm16

        elif op == OP_LOAD:
            eff_addr = u32(regs[rs1] + sext)
            didx = eff_addr >> 2
            regs[rd] = dmem[didx] if didx < dmem_depth else 0

        elif op == OP_STORE:
            eff_addr = u32(regs[rs1] + sext)
            didx = eff_addr >> 2
            if didx < dmem_depth:
                dmem[didx] = regs[rs2_i]

        elif op == OP_BEQ:
            if regs[rs1] == regs[rs2_i]:
                next_pc = u32(pc + 4 + (sext << 2))

        elif op == OP_BNE:
            if regs[rs1] != regs[rs2_i]:
                next_pc = u32(pc + 4 + (sext << 2))

        elif op == OP_BLT:
            if s32(regs[rs1]) < s32(regs[rs2_i]):
                next_pc = u32(pc + 4 + (sext << 2))

        elif op == OP_BLE:
            if s32(regs[rs1]) <= s32(regs[rs2_i]):
                next_pc = u32(pc + 4 + (sext << 2))

        elif op == OP_BGEZ:
            if s32(regs[rs1]) >= 0:
                next_pc = u32(pc + 4 + (sext << 2))

        elif op == OP_JMP:
            next_pc = u32(target26 << 2)

        else:
            raise ISSError(f"Illegal opcode 0x{op:02X} (word=0x{inst:08X}) at PC=0x{pc:08X}")

        pc = next_pc
        inst_count += 1

    if not halted:
        raise ISSError(
            f"Simulation exceeded max_insts={max_insts} without reaching HALT (PC=0x{pc:08X})"
        )

    dmem_nz = {str(i): f"{val:08X}" for i, val in enumerate(dmem) if val != 0}
    return {
        "halted": halted,
        "pc": pc,
        "inst_count": inst_count,
        "regs": regs,
        "dmem": dmem,
        "dmem_nz": dmem_nz,
        "trace_log": trace_log,
    }


def run_iss_files(
    imem_hex: Path,
    reg_init_hex: Optional[Path] = None,
    dmem_init_hex: Optional[Path] = None,
    imem_depth: int = 1024,
    dmem_depth: int = 1024,
    max_insts: int = 100000,
    trace: bool = False,
) -> Dict[str, object]:
    imem = load_hex_mem(imem_hex, imem_depth, default_val=0)
    regs_init = load_hex_mem(reg_init_hex, 32, default_val=0) if reg_init_hex else None
    dmem_init = (
        load_hex_mem(dmem_init_hex, dmem_depth, default_val=0) if dmem_init_hex else None
    )
    return run_iss(
        imem=imem,
        regs_init=regs_init,
        dmem_init=dmem_init,
        dmem_depth=dmem_depth,
        max_insts=max_insts,
        trace=trace,
    )


def verify_fp_corner_cases() -> Tuple[int, int]:
    """
    Cross-check 48 FP corner-case vectors (identical to Member 2's
    `tb/unit/tb_exec_mem.v` `FP_00`..`FP_47`) to guarantee bit-exact
    equivalence between Python ISS and `rtl/fp_alu.v`.
    """
    vectors = [
        # Basic add/sub/mul
        ("ADD", 0x3FC00000, 0x40200000, 0x40800000, "FP_00_add_pos"),
        ("ADD", 0x40600000, 0xC0000000, 0x3FC00000, "FP_01_add_pn"),
        ("ADD", 0xC0400000, 0x40A00000, 0x40000000, "FP_02_add_np"),
        ("ADD", 0xC0200000, 0xBFC00000, 0xC0800000, "FP_03_add_nn"),
        ("SUB", 0x40A00000, 0x40000000, 0x40400000, "FP_04_sub_pp"),
        ("SUB", 0x40000000, 0x40A00000, 0xC0400000, "FP_05_sub_neg"),
        ("SUB", 0xC0000000, 0x40400000, 0xC0A00000, "FP_06_sub_np"),
        ("MUL", 0x40400000, 0x40800000, 0x41400000, "FP_07_mul_pp"),
        ("MUL", 0xC0600000, 0x40000000, 0xC0E00000, "FP_08_mul_np"),
        ("MUL", 0xBFC00000, 0xC0400000, 0x40900000, "FP_09_mul_nn"),
        ("MUL", 0x3FC00000, 0x3FC00000, 0x40100000, "FP_10_mul_p47"),
        # Cancellation
        ("SUB", 0x40490FDB, 0x40490FDB, 0x00000000, "FP_11_cancel_pp"),
        ("SUB", 0xC0490FDB, 0xC0490FDB, 0x00000000, "FP_12_cancel_nn"),
        ("ADD", 0xC0490FDB, 0x40490FDB, 0x00000000, "FP_13_cancel_add"),
        # Signed zeros
        ("ADD", 0x00000000, 0x00000000, 0x00000000, "FP_14_p0_add_p0"),
        ("ADD", 0x80000000, 0x80000000, 0x80000000, "FP_15_n0_add_n0"),
        ("ADD", 0x00000000, 0x80000000, 0x00000000, "FP_16_p0_add_n0"),
        ("SUB", 0x80000000, 0x80000000, 0x00000000, "FP_17_n0_sub_n0"),
        ("SUB", 0x80000000, 0x00000000, 0x80000000, "FP_18_n0_sub_p0"),
        ("ADD", 0x00000000, 0xC0600000, 0xC0600000, "FP_19_p0_add_neg"),
        ("SUB", 0x40600000, 0x80000000, 0x40600000, "FP_20_pos_sub_n0"),
        ("SUB", 0x00000000, 0x40600000, 0xC0600000, "FP_21_p0_sub_pos"),
        ("MUL", 0x80000000, 0x40A00000, 0x80000000, "FP_22_n0_mul_pos"),
        ("MUL", 0x80000000, 0xC0A00000, 0x00000000, "FP_23_n0_mul_neg"),
        # Flush-to-zero (subnormals)
        ("ADD", 0x007FFFFF, 0x3F800000, 0x3F800000, "FP_24_ftz_add_p"),
        ("ADD", 0x80000001, 0x80000000, 0x80000000, "FP_25_ftz_add_n"),
        ("MUL", 0x00000001, 0x7F7FFFFF, 0x00000000, "FP_26_ftz_mul"),
        # Exponent difference >= 24/25
        ("ADD", 0x4C000000, 0x3F800000, 0x4C000000, "FP_27_expd25_add"),
        ("SUB", 0x4C000000, 0x3F800000, 0x4C000000, "FP_28_expd25_sub"),
        ("ADD", 0x4B800000, 0x3F800000, 0x4B800000, "FP_29_expd24_add"),
        # Leading-zero normalization
        ("SUB", 0x3F800000, 0x3F7FFFFF, 0x34000000, "FP_30_lzc_23"),
        ("SUB", 0x3F800001, 0x3F800000, 0x34000000, "FP_31_lzc_1ulp"),
        # RTZ truncation
        ("ADD", 0x3FFFFFFF, 0x3FFFFFFF, 0x407FFFFF, "FP_32_rtz_add1"),
        ("ADD", 0x3F800001, 0x3F800000, 0x40000000, "FP_33_rtz_add2"),
        ("MUL", 0x3FFFFFFF, 0x3FFFFFFF, 0x407FFFFE, "FP_34_rtz_m47_1"),
        ("MUL", 0x3F999999, 0x3F8CCCCC, 0x3FA8F5C0, "FP_35_rtz_m47_0"),
        # Underflow
        ("MUL", 0x00800000, 0x3F000000, 0x00000000, "FP_36_udf_mul_p"),
        ("MUL", 0x80C00000, 0x3F400000, 0x80900000, "FP_37_udf_rescue"),
        ("MUL", 0x80800000, 0x00800000, 0x80000000, "FP_38_udf_mul_n"),
        ("SUB", 0x00800001, 0x00800000, 0x00000000, "FP_39_udf_lzc_p"),
        ("SUB", 0x80800001, 0x80800000, 0x80000000, "FP_40_udf_lzc_n"),
        # Overflow & exp==0xFF clamp
        ("ADD", 0x7F7FFFFF, 0x7F7FFFFF, 0x7F7FFFFF, "FP_41_ovf_add_p"),
        ("ADD", 0xFF7FFFFF, 0xFF7FFFFF, 0xFF7FFFFF, "FP_42_ovf_add_n"),
        ("MUL", 0x7F7FFFFF, 0x40000000, 0x7F7FFFFF, "FP_43_ovf_mul_p"),
        ("MUL", 0xFF7FFFFF, 0x40000000, 0xFF7FFFFF, "FP_44_ovf_mul_n"),
        ("ADD", 0x00000000, 0x7F800000, 0x7F7FFFFF, "FP_45_clamp_pff"),
        ("ADD", 0xFF800000, 0x80000000, 0xFF7FFFFF, "FP_46_clamp_nff"),
        ("MUL", 0x7F000000, 0x40400000, 0x7F7FFFFF, "FP_47_ovf_m47_1"),
    ]
    passed = 0
    for op, a, b, expected, name in vectors:
        if op == "ADD":
            got = fp32_add(a, b)
        elif op == "SUB":
            got = fp32_sub(a, b)
        else:
            got = fp32_mul(a, b)
        if got != expected:
            print(
                f"[FP FAIL] {name}: {op}(0x{a:08X}, 0x{b:08X}) got 0x{got:08X}, expected 0x{expected:08X}",
                file=sys.stderr,
            )
        else:
            passed += 1
    return passed, len(vectors)


def format_result_json(res: Dict[str, object]) -> Dict[str, object]:
    regs: List[int] = res["regs"]  # type: ignore[assignment]
    return {
        "halted": res["halted"],
        "pc": f"{res['pc']:08X}",
        "inst_count": res["inst_count"],
        "regs": {f"R{i}": f"{regs[i]:08X}" for i in range(32)},
        "dmem_nonzero": res["dmem_nz"],
    }


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ECE447 Bit-Exact Golden Instruction Set Simulator"
    )
    parser.add_argument("imem_hex", nargs="?", type=Path, help="Assembled IMEM .hex file")
    parser.add_argument("--reg-init", type=Path, default=None, help="Initial R0..R31 .hex file")
    parser.add_argument("--dmem-init", type=Path, default=None, help="Initial DMEM .hex file")
    parser.add_argument("--imem-depth", type=int, default=1024, help="IMEM depth in words")
    parser.add_argument("--dmem-depth", type=int, default=1024, help="DMEM depth in words")
    parser.add_argument("--max-insts", type=int, default=100000, help="Max dynamic instructions")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Emit JSON output")
    parser.add_argument("-o", "--output", type=Path, default=None, help="Write output to file")
    parser.add_argument("--trace", action="store_true", help="Print instruction execution trace")
    parser.add_argument(
        "--self-test-fp",
        action="store_true",
        help="Run 48-vector FP bit-exact self-test against Member 2's RTL contract",
    )
    args = parser.parse_args(argv)

    if args.self_test_fp:
        passed, total = verify_fp_corner_cases()
        print(f"[FP SELF-TEST] {passed}/{total} vectors matched RTL bit-for-bit.")
        if passed != total:
            return 1
        if args.imem_hex is None:
            return 0

    if args.imem_hex is None:
        parser.error("imem_hex is required unless --self-test-fp is specified")

    try:
        res = run_iss_files(
            imem_hex=args.imem_hex,
            reg_init_hex=args.reg_init,
            dmem_init_hex=args.dmem_init,
            imem_depth=args.imem_depth,
            dmem_depth=args.dmem_depth,
            max_insts=args.max_insts,
            trace=args.trace,
        )
    except (OSError, ValueError, ISSError) as exc:
        print(f"[ISS ERROR] {exc}", file=sys.stderr)
        return 1

    if args.trace:
        for line in res["trace_log"]:  # type: ignore[index]
            print(line, file=sys.stderr)

    if args.as_json:
        out_text = json.dumps(format_result_json(res), indent=2) + "\n"
    else:
        regs: List[int] = res["regs"]  # type: ignore[assignment]
        lines = [
            f"HALTED=1 PC=0x{res['pc']:08X} INST_COUNT={res['inst_count']}",
            "--- REGISTERS (R0..R31) ---",
        ]
        for row in range(0, 32, 4):
            lines.append(
                "  ".join(f"R{i:02d}=0x{regs[i]:08X}" for i in range(row, row + 4))
            )
        lines.append("--- NON-ZERO DMEM ---")
        dmem_nz: Dict[str, str] = res["dmem_nz"]  # type: ignore[assignment]
        if dmem_nz:
            for idx_str, hex_val in dmem_nz.items():
                idx = int(idx_str)
                lines.append(f"  DMEM[{idx:4d}] (0x{idx*4:04X}) = 0x{hex_val}")
        else:
            lines.append("  (all zero)")
        out_text = "\n".join(lines) + "\n"

    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(out_text, encoding="utf-8")
    else:
        print(out_text, end="")

    return 0


if __name__ == "__main__":
    sys.exit(main())
