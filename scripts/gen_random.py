#!/usr/bin/env python3
"""
ECE447 2-Way Superscalar 32-bit RISC Processor — Seeded Random Program Generator
Owner: Member 3 (Branch: feat/m3-verification)

Generates legal, guaranteed-terminating assembly programs exercising:
  - All integer R-type & I-type ALU operations (including pseudo-ops)
  - Simplified IEEE-754 binary32 FP operations (FADD, FSUB, FMUL)
  - Word-aligned bounded LOAD/STORE operations (DMEM[0..63])
  - Forward-only conditional branches & jumps (guarantees termination)
  - Explicit R0 writes, reads, forwarding, and WAR/WAW hazards

Usage:
    python3 scripts/gen_random.py --seed 42 --length 60 -o rand.asm [--reg-out rand.reg.hex]
"""

from __future__ import annotations

import argparse
import random
import sys
from pathlib import Path
from typing import List, Optional, Tuple

# Dedicated base-address register kept at 0 so all LOAD/STORE byte offsets
# (0, 4, ..., 252) are guaranteed word-aligned and in-bounds of DMEM[0..63].
BASE_REG = 31

# Clean IEEE-754 binary32 constants for initial register seeding
FP_SEEDS = [
    0x3F800000,  #  1.0f
    0x40000000,  #  2.0f
    0x40400000,  #  3.0f
    0xBFC00000,  # -1.5f
    0x40A00000,  #  5.0f
    0xC0200000,  # -2.5f
    0x3F000000,  #  0.5f
    0x80000000,  # -0.0f
    0x41200000,  # 10.0f
    0x7F7FFFFF,  # +max finite (tests overflow clamping)
]


