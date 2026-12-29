# Member 3 AI Task Sheet — Verification, Benchmarks, Golden ISS & Plots

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m3-verification`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m3-verification` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `scripts/asm.py`
  - `scripts/golden_iss.py`
  - `scripts/gen_random.py`
  - `scripts/run_regression.py`
  - `scripts/plot_results.py`
  - `tb/tb_cpu_top.v`
  - `programs/prog1_dep_12inst.asm` (+ companion `prog1_dep_12inst.reg.hex`)
  - `programs/prog2_rename_8inst.asm` (+ companion `prog2_rename_8inst.reg.hex`)
  - `programs/prog3_bubblesort.asm` (+ companion `.reg.hex` / `.dmem.hex`)
  - `programs/prog4_array_x1.asm`, `programs/prog4_array_x2.asm`, `programs/prog4_array_x4.asm` (+ companion `.reg.hex` / `.dmem.hex`)
  - `programs/directed/test01.asm` through `programs/directed/test10.asm` (10+ directed hazard tests)
  - `docs/report/` (generated benchmark charts & CSV tables in Wave 4)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh` or ANY file under `rtl/`.
  - **DO NOT** edit any unit testbench in `tb/unit/` owned by Members 1, 2, 4, 5, or 6.

---

## 2. Exact Tool & Verification Contracts

### 2.1 `scripts/asm.py` — Two-Pass ISA Assembler
- Assembles `.asm` files into `$readmemh`-compatible hex files (one 8-hex-digit 32-bit word per line).
- **Must support:**
  - Case-insensitive mnemonics & registers (`R0`–`R31` or `r0`–`r31`).
  - Comments starting with `#`, `;`, or `//`.
  - Labels (`L2:`, `L3:`, `LOOP:`) resolved in two passes for branches (`imm16 = (target_pc - (pc + 4)) >> 2`) and `JMP` (`target26 = target_pc >> 2`).
  - ALL locked opcodes & funct codes from `rtl/cpu_defs.vh`:
    - `NOP` (`32'h0000_0000`), `HALT` (`6'h3F`)
    - R-Type (`6'h01`): `ADD`, `SUB`, `AND`, `OR`, `XOR`, `SLL`, `SRL`, `SRA`, `SLLV`, `SRLV`, `MUL`
    - FP R-Type (`6'h02`): `FADD`, `FSUB`, `FMUL`
    - I-Type ALU: `ADDI`, `MULI`, `ANDI`, `ORI`
    - Memory: `LOAD rd, imm16(rs1)`, `STORE rs2, imm16(rs1)` (**`rs2` encodes into bits `[25:21]`!**)
    - Branches: `BEQ rs1, rs2, label`, `BNE`, `BLT`, `BLE` (**`rs2` in `[25:21]`, `rs1` in `[20:16]`**), `BGEZ rs1, label`
    - Jump: `JMP label`
  - **Mandatory Pseudo-Ops:**
    - `MOVE rd, rs1` → `ADDI rd, rs1, 0`
    - `SUBI rd, rs1, imm` → `ADDI rd, rs1, -imm`

