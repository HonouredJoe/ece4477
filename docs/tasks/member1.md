# Member 1 AI Task Sheet — Frontend, Perf Counters & Top Integration

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m1-frontend`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m1-frontend` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `rtl/fetch_unit.v`
  - `rtl/branch_pred.v`
  - `rtl/decoder.v`
  - `rtl/perf_counters.v`
  - `rtl/cpu_top.v`
  - `tb/unit/tb_frontend.v` (create this unit testbench)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh`.
  - **DO NOT** modify the locked module names, parameter names, or port lists in `rtl/fetch_unit.v`, `rtl/branch_pred.v`, `rtl/decoder.v`, `rtl/perf_counters.v`, or `rtl/cpu_top.v`.
  - **DO NOT** edit any file owned by Members 2–6.

---

## 2. Global Coding Rules (Verilog-2005)

- Must compile cleanly with `iverilog -g2005 -Wall -I rtl`.
- **No SystemVerilog:** no `logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, or unpacked array ports.
- Every sequential block must use `always @(posedge clk)` with **synchronous active-high reset** `if (rst)`.
- **`R0` IS WRITABLE!** Never suppress `rd_valid` when `rd == 5'd0`.

---

## 3. Exact Module Contracts & Behavioral Requirements

### 3.1 `rtl/branch_pred.v`
- **Parameter:** `BP_MODE = `BP_STATIC_BTFN` (`0` = always not-taken, `1` = static BTFN).
- **Locked Ports:** `clk`, `rst`, slot 0 query (`valid0_i`, `pc0_i`, `inst0_i` → `pred_taken0_o`, `pred_target0_o`, `is_ctrl0_o`), slot 1 query (`valid1_i`, `pc1_i`, `inst1_i` → `pred_taken1_o`, `pred_target1_o`, `is_ctrl1_o`), resolution update (`upd_valid_i`, `upd_pc_i`, `upd_taken_i`, `upd_target_i`).
- **Behavior (combinational query per lane):**
  - Inspect `opcode = `INST_OPCODE(inst)`.
  - **Unconditional `OP_JMP` (`6'h20`):** `is_ctrl = valid`, `pred_taken = valid`, `pred_target = {4'b0, `INST_TARGET26(inst), 2'b00}` (taken in BOTH `BP_MODE = 0` and `BP_MODE = 1`).
  - **Conditional branches (`OP_BEQ`, `OP_BNE`, `OP_BLT`, `OP_BLE`, `OP_BGEZ`):**
    - `is_ctrl = valid`.
    - `imm16 = `INST_IMM16(inst)`; `target = pc + 32'd4 + (`SEXT16(imm16) << 2)`.
    - If `BP_MODE == 0` (`BP_ALWAYS_NT`): `pred_taken = 1'b0`, `pred_target = pc + 32'd4`.
    - If `BP_MODE == 1` (`BP_STATIC_BTFN`): `pred_taken = valid && imm16[15]` (backward offset `< 0` predicted taken; forward `>= 0` predicted not-taken); `pred_target = pred_taken ? target : (pc + 32'd4)`.
  - **All other instructions:** `is_ctrl = 1'b0`, `pred_taken = 1'b0`, `pred_target = pc + 32'd4`.

