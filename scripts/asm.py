#!/usr/bin/env python3
"""
ECE447 2-Way Superscalar 32-bit RISC Processor — Two-Pass ISA Assembler
Owner: Member 3 (Branch: feat/m3-verification)

Assembles `.asm` files into `$readmemh`-compatible 32-bit hex images
(one 8-hex-digit word per line) strictly matching `rtl/cpu_defs.vh` and
`docs/design_spec.md`.

Usage:
    python3 scripts/asm.py input.asm -o output.hex [--list]
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

# -----------------------------------------------------------------------------
# Locked Opcodes & Funct Codes (rtl/cpu_defs.vh)
# -----------------------------------------------------------------------------
OP_NOP   = 0x00
OP_ALU_R = 0x01
OP_FP_R  = 0x02
OP_ADDI  = 0x08
OP_MULI  = 0x09
OP_ANDI  = 0x0A
OP_ORI   = 0x0B
OP_LOAD  = 0x10
OP_STORE = 0x11
OP_BEQ   = 0x18
OP_BNE   = 0x19
OP_BLT   = 0x1A
OP_BLE   = 0x1B
OP_BGEZ  = 0x1C
OP_JMP   = 0x20
OP_HALT  = 0x3F

ALU_R_FUNCTS: Dict[str, int] = {
    "ADD":  0x00,
    "SUB":  0x01,
    "AND":  0x02,
    "OR":   0x03,
    "XOR":  0x04,
    "SLL":  0x05,
    "SRL":  0x06,
    "SRA":  0x07,
    "SLLV": 0x08,
    "SRLV": 0x09,
    "MUL":  0x0A,
}

SHIFT_IMM_OPS = {"SLL", "SRL", "SRA"}

FP_R_FUNCTS: Dict[str, int] = {
    "FADD": 0x00,
    "FSUB": 0x01,
    "FMUL": 0x02,
}

I_ALU_SIGNED: Dict[str, int] = {
    "ADDI": OP_ADDI,
    "MULI": OP_MULI,
}

I_ALU_UNSIGNED: Dict[str, int] = {
    "ANDI": OP_ANDI,
    "ORI":  OP_ORI,
}

BRANCH_2REG: Dict[str, int] = {
    "BEQ": OP_BEQ,
    "BNE": OP_BNE,
    "BLT": OP_BLT,
    "BLE": OP_BLE,
}

# Reverse lookup tables for disassembly
FUNCT_TO_ALU_R = {v: k for k, v in ALU_R_FUNCTS.items()}
FUNCT_TO_FP_R  = {v: k for k, v in FP_R_FUNCTS.items()}
OP_TO_I_ALU    = {
    OP_ADDI: "ADDI",
    OP_MULI: "MULI",
    OP_ANDI: "ANDI",
    OP_ORI:  "ORI",
}
OP_TO_BR2 = {v: k for k, v in BRANCH_2REG.items()}

REG_RE = re.compile(r"^[rR]([0-9]{1,2})$")
MEM_RE = re.compile(r"^\s*([+-]?(?:0[xXbB][0-9a-fA-F_]+|[0-9_]+))?\s*\(\s*([rR][0-9]{1,2})\s*\)\s*$")
LABEL_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_.$]*$")


class AssemblerError(ValueError):
    """Raised on syntax, register, immediate-range, or label errors."""


def strip_comment(line: str) -> str:
    """Remove #, ;, or // comments from an assembly line."""
    earliest = len(line)
    for marker in ("#", ";", "//"):
        idx = line.find(marker)
        if idx != -1 and idx < earliest:
            earliest = idx
    return line[:earliest].strip()


def parse_reg(token: str, lineno: int) -> int:
    m = REG_RE.match(token.strip())
    if not m:
        raise AssemblerError(f"Line {lineno}: invalid register '{token}' (expected R0..R31)")
    reg = int(m.group(1))
    if not (0 <= reg <= 31):
        raise AssemblerError(f"Line {lineno}: register out of range '{token}' (expected R0..R31)")
    return reg


