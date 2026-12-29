# Member 2 AI Task Sheet — Execution Units & Behavioral Memories

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m2-exec-mem`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m2-exec-mem` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `rtl/int_alu.v`
  - `rtl/fp_alu.v`
  - `rtl/lsu.v`
  - `rtl/imem.v`
  - `rtl/dmem.v`
  - `tb/unit/tb_exec_mem.v` (create this unit testbench)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh`.
  - **DO NOT** modify the locked module names, parameter names, or port lists in your 5 RTL files.
  - **DO NOT** edit any file owned by Members 1 or 3–6.

---

## 2. Global Coding Rules (Verilog-2005)

- Must compile cleanly with `iverilog -g2005 -Wall -I rtl`.
- **No SystemVerilog:** no `logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, or unpacked array ports.
- Every sequential block must use `always @(posedge clk)` with **synchronous active-high reset** `if (rst)`.

---

## 3. Exact Module Contracts & Behavioral Requirements

### 3.1 `rtl/imem.v`
- **Parameters:** `DEPTH = 1024`, `INIT_HEX = ""`.
- **Locked Ports:** `addr0_i`, `addr1_i` → `rdata0_o`, `rdata1_o`.
- **Behavior:**
  - Internal `reg [31:0] mem [0:DEPTH-1];`.
  - Initialize all entries to `NOP_INST` (`32'h0000_0000`) in an `initial` block, then if `INIT_HEX != ""` run `$readmemh(INIT_HEX, mem);`.
  - Dual combinational word-aligned read: `idx0 = addr0_i[31:2]`, `idx1 = addr1_i[31:2]`. If `idx < DEPTH`, return `mem[idx]`; else return `NOP_INST`.

### 3.2 `rtl/dmem.v`
- **Parameters:** `DEPTH = 1024`, `INIT_HEX = ""`.
- **Locked Ports:** `clk`, `rst`, `re_i`, `raddr_i` → `rdata_o`, `we_i`, `waddr_i`, `wdata_i`, `dbg_addr_i` → `dbg_rdata_o`.
- **Behavior:**
  - Internal `reg [31:0] mem [0:DEPTH-1];`.
  - On synchronous `rst` (and in `initial`), zero `mem[0..DEPTH-1]` and if `INIT_HEX != ""` call `$readmemh(INIT_HEX, mem);`.
  - Combinational read: `rdata_o = (re_i && (raddr_i[31:2] < DEPTH)) ? mem[raddr_i[31:2]] : 32'h0`.
  - Combinational debug read: `dbg_rdata_o = (dbg_addr_i[31:2] < DEPTH) ? mem[dbg_addr_i[31:2]] : 32'h0`.
  - Synchronous write on `posedge clk`: if `!rst && we_i && (waddr_i[31:2] < DEPTH)`, `mem[waddr_i[31:2]] <= wdata_i;`.

### 3.3 `rtl/int_alu.v`
- **Locked Ports:** `is_branch_i`, `alu_op_i [`ALU_OP_W-1:0]`, `op_a_i [31:0]`, `op_b_i [31:0]` → `result_o [31:0]`, `branch_taken_o`.
- **Behavior (purely combinational):**
  - When `is_branch_i == 0`: `branch_taken_o = 1'b0`, compute `result_o` from `alu_op_i`:
    - `INT_OP_ADD`:  `op_a_i + op_b_i`
    - `INT_OP_SUB`:  `op_a_i - op_b_i`
    - `INT_OP_AND`:  `op_a_i & op_b_i`
    - `INT_OP_OR`:   `op_a_i | op_b_i`
    - `INT_OP_XOR`:  `op_a_i ^ op_b_i`
    - `INT_OP_SLL`:  `op_a_i << op_b_i[4:0]`
    - `INT_OP_SRL`:  `op_a_i >> op_b_i[4:0]`
    - `INT_OP_SRA`:  `$signed(op_a_i) >>> op_b_i[4:0]`
    - `INT_OP_SLLV`: `op_a_i << op_b_i[4:0]`
    - `INT_OP_SRLV`: `op_a_i >> op_b_i[4:0]`
    - `INT_OP_MUL`:  `(op_a_i * op_b_i)` (low 32 bits)
  - When `is_branch_i == 1`: `result_o = 32'h0`, compute `branch_taken_o` from `alu_op_i`:
    - `BR_OP_BEQ`:  `op_a_i == op_b_i`
    - `BR_OP_BNE`:  `op_a_i != op_b_i`
    - `BR_OP_BLT`:  `$signed(op_a_i) <  $signed(op_b_i)`
    - `BR_OP_BLE`:  `$signed(op_a_i) <= $signed(op_b_i)`
    - `BR_OP_BGEZ`: `$signed(op_a_i) >= 0`
    - `BR_OP_JMP`:  `1'b1`