### 3.2 `rtl/fetch_unit.v`
- **Parameter:** `FETCH_WIDTH = 2` (`1` = scalar 1-way, `2` = 2-way superscalar).
- **Locked Ports:** `clk`, `rst`, `stall_i`, `flush_i`, `redirect_valid_i`, `redirect_pc_i`, `halt_fetch_i`, `imem_addr0_o`, `imem_addr1_o`, `imem_rdata0_i`, `imem_rdata1_i`, `bp_*` (slot 0 & 1), registered IF/ID outputs `f0_*` & `f1_*`.
- **Behavior:**
  - `pc_q` resets to `32'h0000_0000`; IF/ID pipeline registers reset to `valid = 0`, `inst = `NOP_INST`.
  - Combinational outputs to `imem` and `branch_pred`:
    - `imem_addr0_o = pc_q`, `imem_addr1_o = pc_q + 32'd4`.
    - `bp_valid0_o = !halt_fetch_i`, `bp_pc0_o = pc_q`, `bp_inst0_o = imem_rdata0_i`.
    - `bp_valid1_o = (FETCH_WIDTH == 2) && !halt_fetch_i`, `bp_pc1_o = pc_q + 32'd4`, `bp_inst1_o = imem_rdata1_i`.
  - **Priority on `posedge clk`:**
    1. `rst`: reset `pc_q <= 32'h0`, invalidate `f0` and `f1`.
    2. `redirect_valid_i`: `pc_q <= redirect_pc_i`, invalidate `f0` and `f1` (highest priority — overrides `stall_i` and `halt_fetch_i`!).
    3. `flush_i`: invalidate `f0` and `f1`, hold `pc_q`.
    4. `stall_i`: hold `pc_q`, `f0_*`, and `f1_*` unchanged!
    5. `halt_fetch_i`: stop fetching new instructions — output bubbles (`f0_valid_o <= 0`, `f1_valid_o <= 0`), hold `pc_q`.
    6. Normal fetch:
       - Latch slot 0 (`f0_valid <= 1`, `f0_pc <= pc_q`, `f0_inst <= imem_rdata0_i`, `f0_pred_taken <= bp_pred_taken0_i`, `f0_pred_target <= bp_pred_target0_i`).
       - If `FETCH_WIDTH == 1`: `f1_valid <= 0`; `pc_q <= bp_pred_taken0_i ? bp_pred_target0_i : (pc_q + 32'd4)`.
       - If `FETCH_WIDTH == 2`:
         - If `bp_pred_taken0_i` is `1` (or slot 0 is `OP_HALT`): **squash slot 1** (`f1_valid <= 0`) and set `pc_q <= bp_pred_taken0_i ? bp_pred_target0_i : (pc_q + 32'd4)`.
         - Else: latch slot 1 (`f1_valid <= 1`, `f1_pc <= pc_q + 32'd4`, `f1_inst <= imem_rdata1_i`, `f1_pred_taken <= bp_pred_taken1_i`, `f1_pred_target <= bp_pred_target1_i`) and set `pc_q <= bp_pred_taken1_i ? bp_pred_target1_i : (pc_q + 32'd8)`.