def parse_int(token: str, lineno: int) -> int:
    tok = token.strip().replace("_", "")
    try:
        return int(tok, 0)
    except ValueError as exc:
        raise AssemblerError(f"Line {lineno}: invalid integer literal '{token}'") from exc


def check_signed_imm16(val: int, lineno: int, ctx: str) -> int:
    if not (-32768 <= val <= 32767):
        raise AssemblerError(
            f"Line {lineno}: {ctx} value {val} out of signed 16-bit range [-32768, 32767]"
        )
    return val & 0xFFFF


def check_unsigned_imm16(val: int, lineno: int, ctx: str) -> int:
    if not (0 <= val <= 65535):
        raise AssemblerError(
            f"Line {lineno}: {ctx} value {val} out of unsigned 16-bit range [0, 65535]"
        )
    return val & 0xFFFF


def encode_r(opcode: int, rd: int, rs1: int, rs2: int, shamt: int, funct: int) -> int:
    return (
        ((opcode & 0x3F) << 26)
        | ((rd & 0x1F) << 21)
        | ((rs1 & 0x1F) << 16)
        | ((rs2 & 0x1F) << 11)
        | ((shamt & 0x1F) << 6)
        | (funct & 0x3F)
    )


def encode_i(opcode: int, r25_21: int, rs1: int, imm16: int) -> int:
    return (
        ((opcode & 0x3F) << 26)
        | ((r25_21 & 0x1F) << 21)
        | ((rs1 & 0x1F) << 16)
        | (imm16 & 0xFFFF)
    )


def encode_j(opcode: int, target26: int) -> int:
    return ((opcode & 0x3F) << 26) | (target26 & 0x03FFFFFF)


def split_operands(operand_str: str) -> List[str]:
    if not operand_str.strip():
        return []
    return [op.strip() for op in operand_str.split(",")]


def parse_mem_operand(token: str, lineno: int) -> Tuple[int, int]:
    """Parse `imm16(rs1)` or `(rs1)` -> (signed_imm, rs1)."""
    m = MEM_RE.match(token)
    if not m:
        raise AssemblerError(
            f"Line {lineno}: invalid memory operand '{token}' (expected imm16(rs1))"
        )
    imm_str, reg_str = m.group(1), m.group(2)
    imm = 0 if imm_str is None else parse_int(imm_str, lineno)
    rs1 = parse_reg(reg_str, lineno)
    return imm, rs1


def resolve_branch_offset(
    token: str, pc: int, labels: Dict[str, int], lineno: int
) -> int:
    key = token.strip().upper()
    if key in labels:
        target_pc = labels[key]
        delta_bytes = target_pc - (pc + 4)
        if delta_bytes % 4 != 0:
            raise AssemblerError(
                f"Line {lineno}: branch target '{token}' (0x{target_pc:08X}) not word-aligned"
            )
        offset_words = delta_bytes >> 2
        return check_signed_imm16(offset_words, lineno, f"branch offset to '{token}'")
    # Allow explicit numeric word offset
    try:
        offset_words = parse_int(token, lineno)
    except AssemblerError:
        raise AssemblerError(f"Line {lineno}: undefined branch label '{token}'")
    return check_signed_imm16(offset_words, lineno, "branch offset")


def resolve_jump_target(
    token: str, labels: Dict[str, int], lineno: int
) -> int:
    key = token.strip().upper()
    if key in labels:
        target_pc = labels[key]
        if target_pc < 0 or (target_pc % 4) != 0:
            raise AssemblerError(
                f"Line {lineno}: jump target '{token}' (0x{target_pc:08X}) not word-aligned"
            )
        target26 = target_pc >> 2
    else:
        try:
            target26 = parse_int(token, lineno)
        except AssemblerError:
            raise AssemblerError(f"Line {lineno}: undefined jump label '{token}'")
    if not (0 <= target26 < (1 << 26)):
        raise AssemblerError(
            f"Line {lineno}: jump target26 {target26} out of 26-bit unsigned range"
        )
    return target26


