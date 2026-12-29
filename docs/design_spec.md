# ECE447 2-Way Superscalar 32-bit RISC Processor — Locked Design Specification

**Course:** ECE447 Advanced Computer Architecture (Fall 2026, Nile University, Dr. Ibrahim Qamar)  
**Status:** **LOCKED CONTRACT** (All interfaces match `rtl/cpu_defs.vh` and the 19 stub files on `main`.)

---

## 1. Coding Standards & Toolchain Rules (LOCKED)

1. **Language:** Strict **synthesizable Verilog-2005** compiled with `iverilog -g2005 -Wall -I rtl`.
   - **FORBIDDEN:** SystemVerilog constructs (`logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, unpacked array ports `input [31:0] arr [0:3]`).
   - **REQUIRED:** Flattened packed buses + `BUS_SLICE(bus, idx, width)` indexed part-select (`+:`), explicit `wire`/`reg`, `localparam`/`parameter`, and shared macros from `` `include "cpu_defs.vh" ``.
2. **Clocking & Reset:**
   - Single global clock `clk` (`posedge clk` for all sequential state).
   - Single **synchronous active-high reset** `rst` in every sequential `always @(posedge clk)` block.
3. **Simulation & Waveforms:**
   - `iverilog -g2005` + `vvp` for simulation, `.vcd` dumps inspected in VS Code using **VaporView**.
   - Python 3 + `matplotlib` for assembler, golden ISS, random program generator, regression runner, and benchmark plots.

---

## 2. Architectural State & Memory Model (LOCKED)

### 2.1 Registers
- **32 unified writable 32-bit registers: `R0`–`R31`.**
- **CRITICAL: `R0` MUST BE WRITABLE (NOT hardwired to 0)!**
  - Mandatory course programs explicitly write to `R0` (e.g. `R0 = R2 - 3`, `R0 = R2 + 66`) and test WAR hazards on `R0`.
  - Integer and floating-point instructions share the same unified register file (e.g. `R7`, `R14` are used across both integer and FP instructions).
  - Never suppress a write or bypass check with `rd != 5'd0`; ALWAYS gate on explicit `rd_valid`, `rs1_valid`, `rs2_valid` signals!
- **Optional `REG_INIT_HEX` initialization:**
  - Both `regfile_arch` (Policies A & B) and `prf[0..31]` (Policy C) support `parameter REG_INIT_HEX = ""`.
  - On synchronous `rst`, registers clear to `0`, and if `REG_INIT_HEX != ""`, `$readmemh` initializes `R0..R31` (or `P0..P31`) so course-sheet benchmark programs execute with exact instruction counts and zero setup preamble.

### 2.2 Memory Model
- **Harvard Behavioral Memories:** Separate `imem` and `dmem`, word-aligned byte addressing (4 bytes per word, word index = `addr[31:2]`), default depth `1024` words (4 KB).
- **`imem`:** Dual combinational read (`pc` and `pc + 4`). Out-of-range reads return `NOP` (`32'h0000_0000`). Supports `INIT_HEX`.
- **`dmem`:** Combinational read (`raddr`), synchronous write (`posedge clk`, `we && !rst`), plus a dedicated combinational debug read port (`dbg_addr_i -> dbg_rdata_o`). Supports `INIT_HEX`.
- **PC Increment:** `+4` for `FETCH_WIDTH=1` (1-way), `+8` for `FETCH_WIDTH=2` (2-way) unless redirected by branch/jump.

---

## 3. Instruction Set Architecture (ISA) (LOCKED)

### 3.1 Fixed 32-bit Instruction Formats
```text
R-Type: [31:26] opcode (6) | [25:21] rd (5)        | [20:16] rs1 (5) | [15:11] rs2 (5) | [10:6] shamt (5) | [5:0] funct (6)
I-Type: [31:26] opcode (6) | [25:21] rd_or_rs2 (5) | [20:16] rs1 (5) | [15:0] imm16 (16)
J-Type: [31:26] opcode (6) | [25:0]  target26 (26)
```
- `rs1` is **ALWAYS** in bits `[20:16]`.
- In I-Type:
  - Bits `[25:21]` hold **`rd`** for `ADDI`, `MULI`, `ANDI`, `ORI`, `LOAD`.
  - Bits `[25:21]` hold **`rs2`** for `STORE`, `BEQ`, `BNE`, `BLT`, `BLE`.
  - For `BGEZ`, `rs1` is `[20:16]` and `[25:21]` is unused (`5'd0`).

### 3.2 Opcode & Funct Table

| Mnemonic | Format | Opcode | Funct | Operation / Semantics |
|---|---|---|---|---|
| `NOP` | — | `6'h00` | — | No-op (`32'h0000_0000`) |
| `ADD rd, rs1, rs2` | R | `6'h01` | `6'h00` | `rd = rs1 + rs2` |
| `SUB rd, rs1, rs2` | R | `6'h01` | `6'h01` | `rd = rs1 - rs2` |
| `AND rd, rs1, rs2` | R | `6'h01` | `6'h02` | `rd = rs1 & rs2` |
| `OR rd, rs1, rs2` | R | `6'h01` | `6'h03` | `rd = rs1 \| rs2` |
| `XOR rd, rs1, rs2` | R | `6'h01` | `6'h04` | `rd = rs1 ^ rs2` |
| `SLL rd, rs1, shamt` | R | `6'h01` | `6'h05` | `rd = rs1 << shamt` |
| `SRL rd, rs1, shamt` | R | `6'h01` | `6'h06` | `rd = rs1 >> shamt` (logical) |
| `SRA rd, rs1, shamt` | R | `6'h01` | `6'h07` | `rd = $signed(rs1) >>> shamt` (arithmetic) |
| `SLLV rd, rs1, rs2` | R | `6'h01` | `6'h08` | `rd = rs1 << rs2[4:0]` |
| `SRLV rd, rs1, rs2` | R | `6'h01` | `6'h09` | `rd = rs1 >> rs2[4:0]` (logical) |
| `MUL rd, rs1, rs2` | R | `6'h01` | `6'h0A` | `rd = (rs1 * rs2)[31:0]` (low 32 bits) |
| `FADD rd, rs1, rs2` | R | `6'h02` | `6'h00` | `rd = fp32_add(rs1, rs2)` |
| `FSUB rd, rs1, rs2` | R | `6'h02` | `6'h01` | `rd = fp32_sub(rs1, rs2)` |
| `FMUL rd, rs1, rs2` | R | `6'h02` | `6'h02` | `rd = fp32_mul(rs1, rs2)` |
| `ADDI rd, rs1, imm16` | I | `6'h08` | — | `rd = rs1 + sext(imm16)` |
| `MULI rd, rs1, imm16` | I | `6'h09` | — | `rd = (rs1 * sext(imm16))[31:0]` (low 32 bits) |
| `ANDI rd, rs1, imm16` | I | `6'h0A` | — | `rd = rs1 & zext(imm16)` |
| `ORI rd, rs1, imm16` | I | `6'h0B` | — | `rd = rs1 \| zext(imm16)` |
| `LOAD rd, imm16(rs1)` | I | `6'h10` | — | `rd = DMEM[rs1 + sext(imm16)]` |
| `STORE rs2, imm16(rs1)` | I | `6'h11` | — | `DMEM[rs1 + sext(imm16)] = rs2` |
| `BEQ rs1, rs2, label` | I | `6'h18` | — | If `rs1 == rs2`, `PC = PC + 4 + (sext(imm16) << 2)` |
| `BNE rs1, rs2, label` | I | `6'h19` | — | If `rs1 != rs2`, `PC = PC + 4 + (sext(imm16) << 2)` |
| `BLT rs1, rs2, label` | I | `6'h1A` | — | If `$signed(rs1) < $signed(rs2)`, branch |
| `BLE rs1, rs2, label` | I | `6'h1B` | — | If `$signed(rs1) <= $signed(rs2)`, branch |
| `BGEZ rs1, label` | I | `6'h1C` | — | If `$signed(rs1) >= 0`, branch |
| `JMP target26` | J | `6'h20` | — | `PC = {4'b0, target26, 2'b00}` |
| `HALT` | — | `6'h3F` | — | Drains all in-flight ops, commits in-order, asserts `halted_o = 1` |

### 3.3 Assembler Pseudo-Instructions (LOCKED)
- `MOVE rd, rs1` → `ADDI rd, rs1, 0`
- `SUBI rd, rs1, imm` → `ADDI rd, rs1, -imm`

### 3.4 Simplified IEEE-754 Binary32 FP Model (LOCKED — Bit-Exact RTL & Python ISS)
Both `rtl/fp_alu.v` (Member 2) and `scripts/golden_iss.py` (Member 3) MUST implement the exact same rules:
- **Representation:** `{sign[31], exp[30:23], frac[22:0]}` (bias = `127`).
- **Zero / Flush-to-Zero:** Any operand with `exp == 8'h00` is treated as signed zero `{sign, 31'b0}` (no subnormals).
- **Normal Numbers:** `1 <= exp <= 254`, implicit leading `1` (`{1'b1, frac[22:0]}`).
- **Rounding:** Round-toward-zero (simple bit truncation of guard/round/sticky bits).
- **Underflow:** If result exponent `<= 0` (or exact cancellation to zero), output `{result_sign, 31'h0000_0000}` (for exact `a - a`, sign is `+0` = `32'h0000_0000`).
- **Overflow:** If result exponent `>= 255`, clamp to max finite `{result_sign, 8'hFE, 23'h7FFFFF}` (no Inf/NaN).
- **Latency (`FP_LATENCY`):**
  - `FP_LATENCY = 1`: combinational execution stage (1-cycle EX latency, matches course sheet tables).
  - `FP_LATENCY = 3` (default): 3-cycle fully pipelined execution (2 internal pipeline register stages, 1 op/cycle throughput).

---

## 4. Top-Level Parameters (`rtl/cpu_top.v`) (LOCKED)

| Parameter | Legal Values | Default | Purpose |
|---|---|---|---|
| `FETCH_WIDTH` | `1`, `2` | `2` | `1` = Milestone 1 scalar baseline; `2` = 2-way superscalar |
| `POLICY` | `0`, `1`, `2` | `2` | `0` = Policy A; `1` = Policy B; `2` = Policy C |
| `NUM_INT_ALU` | `1`, `2`, `4` | `2` | Number of Integer ALU instances (`4` used for 8-inst renaming test) |
| `FP_LATENCY` | `1`, `3` | `3` | `1` = 1-cycle sheet table mode; `3` = 3-cycle pipelined FP ALU |
| `IQ_SIZE` | `8`, `16` | `16` | Policy C Issue Queue depth |
| `ROB_SIZE` | `16`, `32` | `32` | Policy C Reorder Buffer depth |
| `NUM_PREGS` | `64` | `64` | Policy C Physical Register File size (`P0..P63`) |
| `BP_MODE` | `0`, `1` | `1` | `0` = predict always not-taken; `1` = static BTFN |
| `IMEM_DEPTH` | `1024` | `1024` | Instruction memory depth in 32-bit words |
| `DMEM_DEPTH` | `1024` | `1024` | Data memory depth in 32-bit words |
| `IMEM_INIT_HEX` | string | `""` | Optional `$readmemh` file for `imem` |
| `DMEM_INIT_HEX` | string | `""` | Optional `$readmemh` file for `dmem` |
| `REG_INIT_HEX` | string | `""` | Optional `$readmemh` file for `R0..R31` / `prf[0..31]` |

---

## 5. Microarchitecture by Execution Policy

### 5.1 Policy A (`POLICY = 0`): In-Order Issue / In-Order Commit (`inorder_core.v`)
- Classic 5-stage pipeline (`IF → ID/Issue → EX → MEM → WB`) scaled to `FETCH_WIDTH` (`1` or `2`).
- Dual-issue constraints (when `FETCH_WIDTH = 2`):
  - Lane 1 issues in the same cycle as Lane 0 ONLY IF there is no intra-bundle RAW/WAW hazard (Lane 0 writes a reg read/written by Lane 1), no structural conflict (available `NUM_INT_ALU`, single FP port, single LSU port), and Lane 0 is not a branch/jump/halt.
  - Strict in-order completion/commit: younger instructions cannot overtake a multi-cycle FP op or load at WB.

### 5.2 Policy B (`POLICY = 1`): In-Order Issue / Out-of-Order Completion (`inorder_core.v`)
- Instructions still issue strictly in program order, but faster younger instructions may complete and write back ahead of slower older instructions (e.g., an integer op completing while an older 3-cycle FP op is still in flight).
- `inorder_hazard_unit.v` maintains a **Scoreboard** tracking:
  - **RAW hazards:** stall issue if `rs1` or `rs2` has a pending uncompleted producer (unless forwardable).
  - **WAW hazards:** stall issue if `rd` already has an older in-flight writer that has not written back yet.
  - **WAR hazards:** ensure no younger instruction writes a destination register before an older instruction has read it (remembering `R0` is writable and tested for WAR!).

### 5.3 Policy C (`POLICY = 2`): Out-of-Order Issue + Register Renaming + ROB (`ooo_core.v`)
1. **Rename (`rtl/rename_unit.v`):**
   - **Speculative RAT** (`32 x 6-bit`), initialized `RAT[i] = P[i]` (`0..31`).
   - **Committed RRAT** (`32 x 6-bit`), updated strictly in-order at ROB commit.
   - **Free List** (`32` free physical registers initially: `P32..P63`), 2-wide alloc at dispatch, 2-wide reclaim (`old_pd`) at commit.
   - **4-Entry Branch Checkpoint Table:** snapshots Speculative RAT + Free List head when a conditional branch renames; restores in **1 cycle** on branch misprediction.
   - Handles intra-bundle RAW & WAW between Lane 0 and Lane 1 in the same rename cycle.
2. **Physical Register File (`rtl/prf.v`):**
   - `64 x 32-bit` data array + 64-bit `ready` bit vector (`P0..P31` ready=1 at reset and loaded from `REG_INIT_HEX`; `P32..P63` ready=0).
   - Flattened multi-read and multi-write (CDB) buses with same-cycle CDB bypass.
3. **Issue Queue (`rtl/issue_queue.v`):**
   - `IQ_SIZE` (`8` or `16`) entries, 2-wide dispatch, CDB tag wakeup every cycle.
   - **Oldest-first** selection issuing up to `NUM_INT_ALU` Int/Branch ops + `1` FP op + `1` LSU op per cycle.
4. **In-Order LSQ & Store Buffer (`rtl/lsq.v`):**
   - Tracks LOADs and STOREs in program order (`LSQ_SIZE = 16`).
   - Enforces store-to-load ordering (wait on unresolved older store addresses; forward or wait on address match).
   - Commits STOREs to `dmem` **strictly at ROB head** so speculative stores never corrupt memory.
5. **Reorder Buffer (`rtl/rob.v`):**
   - `ROB_SIZE` (`16` or `32`) circular buffer, 2-wide allocation, CDB completion marking, 2-wide in-order retirement.
   - Asserts `halted_o` when `HALT` reaches ROB head and retires.
   - Rolls back tail on branch misprediction (`recover_valid_i`, `recover_rob_idx_i`).

---

## 6. Packed Bus Contracts (`rtl/cpu_defs.vh`)

### 6.1 Decoded Micro-Op (`UOP_W = 130` bits)
| Bits | Field | Width | Description |
|---|---|---|---|
| `[0]` | `valid` | 1 | `1` if valid instruction, `0` if bubble |
| `[32:1]` | `pc` | 32 | Instruction PC |
| `[35:33]` | `fu_type` | 3 | `FU_NONE/INT/FP/LSU/BR/SYS` |
| `[39:36]` | `alu_op` | 4 | `INT_OP_*` / `FP_OP_*` / `LSU_OP_*` / `BR_OP_*` |
| `[44:40]` | `rd` | 5 | Architectural destination register (`0..31`) |
| `[49:45]` | `rs1` | 5 | Architectural source 1 register (`0..31`) |
| `[54:50]` | `rs2` | 5 | Architectural source 2 register (`0..31`) |
| `[55]` | `rd_valid` | 1 | `1` if instruction writes `rd` (independent of `rd==0`!) |
| `[56]` | `rs1_valid` | 1 | `1` if instruction reads `rs1` |
| `[57]` | `rs2_valid` | 1 | `1` if instruction reads `rs2` |
| `[58]` | `use_imm` | 1 | `1` if operand B comes from `imm` instead of `rs2` |
| `[90:59]` | `imm` | 32 | Extended immediate, shamt, or precomputed branch/jump target |
| `[91]` | `is_load` | 1 | `1` for `LOAD` |
| `[92]` | `is_store` | 1 | `1` for `STORE` |
| `[93]` | `is_branch` | 1 | `1` for conditional branch (`BEQ`–`BGEZ`) |
| `[94]` | `is_jump` | 1 | `1` for unconditional `JMP` |
| `[95]` | `is_fp` | 1 | `1` for FP op (`FADD`/`FSUB`/`FMUL`) |
| `[96]` | `is_halt` | 1 | `1` for `HALT` |
| `[97]` | `pred_taken` | 1 | Branch predictor predicted taken |
| `[129:98]` | `pred_target` | 32 | Branch predictor predicted target PC |

### 6.2 Common Data Bus (`CDB_W = 80` bits, `NUM_CDB = NUM_INT_ALU + 2`)
| Bits | Field | Width | Description |
|---|---|---|---|
| `[0]` | `valid` | 1 | Active broadcast this cycle |
| `[6:1]` | `pd` | 6 | Physical destination register |
| `[7]` | `rd_valid` | 1 | Writes `PRF[pd]` |
| `[12:8]` | `rob_idx` | 5 | Completing ROB index |
| `[44:13]` | `value` | 32 | Result data |
| `[45]` | `mispred` | 1 | `1` if branch mispredicted |
| `[77:46]` | `redirect_pc` | 32 | Corrected next PC on mispredict |
| `[79:78]` | `ckpt_id` | 2 | Checkpoint ID for 1-cycle RAT recovery |

---

## 7. Hardware Performance Counters (`rtl/perf_counters.v`)

All 8 counters are 32-bit unsigned registers, reset to `0` on synchronous `rst`, increment each active cycle while `!halted_i`, and freeze immediately once `halted_i == 1`:
1. `total_cycles`
2. `committed_insts` (`+0`, `+1`, or `+2` per cycle)
3. `stall_data_cycles`
4. `stall_struct_cycles`
5. `stall_branch_cycles`
6. `fu_int_active_cycles`
7. `fu_fp_active_cycles`
8. `fu_lsu_active_cycles`

Derived metrics computed by `scripts/plot_results.py`:
- `IPC = committed_insts / total_cycles`
- `CPI = total_cycles / committed_insts`
- `FU Utilization = fu_*_active_cycles / total_cycles`

---

## 8. Mandatory Benchmark & Verification Programs (VERBATIM — Member 3)

### Program 1 — 12-Instruction Dependency Test (`programs/prog1_dep_12inst.asm`)
Uses `REG_INIT_HEX` so instruction count is exact (12 ops + `HALT`) with no setup preamble:
```text
 1: R4  = R4  + R7        (ADD  R4,  R4,  R7)
 2: R5  = R14 f+ R11      (FADD R5,  R14, R11)
 3: R2  = R4  * 2         (MULI R2,  R4,  2)
 4: R0  = R2  - 3         (SUBI R0,  R2,  3)    // writes R0!
 5: R10 = R5  f+ R7       (FADD R10, R5,  R7)   // shares R7 across int & FP!
 6: R3  = R4  - 5         (SUBI R3,  R4,  5)
 7: R15 = R3  + R1        (ADD  R15, R3,  R1)
 8: R12 = R10 f* R5       (FMUL R12, R10, R5)
 9: R16 = R15 + R9        (ADD  R16, R15, R9)
10: R6  = R16 + R9        (ADD  R6,  R16, R9)
11: R8  = R14 + 8         (ADDI R8,  R14, 8)    // shares R14 across FP & int!
12: R20 = R8  - 1         (SUBI R20, R8,  1)
```

### Program 2 — 8-Instruction Renaming Test (`programs/prog2_rename_8inst.asm`)
Tested with `NUM_INT_ALU = 2` and `NUM_INT_ALU = 4` (uses `REG_INIT_HEX`, exercises WAW on `R7` and WAR on `R0`):
```text
 1: R5  = R1  + 3         (ADDI R5,  R1,  3)
 2: R7  = R5  + 1         (ADDI R7,  R5,  1)
 3: R8  = R0  + R7        (ADD  R8,  R0,  R7)   // reads R0 (WAR with inst 8!)
 4: R7  = R3  * 2         (MULI R7,  R3,  2)    // WAW on R7 with inst 2!
 5: R11 = R1  + 7         (ADDI R11, R1,  7)
 6: R12 = R11 + R10       (ADD  R12, R11, R10)
 7: R6  = R12 + R7        (ADD  R6,  R12, R7)
 8: R0  = R2  + 66        (ADDI R0,  R2,  66)   // writes R0 (WAR with inst 3!)
```

### Program 3 — Bubble-Sort Inner Loop (Slide 21, `programs/prog3_bubblesort.asm`)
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
```

### Program 4 — Array Loop (`x[i] = x[i] + s`, 64+ elements)
- `programs/prog4_array_x1.asm`: plain scalar loop over 64+ elements.
- `programs/prog4_array_x2.asm`: loop unrolled ×2.
- `programs/prog4_array_x4.asm`: loop unrolled ×4.

### Directed & Random Verification Suites (Member 3)
- `programs/directed/test01..10.asm`: 10+ directed tests covering ALU ops, `R0` writability & WAR, RAW/WAW/WAR hazards, load-use & store-to-load forwarding, FP add/sub/mul edge cases, branches (taken/not-taken/mispredict/BTFN), `JMP`, and `HALT` pipeline draining.
- `scripts/gen_random.py` + `scripts/run_regression.py`: random legal program generator checked bit-for-bit against `scripts/golden_iss.py` across all 3 policies (`POLICY = 0, 1, 2`).