### 3.3 `rtl/decoder.v`
- **Locked Ports:** `valid_i`, `pc_i`, `inst_i`, `pred_taken_i`, `pred_target_i` → `uop_o [`UOP_W-1:0]`, `illegal_inst_o`.
- **Behavior (purely combinational):**
  - Pack every field into `uop_o` strictly according to the bit ranges in `rtl/cpu_defs.vh` (`UOP_VALID_BIT` .. `UOP_PRED_TARGET_RNG`).
  - When `valid_i == 0`: output `uop_o = 0`, `illegal_inst_o = 0`.
  - Decode every ISA instruction accurately:
    - `OP_NOP` (`6'h00`): `fu_type = FU_NONE`, all `*_valid = 0`.
    - `OP_ALU_R` (`6'h01`): `fu_type = FU_INT`, `rd = [25:21]`, `rs1 = [20:16]`, `rs2 = [15:11]`, `rd_valid = 1`, `rs1_valid = 1`:
      - For `FUNCT_SLL/SRL/SRA`: `rs2_valid = 0`, `use_imm = 1`, `imm = {27'b0, shamt}`.
      - For `FUNCT_ADD/SUB/AND/OR/XOR/SLLV/SRLV/MUL`: `rs2_valid = 1`, `use_imm = 0`, `imm = 0`.
      - Map `funct` to `INT_OP_*`; unknown `funct` asserts `illegal_inst_o = 1`.
    - `OP_FP_R` (`6'h02`): `fu_type = FU_FP`, `is_fp = 1`, `rd = [25:21]`, `rs1 = [20:16]`, `rs2 = [15:11]`, `rd_valid = 1`, `rs1_valid = 1`, `rs2_valid = 1`. Map `FUNCT_FADD/FSUB/FMUL` to `FP_OP_ADD/SUB/MUL`.
    - `OP_ADDI` (`6'h08`) → `FU_INT`, `INT_OP_ADD`, `rd=[25:21]`, `rs1=[20:16]`, `rd_valid=1`, `rs1_valid=1`, `rs2_valid=0`, `use_imm=1`, `imm = SEXT16(imm16)`.
    - `OP_MULI` (`6'h09`) → `FU_INT`, `INT_OP_MUL`, same as `ADDI` with `SEXT16(imm16)`.
    - `OP_ANDI` (`6'h0A`) → `FU_INT`, `INT_OP_AND`, same as `ADDI` with **`ZEXT16(imm16)`**.
    - `OP_ORI`  (`6'h0B`) → `FU_INT`, `INT_OP_OR`, same as `ADDI` with **`ZEXT16(imm16)`**.
    - `OP_LOAD` (`6'h10`) → `FU_LSU`, `LSU_OP_LOAD`, `is_load=1`, `rd=[25:21]`, `rs1=[20:16]`, `rd_valid=1`, `rs1_valid=1`, `rs2_valid=0`, `use_imm=1`, `imm = SEXT16(imm16)`.
    - `OP_STORE` (`6'h11`) → `FU_LSU`, `LSU_OP_STORE`, `is_store=1`, `rs2=[25:21]`, `rs1=[20:16]`, `rd_valid=0`, `rs1_valid=1`, `rs2_valid=1`, `use_imm=1`, `imm = SEXT16(imm16)`.
    - `OP_BEQ/BNE/BLT/BLE` (`6'h18..6'h1B`) → `FU_BR`, `BR_OP_*`, `is_branch=1`, `rs2=[25:21]`, `rs1=[20:16]`, `rd_valid=0`, `rs1_valid=1`, `rs2_valid=1`, `imm = pc_i + 32'd4 + (SEXT16(imm16) << 2)`.
    - `OP_BGEZ` (`6'h1C`) → `FU_BR`, `BR_OP_BGEZ`, `is_branch=1`, `rs1=[20:16]`, `rd_valid=0`, `rs1_valid=1`, `rs2_valid=0`, `imm = pc_i + 32'd4 + (SEXT16(imm16) << 2)`.
    - `OP_JMP` (`6'h20`) → `FU_BR`, `BR_OP_JMP`, `is_jump=1`, `rd_valid=0`, `rs1_valid=0`, `rs2_valid=0`, `imm = {4'b0, target26, 2'b00}`.
    - `OP_HALT` (`6'h3F`) → `FU_SYS`, `is_halt=1`, all reg valids `0`.
    - Any unrecognized opcode asserts `illegal_inst_o = 1` and outputs `FU_NONE`.

### 3.4 `rtl/perf_counters.v`
- **Locked Ports:** `clk`, `rst`, `halted_i`, `commit_cnt_i [1:0]`, `stall_data_i`, `stall_struct_i`, `stall_branch_i`, `fu_int_active_i`, `fu_fp_active_i`, `fu_lsu_active_i` → 8 × 32-bit counter outputs.
- **Behavior:**
  - On synchronous `rst`: clear all 8 counters to `32'd0`.
  - When `!rst && !halted_i`:
    - `total_cycles_o <= total_cycles_o + 32'd1`
    - `committed_insts_o <= committed_insts_o + {30'd0, commit_cnt_i}`
    - `stall_data_cycles_o <= stall_data_cycles_o + {31'd0, stall_data_i}`
    - `stall_struct_cycles_o <= stall_struct_cycles_o + {31'd0, stall_struct_i}`
    - `stall_branch_cycles_o <= stall_branch_cycles_o + {31'd0, stall_branch_i}`
    - `fu_int_active_cycles_o <= fu_int_active_cycles_o + {31'd0, fu_int_active_i}`
    - `fu_fp_active_cycles_o <= fu_fp_active_cycles_o + {31'd0, fu_fp_active_i}`
    - `fu_lsu_active_cycles_o <= fu_lsu_active_cycles_o + {31'd0, fu_lsu_active_i}`
  - Once `halted_i == 1'b1`: **freeze** all 8 counters permanently until the next `rst`.