def assemble_lines(lines: List[str]) -> Tuple[List[int], Dict[str, int], List[Tuple[int, int, str]]]:
    """
    Two-pass assembler.

    Returns:
        words:   list of 32-bit encoded instructions
        labels:  dict of UPPERCASE label -> byte PC
        listing: list of (pc, word, source_text)
    """
    labels: Dict[str, int] = {}
    parsed: List[Tuple[int, int, str, List[str], str]] = []  # (lineno, pc, mnem, ops, raw)

    # -------------------------------------------------------------------------
    # Pass 1: Strip comments, collect labels, assign PCs
    # -------------------------------------------------------------------------
    pc = 0
    for lineno, raw_line in enumerate(lines, start=1):
        text = strip_comment(raw_line)
        if not text:
            continue

        # Consume zero or more leading labels on this line (e.g., `L1: L2: ADD ...`)
        while ":" in text:
            label_part, rest = text.split(":", 1)
            label_name = label_part.strip()
            if not LABEL_NAME_RE.match(label_name):
                raise AssemblerError(f"Line {lineno}: invalid label name '{label_name}'")
            key = label_name.upper()
            if key in labels:
                raise AssemblerError(f"Line {lineno}: duplicate label '{label_name}'")
            labels[key] = pc
            text = rest.strip()

        if not text:
            continue

        parts = text.split(None, 1)
        mnem = parts[0].upper()
        ops = split_operands(parts[1]) if len(parts) > 1 else []
        parsed.append((lineno, pc, mnem, ops, text))
        pc += 4

    # -------------------------------------------------------------------------
    # Pass 2: Encode every instruction and resolve labels
    # -------------------------------------------------------------------------
    words: List[int] = []
    listing: List[Tuple[int, int, str]] = []

    for lineno, inst_pc, mnem, ops, src in parsed:
        word: int

        if mnem == "NOP":
            if ops:
                raise AssemblerError(f"Line {lineno}: NOP takes no operands")
            word = 0x00000000

        elif mnem == "HALT":
            if ops:
                raise AssemblerError(f"Line {lineno}: HALT takes no operands")
            word = encode_j(OP_HALT, 0)

        # Mandatory Pseudo-Ops
        elif mnem == "MOVE":
            if len(ops) != 2:
                raise AssemblerError(f"Line {lineno}: MOVE requires 2 operands (rd, rs1)")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            word = encode_i(OP_ADDI, rd, rs1, 0)

        elif mnem == "SUBI":
            if len(ops) != 3:
                raise AssemblerError(f"Line {lineno}: SUBI requires 3 operands (rd, rs1, imm)")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            imm = parse_int(ops[2], lineno)
            neg_imm16 = check_signed_imm16(-imm, lineno, "SUBI (-imm)")
            word = encode_i(OP_ADDI, rd, rs1, neg_imm16)

        # R-Type Integer ALU
        elif mnem in ALU_R_FUNCTS:
            funct = ALU_R_FUNCTS[mnem]
            if len(ops) != 3:
                raise AssemblerError(f"Line {lineno}: {mnem} requires 3 operands")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            if mnem in SHIFT_IMM_OPS:
                shamt = parse_int(ops[2], lineno)
                if not (0 <= shamt <= 31):
                    raise AssemblerError(
                        f"Line {lineno}: {mnem} shamt {shamt} out of range [0, 31]"
                    )
                word = encode_r(OP_ALU_R, rd, rs1, 0, shamt, funct)
            else:
                rs2 = parse_reg(ops[2], lineno)
                word = encode_r(OP_ALU_R, rd, rs1, rs2, 0, funct)

        # R-Type Floating-Point ALU
        elif mnem in FP_R_FUNCTS:
            funct = FP_R_FUNCTS[mnem]
            if len(ops) != 3:
                raise AssemblerError(f"Line {lineno}: {mnem} requires 3 operands (rd, rs1, rs2)")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            rs2 = parse_reg(ops[2], lineno)
            word = encode_r(OP_FP_R, rd, rs1, rs2, 0, funct)

        # I-Type ALU (signed immediate)
        elif mnem in I_ALU_SIGNED:
            if len(ops) != 3:
                raise AssemblerError(f"Line {lineno}: {mnem} requires 3 operands (rd, rs1, imm16)")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            imm = parse_int(ops[2], lineno)
            imm16 = check_signed_imm16(imm, lineno, f"{mnem} imm16")
            word = encode_i(I_ALU_SIGNED[mnem], rd, rs1, imm16)

        # I-Type ALU (zero-extended immediate)
        elif mnem in I_ALU_UNSIGNED:
            if len(ops) != 3:
                raise AssemblerError(f"Line {lineno}: {mnem} requires 3 operands (rd, rs1, imm16)")
            rd = parse_reg(ops[0], lineno)
            rs1 = parse_reg(ops[1], lineno)
            imm = parse_int(ops[2], lineno)
            imm16 = check_unsigned_imm16(imm, lineno, f"{mnem} imm16")
            word = encode_i(I_ALU_UNSIGNED[mnem], rd, rs1, imm16)

        # Memory: LOAD rd, imm16(rs1)
        elif mnem == "LOAD":
            if len(ops) != 2:
                raise AssemblerError(f"Line {lineno}: LOAD requires 2 operands (rd, imm16(rs1))")
            rd = parse_reg(ops[0], lineno)
            imm, rs1 = parse_mem_operand(ops[1], lineno)
            imm16 = check_signed_imm16(imm, lineno, "LOAD offset")
            word = encode_i(OP_LOAD, rd, rs1, imm16)

        # Memory: STORE rs2, imm16(rs1)  -- rs2 encodes into [25:21]!
        elif mnem == "STORE":
            if len(ops) != 2:
                raise AssemblerError(f"Line {lineno}: STORE requires 2 operands (rs2, imm16(rs1))")
            rs2 = parse_reg(ops[0], lineno)
            imm, rs1 = parse_mem_operand(ops[1], lineno)
            imm16 = check_signed_imm16(imm, lineno, "STORE offset")
            word = encode_i(OP_STORE, rs2, rs1, imm16)

        # Conditional 2-reg branches: op rs1, rs2, label -- rs2 in [25:21], rs1 in [20:16]!
        elif mnem in BRANCH_2REG:
            if len(ops) != 3:
                raise AssemblerError(
                    f"Line {lineno}: {mnem} requires 3 operands (rs1, rs2, label)"
                )
            rs1 = parse_reg(ops[0], lineno)
            rs2 = parse_reg(ops[1], lineno)
            imm16 = resolve_branch_offset(ops[2], inst_pc, labels, lineno)
            word = encode_i(BRANCH_2REG[mnem], rs2, rs1, imm16)

        # Conditional 1-reg branch: BGEZ rs1, label
        elif mnem == "BGEZ":
            if len(ops) != 2:
                raise AssemblerError(f"Line {lineno}: BGEZ requires 2 operands (rs1, label)")
            rs1 = parse_reg(ops[0], lineno)
            imm16 = resolve_branch_offset(ops[1], inst_pc, labels, lineno)
            word = encode_i(OP_BGEZ, 0, rs1, imm16)

        # Unconditional Jump: JMP label
        elif mnem == "JMP":
            if len(ops) != 1:
                raise AssemblerError(f"Line {lineno}: JMP requires 1 operand (label)")
            target26 = resolve_jump_target(ops[0], labels, lineno)
            word = encode_j(OP_JMP, target26)

        else:
            raise AssemblerError(f"Line {lineno}: unknown mnemonic '{mnem}'")

        words.append(word)
        listing.append((inst_pc, word, src))

    return words, labels, listing