### 3.4 `rtl/fp_alu.v` (CRITICAL: Coordinate bit-exact edge cases with Member 3!)
- **Parameter:** `FP_LATENCY = 3` (must support `1` and `3`, or any `>= 1`).
- **Locked Ports:** `clk`, `rst`, `flush_i`, `stall_i`, `valid_i`, `fp_op_i`, `op_a_i`, `op_b_i`, `tag_i [`TAG_W-1:0]` → `valid_o`, `result_o`, `tag_o`.
- **Simplified IEEE-754 Binary32 Specification (LOCKED — MUST match Member 3's `scripts/golden_iss.py` bit-for-bit):**
  - Unpack `{s, e[7:0], f[22:0]}`. If `e == 8'h00`, treat operand as signed zero (`is_zero = 1`).
  - Normal mantissa is 24 bits: `{1'b1, f[22:0]}`.
  - **`FP_OP_ADD` / `FP_OP_SUB`:**
    - For `FSUB`, flip `op_b`'s sign bit (`sb_eff = ~sb`) and run `FADD`.
    - Exact cancellation (`a - a`) returns `+0` (`32'h0000_0000`). **Coordinate exact signed-zero rules with Member 3 so RTL and Python match bit-for-bit.**
    - Align smaller-exponent mantissa right by `exp_diff = big_e - small_e` (if `exp_diff >= 25`, smaller mantissa shifts to `0`).
    - Same effective signs: add 24-bit mantissas → 25-bit sum; if bit 24 is `1`, shift right by 1 (truncate LSB) and `exp = exp + 1`.
    - Opposite effective signs: subtract smaller aligned mantissa from larger; if difference is `0`, return `+0` (`32'h0000_0000`); else normalize left by leading-zero count `lzc` and `exp = exp - lzc`.
    - Underflow (`exp <= 0` → `FP_ZERO(res_sign)`), overflow (`exp >= 255` → `FP_MAX_FINITE(res_sign)`).
    - Round-toward-zero (simple truncation of bits below bit 0 of the 23-bit fraction).
  - **`FP_OP_MUL`:**
    - `res_sign = sa ^ sb`.
    - If either operand has `exp == 0` → return `FP_ZERO(res_sign)`.
    - `prod[47:0] = ma * mb` (24-bit × 24-bit).
    - `exp_sum = ea + eb - 127`.
    - If `prod[47] == 1`: `frac = prod[46:24]` (truncation), `exp_res = exp_sum + 1`.
    - Else (`prod[46] == 1`): `frac = prod[45:23]` (truncation), `exp_res = exp_sum`.
    - Underflow (`exp_res <= 0` → `FP_ZERO(res_sign)`), overflow (`exp_res >= 255` → `FP_MAX_FINITE(res_sign)`).
- **Pipeline Latency Contract:**
  - `generate if (FP_LATENCY <= 1)`: combinational output (`valid_o = valid_i`, `result_o = comb_res`, `tag_o = tag_i`).
  - `else`: `(FP_LATENCY - 1)` register stages shifting `{valid, result, tag}` on `posedge clk` when `!stall_i`; cleared on `rst || flush_i`. Accepts 1 new FP op every cycle!

### 3.5 `rtl/lsu.v`
- **Locked Ports:** `clk`, `rst`, `valid_i`, `is_store_i`, `base_val_i`, `offset_i`, `store_data_i`, `tag_i` → `eff_addr_o`, `dmem_*`, `resp_valid_o`, `load_data_o`, `tag_o`.
- **Behavior:**
  - `eff_addr_o = base_val_i + offset_i` (combinational).
  - `dmem_re_o = valid_i && !is_store_i`, `dmem_raddr_o = eff_addr_o`.
  - `dmem_we_o = valid_i && is_store_i`, `dmem_waddr_o = eff_addr_o`, `dmem_wdata_o = store_data_i`.
  - `resp_valid_o = valid_i`, `load_data_o = dmem_rdata_i`, `tag_o = tag_i`.

---

## 4. Required Unit Testbench & Acceptance Criteria

Create **`tb/unit/tb_exec_mem.v`** (run with `make test_exec_mem`, dumps `build/tb_exec_mem.vcd`, self-checking):
1. **`int_alu`:** Test all 11 ALU ops (including negative `SRA`, `MUL` low-32 truncation, `SLLV`/`SRLV` shift mask) and all 6 branch ops (`BEQ`, `BNE`, signed `BLT`, signed `BLE` with negative numbers, `BGEZ` at `-1, 0, +1`, `JMP`).
2. **`fp_alu`:** Test BOTH `FP_LATENCY = 1` and `FP_LATENCY = 3`:
   - Positive/negative `FADD`, `FSUB`, `FMUL`, exact cancellation (`x - x = 0`), signed zeros, underflow → `0`, overflow → `{sign, 8'hFE, 23'h7FFFFF}`.
   - Back-to-back pipelined throughput (3 consecutive ops on cycles 0, 1, 2) + `flush_i` clearing in-flight ops + `stall_i` freezing pipeline + `tag_i -> tag_o` integrity.
   - Cross-check >= 20 test vectors bit-for-bit with Member 3's `scripts/golden_iss.py` FP model.
3. **`imem`, `dmem`, `lsu`:** Verify dual `imem` read, out-of-bounds returns `NOP`, `dmem` write/read + debug read + `rst` reload, and `lsu` address calc + load/store round-trip.

---

## 5. Merge Wave & Milestone Order

- **Wave 1 (YOUR PRIMARY DEADLINE):** Deliver `imem.v`, `dmem.v`, `int_alu.v`, `lsu.v`, `fp_alu.v` (`FP_LATENCY=1` and `3`), and `tb/unit/tb_exec_mem.v`. Pass `make lint` and `make test_exec_mem` and merge PR to `main` alongside Members 1 & 3!
- **Waves 2–4:** Verify bit-exact FP & ALU parity across Member 4's Policy A/B core, Members 5 & 6's Policy C core, and Member 3's random regression suite.

---

## 6. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m2-exec-mem
# ... implement rtl/int_alu.v, rtl/fp_alu.v, rtl/lsu.v, rtl/imem.v, rtl/dmem.v, tb/unit/tb_exec_mem.v ...
make lint
make test_exec_mem
git status   # verify ONLY your 6 owned files are modified/added
git add rtl/int_alu.v rtl/fp_alu.v rtl/lsu.v rtl/imem.v rtl/dmem.v tb/unit/tb_exec_mem.v
git commit -m "feat(exec-mem): implement ALU, pipelined FP ALU, LSU, IMEM, DMEM and unit tests"
git push -u origin feat/m2-exec-mem
```
Open a Pull Request targeting `main`, confirm CI is green, and request peer review.