### 3.5 `rtl/cpu_top.v`
- Already contains the locked structural skeleton wiring `imem`, `dmem`, `branch_pred`, `fetch_unit`, 2× `decoder`, `inorder_core`/`ooo_core` (selected via `POLICY`), and `perf_counters`.
- Maintain clean top-level integration across Waves 1–4, keep all parameters (`FETCH_WIDTH`, `POLICY`, `NUM_INT_ALU`, `FP_LATENCY`, `IQ_SIZE`, `ROB_SIZE`, `NUM_PREGS`, `BP_MODE`, `IMEM_*`, `DMEM_*`, `REG_INIT_HEX`) intact, and optionally add non-synthesizable simulation warning prints on `illegal0`/`illegal1` (guarded by `// synthesis translate_off`).

---

## 4. Required Unit Testbench & Acceptance Criteria

Create **`tb/unit/tb_frontend.v`** (run with `make test_frontend`, dumps `build/tb_frontend.vcd`, self-checking with `PASS`/fatal error count):
1. **Decoder Exhaustive Check:** Test every opcode & funct code (`NOP`, all 11 `OP_ALU_R`, all 3 `OP_FP_R`, `ADDI`, `MULI`, `ANDI`, `ORI`, `LOAD`, `STORE`, `BEQ`–`BGEZ`, `JMP`, `HALT`, illegal opcode). Verify `rd_valid == 1` when `rd == 5'd0`! Verify `rs2 == [25:21]` for `STORE` & `BEQ..BLE`. Verify sign vs zero extension.
2. **Branch Predictor Check:** Test `BP_MODE = 0` and `BP_MODE = 1` (backward vs forward branches, `JMP` always taken, exact target).
3. **Fetch Unit Check:** Test `FETCH_WIDTH = 1` (`+4`) and `FETCH_WIDTH = 2` (`+8`), stall holding PC and outputs, slot-0 taken branch squashing slot 1, slot-1 taken branch redirecting next PC, redirect overriding stall, and `halt_fetch_i`.
4. **Performance Counters Check:** Verify synchronous reset, `+0/+1/+2` commit counting, all 3 stall counters, all 3 FU active counters, and counter freeze upon `halted_i == 1`.

---

## 5. Merge Wave & Milestone Order

- **Wave 1 (YOUR PRIMARY DEADLINE):** Complete `branch_pred.v`, `fetch_unit.v`, `decoder.v`, `perf_counters.v`, `cpu_top.v`, and `tb/unit/tb_frontend.v`. Pass `make lint` and `make test_frontend` and merge PR to `main` alongside Members 2 & 3!
- **Wave 2 (Milestones 1 & 2):** Support Member 4's integration of `inorder_core` (Policy A scalar, 2-way, Policy B).
- **Wave 3 (Milestone 3):** Support Members 5 & 6 integrating Policy C (`ooo_core`) into `cpu_top`.
- **Wave 4 (Milestone 4):** Assist with final benchmark runs, waveforms, and report.

---

## 6. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m1-frontend
# ... implement rtl/branch_pred.v, rtl/fetch_unit.v, rtl/decoder.v, rtl/perf_counters.v, rtl/cpu_top.v, tb/unit/tb_frontend.v ...
make lint
make test_frontend
git status   # verify ONLY your 6 owned files are modified/added
git add rtl/branch_pred.v rtl/fetch_unit.v rtl/decoder.v rtl/perf_counters.v rtl/cpu_top.v tb/unit/tb_frontend.v
git commit -m "feat(frontend): implement fetch, branch_pred, decoder, perf_counters and unit tests"
git push -u origin feat/m1-frontend
```
Open a Pull Request on GitHub targeting `main`, confirm GitHub Actions CI is green, and request review from a teammate.