def disassemble_word(word: int, pc: Optional[int] = None) -> str:
    """Human-readable disassembler for debugging and cycle-by-cycle trace tables."""
    word &= 0xFFFFFFFF
    op = (word >> 26) & 0x3F
    r25 = (word >> 21) & 0x1F
    rs1 = (word >> 16) & 0x1F
    rs2_r = (word >> 11) & 0x1F
    shamt = (word >> 6) & 0x1F
    funct = word & 0x3F
    imm16 = word & 0xFFFF
    sext = imm16 - 0x10000 if (imm16 & 0x8000) else imm16
    target26 = word & 0x03FFFFFF

    if op == OP_NOP and word == 0:
        return "NOP"
    if op == OP_HALT:
        return "HALT"
    if op == OP_ALU_R:
        name = FUNCT_TO_ALU_R.get(funct)
        if name is None:
            return f"ILLEGAL(0x{word:08X})"
        if name in SHIFT_IMM_OPS:
            return f"{name} R{r25}, R{rs1}, {shamt}"
        return f"{name} R{r25}, R{rs1}, R{rs2_r}"
    if op == OP_FP_R:
        name = FUNCT_TO_FP_R.get(funct)
        if name is None:
            return f"ILLEGAL(0x{word:08X})"
        return f"{name} R{r25}, R{rs1}, R{rs2_r}"
    if op in OP_TO_I_ALU:
        name = OP_TO_I_ALU[op]
        if op in (OP_ANDI, OP_ORI):
            return f"{name} R{r25}, R{rs1}, 0x{imm16:04X}"
        return f"{name} R{r25}, R{rs1}, {sext}"
    if op == OP_LOAD:
        return f"LOAD R{r25}, {sext}(R{rs1})"
    if op == OP_STORE:
        return f"STORE R{r25}, {sext}(R{rs1})"
    if op in OP_TO_BR2:
        name = OP_TO_BR2[op]
        if pc is not None:
            tgt = (pc + 4 + (sext << 2)) & 0xFFFFFFFF
            return f"{name} R{rs1}, R{r25}, 0x{tgt:04X}"
        return f"{name} R{rs1}, R{r25}, {sext}"
    if op == OP_BGEZ:
        if pc is not None:
            tgt = (pc + 4 + (sext << 2)) & 0xFFFFFFFF
            return f"BGEZ R{rs1}, 0x{tgt:04X}"
        return f"BGEZ R{rs1}, {sext}"
    if op == OP_JMP:
        tgt = (target26 << 2) & 0xFFFFFFFF
        return f"JMP 0x{tgt:04X}"
    return f"ILLEGAL(0x{word:08X})"