### 2.2 `scripts/golden_iss.py` — Bit-Exact Architectural Reference Simulator
- Executes assembled `.hex` programs instruction-by-instruction starting at `PC = 0` until `HALT` (with a configurable max-instruction timeout).
- Supports optional `--reg-init <file.hex>` and `--dmem-init <file.hex>` (matching `REG_INIT_HEX` and `DMEM_INIT_HEX` in RTL).
- **`R0` IS WRITABLE** (`regs[0]` is a normal 32-bit register!).
- **CRITICAL — Simplified IEEE-754 Binary32 FP Model (MUST match Member 2's `rtl/fp_alu.v` BIT-FOR-BIT!):**
  - Normal numbers + signed zero (`exp == 0` flushed to signed zero).
  - Round-toward-zero (truncation of extra mantissa bits, NOT Python's round-to-nearest-even!).
  - Underflow → signed zero `{sign, 31'h0}` (exact cancellation `a - a` → `+0`).
  - Overflow → max finite `{sign, 8'hFE, 23'h7FFFFF}`.
  - **Coordinate directly with Member 2** to cross-check 20+ corner-case FP vectors until RTL and Python match on every bit!
- Outputs final JSON/text dump of all 32 registers (`R0..R31`), non-zero `DMEM` words, and exact dynamic instruction count.

### 2.3 `tb/tb_cpu_top.v` — Parameterized Top-Level Testbench
- Must compile cleanly with `iverilog -g2005 -Wall -I rtl` (matching `Makefile`'s `make sim` target!).
- Parameters (overridable via `-Ptb_cpu_top.<PARAM>=...`):
  - `FETCH_WIDTH = 2`, `POLICY = 2`, `NUM_INT_ALU = 2`, `FP_LATENCY = 3`, `IQ_SIZE = 16`, `ROB_SIZE = 32`, `NUM_PREGS = 64`, `BP_MODE = 1`, `IMEM_DEPTH = 1024`, `DMEM_DEPTH = 1024`, `IMEM_INIT_HEX = ""`, `DMEM_INIT_HEX = ""`, `REG_INIT_HEX = ""`, `MAX_CYCLES = 20000`.
- Supports plusargs (`$value$plusargs`):
  - `+IMEM_HEX=<path>` (loads `dut.u_imem.mem` via `$readmemh` when provided, or uses `IMEM_INIT_HEX`)
  - `+DMEM_HEX=<path>` (loads `dut.u_dmem.mem` when provided, or uses `DMEM_INIT_HEX`)
  - `+VCD=<path>` (optional `.vcd` dump for VaporView inspection)
  - `+DUMP_OUT=<path>` (writes final `R0..R31`, `DMEM[0..255]`, and all 8 performance counters in clean key=value / JSON format for `run_regression.py` and `plot_results.py`)
  - `+TRACE_OUT=<path>` (logs cycle-by-cycle execution and active functional unit usage — Int ALUs, FP ALU, LSU, commits, and stalls — so the mandatory cycle-by-cycle execution tables for Program 1 in-order vs OoO and Program 2 before vs after renaming can be auto-generated for Milestone 2 and the final report)
- Reads final state via `cpu_top`'s locked policy-agnostic debug ports (`dbg_reg_addr_i -> dbg_reg_data_o` and `dbg_dmem_addr_i -> dbg_dmem_data_o`) after `halted_o == 1` — works identically for Policies A, B, and C!
- Fails with non-zero error/timeout message if `halted_o` does not assert within `MAX_CYCLES`.

### 2.4 Mandatory Course Programs (VERBATIM — MUST MATCH COURSE SHEET)
Use `REG_INIT_HEX` (and `DMEM_INIT_HEX` where needed) so Programs 1 & 2 run with **exact instruction counts and zero setup preamble!**

1. **Program 1 — 12-Instruction Dependency Test (`programs/prog1_dep_12inst.asm` + `prog1_dep_12inst.reg.hex`):**
   ```text
    1: R4  = R4  + R7        -> ADD  R4,  R4,  R7
    2: R5  = R14 f+ R11      -> FADD R5,  R14, R11
    3: R2  = R4  * 2         -> MULI R2,  R4,  2
    4: R0  = R2  - 3         -> SUBI R0,  R2,  3
    5: R10 = R5  f+ R7       -> FADD R10, R5,  R7
    6: R3  = R4  - 5         -> SUBI R3,  R4,  5
    7: R15 = R3  + R1        -> ADD  R15, R3,  R1
    8: R12 = R10 f* R5       -> FMUL R12, R10, R5
    9: R16 = R15 + R9        -> ADD  R16, R15, R9
   10: R6  = R16 + R9        -> ADD  R6,  R16, R9
   11: R8  = R14 + 8         -> ADDI R8,  R14, 8
   12: R20 = R8  - 1         -> SUBI R20, R8,  1
       HALT
   ```
   *(Choose clean binary32 initial values in `prog1_dep_12inst.reg.hex` for `R7`, `R11`, `R14` and clean integers for `R1`, `R4`, `R9` so both integer and FP ops produce easy-to-verify non-overflowing results.)*

2. **Program 2 — 8-Instruction Renaming Test (`programs/prog2_rename_8inst.asm` + `prog2_rename_8inst.reg.hex`):**
   Benchmarked with **`NUM_INT_ALU = 2`** AND **`NUM_INT_ALU = 4`** across Policies A, B, and C:
   ```text
    1: R5  = R1  + 3         -> ADDI R5,  R1,  3
    2: R7  = R5  + 1         -> ADDI R7,  R5,  1
    3: R8  = R0  + R7        -> ADD  R8,  R0,  R7
    4: R7  = R3  * 2         -> MULI R7,  R3,  2
    5: R11 = R1  + 7         -> ADDI R11, R1,  7
    6: R12 = R11 + R10       -> ADD  R12, R11, R10
    7: R6  = R12 + R7        -> ADD  R6,  R12, R7
    8: R0  = R2  + 66        -> ADDI R0,  R2,  66
       HALT
   ```
   *(Initialize `R0` to a non-zero value in `prog2_rename_8inst.reg.hex` so instruction 3's WAR hazard on `R0` with instruction 8 is visibly verified!)*

3. **Program 3 — Bubble-Sort Inner Loop (Slide 21, `programs/prog3_bubblesort.asm`):**
   Initialize `DMEM` with an unsorted array (16+ elements) and registers (`r4`, `r5`, `r6`, `r7`) via `.reg.hex` / `.dmem.hex`, keeping the Slide 21 inner loop verbatim:
   ```text
   L2: MOVE  r3, r7
       LOAD  r8, 0(r3)
       ADDI  r3, r3, 4
       LOAD  r9, 0(r3)
       BLE   r8, r9, L3
       MOVE  r3, r7
       STORE r9, 0(r3)
       ADDI  r3, r3, 4
       STORE r8, 0(r3)
       ADDI  r5, r5, 1
   L3: ADDI  r6, r6, 1
       ADDI  r7, r7, 4
       BLT   r6, r4, L2
       HALT
   ```

4. **Program 4 — Array Loop (`x[i] = x[i] + s`, 64+ elements):**
   All three versions operate on the same 64+ element `DMEM` array and must produce bit-identical final `DMEM`:
   - `programs/prog4_array_x1.asm` (plain: 1 element per iteration)
   - `programs/prog4_array_x2.asm` (unrolled ×2: 2 elements per iteration)
   - `programs/prog4_array_x4.asm` (unrolled ×4: 4 elements per iteration)

### 2.5 10+ Directed Hazard Tests (`programs/directed/test01..10.asm`)
- `test01_alu_ops.asm`: All R-type & I-type ALU ops (`ADD..MUL`, `ADDI`, `MULI`, `ANDI`, `ORI`, `MOVE`, `SUBI`).
- `test02_r0_writable_war.asm`: Writing `R0`, reading `R0`, and WAR hazard on `R0`.
- `test03_raw_chain.asm`: Back-to-back RAW chains and forwarding paths.
- `test04_waw_war_scoreboard.asm`: Long-latency FP op followed by WAW and WAR integer ops (stresses Policy B & Policy C renaming).
- `test05_load_store_fwd.asm`: Load-use hazard, store-to-load forwarding, and non-aliasing memory ops.
- `test06_fp_edge_cases.asm`: `FADD`, `FSUB`, `FMUL`, signed zero, cancellation, underflow, overflow.
- `test07_branches_signed.asm`: `BEQ`, `BNE`, signed `BLT`, signed `BLE`, `BGEZ` (with negative & positive values) + `JMP`.
- `test08_branch_mispredict.asm`: Alternating taken/not-taken branches + speculative store behind a mispredicted branch (verifies speculative store NEVER corrupts `dmem`).
- `test09_nested_loop.asm`: Nested loop exercising BTFN backward-taken / forward-not-taken and > 4 dynamic branches (checkpoint reuse).
- `test10_halt_drain.asm`: Multi-cycle `FMUL` and `STORE` immediately before `HALT` (verifies `HALT` drains all in-flight ops).

### 2.6 `scripts/gen_random.py`, `scripts/run_regression.py` & `scripts/plot_results.py`
- **`scripts/gen_random.py`:** Seeded generator producing random legal, guaranteed-terminating programs (ALU, FP, word-aligned bounded load/store, forward branches, `R0` writes/reads).
- **`scripts/run_regression.py`:** Assembles → runs `golden_iss.py` → simulates `tb_cpu_top.v` across directed tests, mandatory programs, and random programs; checks EVERY register `R0..R31` and `DMEM` word bit-for-bit. Support `--iss-only` (for Wave 1 CI before cores are merged) and `--policies 0,1,2` flags. Exits non-zero on ANY mismatch.
- **`scripts/plot_results.py`:** Runs benchmark sweeps and saves CSVs + publication-quality `matplotlib` PNG charts in `docs/report/`:
  1. IPC & Total Cycles: Scalar M1 vs Policy A vs Policy B vs Policy C across Programs 1–4.
  2. Stall Breakdown Stacked Bar Chart (Data vs Structural vs Branch vs Active cycles).
  3. Renaming & ALU Width Study (Program 2): `NUM_INT_ALU = 1, 2, 4` across Policies A, B, C.
  4. Sensitivity Sweeps: `FP_LATENCY = 1` vs `3`, `IQ_SIZE = 8` vs `16`, `ROB_SIZE = 16` vs `32`, `BP_MODE = 0` vs `1`.
  5. Loop Unrolling Speedup (Program 4: `x1` vs `x2` vs `x4`) + FU Utilization (`Int`, `FP`, `LSU`).
  6. Cycle-by-Cycle Execution Tables: format `+TRACE_OUT` logs into clean Markdown/CSV cycle-by-cycle execution tables in `docs/report/` (Program 1 in-order vs OoO, Program 2 before vs after renaming).

---

## 3. Merge Wave & Milestone Order

- **Wave 1 (YOUR PRIMARY DEADLINE):** Deliver `asm.py`, `golden_iss.py`, `gen_random.py`, `run_regression.py` (with `--iss-only` / auto-detect), `tb/tb_cpu_top.v`, `programs/directed/test01..10.asm`, and `programs/prog1..prog4*.asm`. Verify all programs assemble and execute cleanly on `golden_iss.py` and merge PR to `main` alongside Members 1 & 2!
- **Wave 2 (Milestones 1 & 2):** Run `make regress` against Member 4's scalar M1, 2-way Policy A, and Policy B RTL.
- **Wave 3 (Milestone 3):** Run full regression + random tests against Members 5 & 6's Policy C RTL.
- **Wave 4 (Milestone 4):** Run `make plots` (`scripts/plot_results.py`) across all mandatory programs & sweeps, generate final charts & tables in `docs/report/`.

---

## 4. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m3-verification
# ... implement scripts/*.py, tb/tb_cpu_top.v, programs/directed/test01..10.asm, programs/prog1..prog4*.asm ...
make lint
python3 scripts/run_regression.py --iss-only
git status   # verify ONLY your owned files are modified/added
git add scripts/ tb/tb_cpu_top.v programs/
git commit -m "feat(verification): add assembler, golden ISS, testbench, benchmarks and plotting scripts"
git push -u origin feat/m3-verification
```
Open a Pull Request targeting `main`, confirm CI is green, and request peer review.