def generate_program(
    seed: int,
    length: int = 60,
    num_work_regs: int = 12,
    include_fp: bool = True,
    include_mem: bool = True,
    include_branches: bool = True,
) -> Tuple[str, List[int]]:
    """
    Generate a deterministic random legal assembly program and initial R0..R31.

    Returns:
        (asm_source, regs_init_32)
    """
    rng = random.Random(seed)
    num_work_regs = max(4, min(30, num_work_regs))
    # Work registers include R0..R(num_work_regs-1) -> R0 IS ACTIVELY WRITTEN & READ!
    work_regs = list(range(num_work_regs))
    # FP-friendly subset of work registers (still unified, can be mixed with int ops)
    fp_regs = work_regs[: max(4, num_work_regs // 2)]

    # Initialize R0..R31: mix of small signed ints, FP values, and R31 = 0 base pointer
    regs_init = [0] * 32
    for r in work_regs:
        if include_fp and r in fp_regs and rng.random() < 0.6:
            regs_init[r] = rng.choice(FP_SEEDS)
        else:
            regs_init[r] = rng.randint(-50, 100) & 0xFFFFFFFF
    regs_init[BASE_REG] = 0x00000000

    # Pre-assign instruction slots so forward branch targets stay in range
    lines: List[str] = [
        f"// Auto-generated random verification program (seed={seed}, length={length})",
        f"// R{BASE_REG} is reserved as DMEM base pointer (0x00000000); R0 is writable!",
    ]

    # Build raw instruction list with labels attached per index
    insts: List[str] = []
    label_at: dict[int, List[str]] = {}
    label_counter = 0

    alu_r_ops = ["ADD", "SUB", "AND", "OR", "XOR", "SLLV", "SRLV", "MUL"]
    shift_imm_ops = ["SLL", "SRL", "SRA"]
    fp_ops = ["FADD", "FSUB", "FMUL"]
    br2_ops = ["BEQ", "BNE", "BLT", "BLE"]

    def pick_reg(prefer_r0: bool = False) -> int:
        if prefer_r0 and rng.random() < 0.18:
            return 0
        return rng.choice(work_regs)

    for idx in range(length):
        # Choose instruction category with weighted probabilities
        categories: List[Tuple[str, float]] = [
            ("alu_r", 0.28),
            ("alu_i", 0.24),
            ("shift", 0.08),
            ("pseudo", 0.06),
        ]
        if include_fp:
            categories.append(("fp", 0.14))
        if include_mem:
            categories.append(("mem", 0.12))
        if include_branches and idx < length - 2:
            categories.append(("branch", 0.08))

        names = [c[0] for c in categories]
        weights = [c[1] for c in categories]
        cat = rng.choices(names, weights=weights, k=1)[0]

        if cat == "alu_r":
            op = rng.choice(alu_r_ops)
            rd = pick_reg(prefer_r0=True)
            rs1 = pick_reg(prefer_r0=True)
            rs2 = pick_reg()
            insts.append(f"{op:<5s} R{rd}, R{rs1}, R{rs2}")

        elif cat == "shift":
            op = rng.choice(shift_imm_ops)
            rd = pick_reg(prefer_r0=True)
            rs1 = pick_reg()
            shamt = rng.randint(0, 15)
            insts.append(f"{op:<5s} R{rd}, R{rs1}, {shamt}")

        elif cat == "alu_i":
            op = rng.choice(["ADDI", "MULI", "ANDI", "ORI"])
            rd = pick_reg(prefer_r0=True)
            rs1 = pick_reg(prefer_r0=True)
            if op in ("ADDI", "MULI"):
                imm = rng.randint(-64, 64)
                insts.append(f"{op:<5s} R{rd}, R{rs1}, {imm}")
            else:
                imm = rng.randint(0, 0xFFFF)
                insts.append(f"{op:<5s} R{rd}, R{rs1}, 0x{imm:04X}")

        elif cat == "pseudo":
            rd = pick_reg(prefer_r0=True)
            rs1 = pick_reg(prefer_r0=True)
            if rng.random() < 0.5:
                insts.append(f"MOVE  R{rd}, R{rs1}")
            else:
                imm = rng.randint(-32, 32)
                insts.append(f"SUBI  R{rd}, R{rs1}, {imm}")

        elif cat == "fp":
            op = rng.choice(fp_ops)
            rd = rng.choice(fp_regs) if rng.random() < 0.85 else pick_reg(prefer_r0=True)
            rs1 = rng.choice(fp_regs) if rng.random() < 0.85 else pick_reg()
            rs2 = rng.choice(fp_regs) if rng.random() < 0.85 else pick_reg()
            insts.append(f"{op:<5s} R{rd}, R{rs1}, R{rs2}")

        elif cat == "mem":
            # Use a small pool of word-aligned slots (0..15) to encourage store->load forwarding
            word_slot = rng.randint(0, 15)
            byte_off = word_slot * 4
            if rng.random() < 0.5:
                rd = pick_reg(prefer_r0=True)
                insts.append(f"LOAD  R{rd}, {byte_off}(R{BASE_REG})")
            else:
                rs2 = pick_reg(prefer_r0=True)
                insts.append(f"STORE R{rs2}, {byte_off}(R{BASE_REG})")

        elif cat == "branch":
            max_fwd = min(5, length - 1 - idx)
            target_idx = idx + rng.randint(1, max_fwd)
            lbl = f"L_{label_counter}"
            label_counter += 1
            label_at.setdefault(target_idx, []).append(lbl)

            r_choice = rng.random()
            if r_choice < 0.72:
                op = rng.choice(br2_ops)
                rs1 = pick_reg(prefer_r0=True)
                rs2 = pick_reg()
                insts.append(f"{op:<5s} R{rs1}, R{rs2}, {lbl}")
            elif r_choice < 0.88:
                rs1 = pick_reg(prefer_r0=True)
                insts.append(f"BGEZ  R{rs1}, {lbl}")
            else:
                insts.append(f"JMP   {lbl}")

    for idx, inst in enumerate(insts):
        for lbl in label_at.get(idx, []):
            lines.append(f"{lbl}:")
        lines.append(f"    {inst}")

    lines.append("    HALT")
    return "\n".join(lines) + "\n", regs_init


def write_reg_hex(path: Path, regs_init: List[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    text = "\n".join(f"{val & 0xFFFFFFFF:08X}" for val in regs_init[:32]) + "\n"
    path.write_text(text, encoding="utf-8")


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ECE447 Seeded Random Legal Program Generator"
    )
    parser.add_argument("--seed", type=int, default=447, help="PRNG seed")
    parser.add_argument("--length", type=int, default=60, help="Number of instructions before HALT")
    parser.add_argument("--work-regs", type=int, default=12, help="Number of active registers (4..30)")
    parser.add_argument("--no-fp", action="store_true", help="Disable FP instructions")
    parser.add_argument("--no-mem", action="store_true", help="Disable LOAD/STORE instructions")
    parser.add_argument("--no-branches", action="store_true", help="Disable branch/jump instructions")
    parser.add_argument("-o", "--output", type=Path, default=None, help="Output .asm file")
    parser.add_argument("--reg-out", type=Path, default=None, help="Optional companion .reg.hex output")
    args = parser.parse_args(argv)

    asm_text, regs_init = generate_program(
        seed=args.seed,
        length=args.length,
        num_work_regs=args.work_regs,
        include_fp=not args.no_fp,
        include_mem=not args.no_mem,
        include_branches=not args.no_branches,
    )

    if args.output is not None:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(asm_text, encoding="utf-8")
    else:
        print(asm_text, end="")

    if args.reg_out is not None:
        write_reg_hex(args.reg_out, regs_init)

    return 0


if __name__ == "__main__":
    sys.exit(main())