def assemble_file(
    src_path: Path, out_path: Optional[Path] = None
) -> Tuple[List[int], Dict[str, int], List[Tuple[int, int, str]]]:
    text = Path(src_path).read_text(encoding="utf-8")
    words, labels, listing = assemble_lines(text.splitlines())
    if out_path is not None:
        out_p = Path(out_path)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(
            "\n".join(f"{w:08X}" for w in words) + ("\n" if words else ""),
            encoding="utf-8",
        )
    return words, labels, listing


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ECE447 Two-Pass RISC ISA Assembler (.asm -> $readmemh .hex)"
    )
    parser.add_argument("input", type=Path, help="Input .asm source file")
    parser.add_argument(
        "-o",
        "--output",
        type=Path,
        default=None,
        help="Output .hex file (default: stdout unless -o given)",
    )
    parser.add_argument(
        "--list",
        action="store_true",
        dest="show_list",
        help="Print PC / machine-code / source listing to stderr",
    )
    args = parser.parse_args(argv)

    try:
        words, _labels, listing = assemble_file(args.input, args.output)
    except (OSError, AssemblerError) as exc:
        print(f"[ASM ERROR] {exc}", file=sys.stderr)
        return 1

    if args.output is None:
        for w in words:
            print(f"{w:08X}")

    if args.show_list:
        for inst_pc, w, src in listing:
            print(f"0x{inst_pc:04X}: {w:08X}   {src}", file=sys.stderr)

    return 0


if __name__ == "__main__":
    sys.exit(main())
