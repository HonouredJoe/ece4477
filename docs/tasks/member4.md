# Member 4 AI Task Sheet — In-Order & Scoreboard Core (Policies A & B)

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m4-inorder-core`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m4-inorder-core` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `rtl/regfile_arch.v`
  - `rtl/inorder_hazard_unit.v`
  - `rtl/inorder_core.v`
  - `tb/unit/tb_inorder_core.v` (create this unit testbench)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh`.
  - **DO NOT** modify the locked module names, parameter names, or port lists in `rtl/regfile_arch.v`, `rtl/inorder_hazard_unit.v`, or `rtl/inorder_core.v`.
  - **DO NOT** edit any file owned by Members 1, 2, 3, 5, or 6.

---

## 2. Global Coding Rules (Verilog-2005)

- Must compile cleanly with `iverilog -g2005 -Wall -I rtl`.
- **No SystemVerilog:** no `logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, or unpacked array ports.
- Every sequential block uses `always @(posedge clk)` with **synchronous active-high reset** `if (rst)`.
- **CRITICAL: `R0` IS WRITABLE!** Never mask write enables, forwarding comparisons, or scoreboard checks with `(reg != 5'd0)`. Always gate strictly on `rd_valid`, `rs1_valid`, `rs2_valid`.

---

## 3. Exact Module Contracts & Behavioral Requirements

### 3.1 `rtl/regfile_arch.v`
- **Parameter:** `REG_INIT_HEX = ""`.
- **Locked Ports:** `clk`, `rst`, 4 read ports (`raddr0..3_i -> rdata0..3_o`), 2 write ports (`we0_i/waddr0_i/wdata0_i`, `we1_i/waddr1_i/wdata1_i`), debug read (`dbg_raddr_i -> dbg_rdata_o`).
- **Behavior:**
  - `reg [31:0] regs [0:31];` — **ALL 32 registers `R0..R31` are writable!**
  - On synchronous `rst`: zero `regs[0..31]`, then if `REG_INIT_HEX != ""` run `$readmemh(REG_INIT_HEX, regs);`.
  - On `posedge clk` (when `!rst`): apply `we0_i` then `we1_i` so if both write the same `waddr` in the same cycle, **port 1 (younger instruction) wins**.
  - **Same-cycle WB-to-ID bypass:** combinational reads check `we1_i && (waddr1_i == raddr)` first, then `we0_i && (waddr0_i == raddr)`, else `regs[raddr]`.

### 3.2 `rtl/inorder_hazard_unit.v`
- **Parameters:** `FETCH_WIDTH = 2`, `POLICY = `POLICY_A`, `NUM_INT_ALU = 2`, `FP_LATENCY = 3`.
- **Locked Ports:** see `rtl/inorder_hazard_unit.v` stub (DO NOT change).
- **Behavior:**
  - **Policy A (`POLICY == `POLICY_A` = 0): In-Order Issue / In-Order Commit:**
    - `FETCH_WIDTH == 1`: `issue1_ok_o = 1'b0`. Issue lane 0 unless stalled by load-use RAW hazard, multi-cycle FP RAW hazard, or in-order commit constraint (younger op may not overtake a multi-cycle FP op in flight).
    - `FETCH_WIDTH == 2`: Lane 1 can dual-issue with Lane 0 (`issue1_ok_o = 1`) ONLY IF:
      1. `issue0_ok_o == 1` and both lanes are valid.
      2. No intra-bundle RAW or WAW dependency (`uop0.rd_valid` does not match `uop1.rs1`, `uop1.rs2`, or `uop1.rd`).
      3. No structural FU conflict (at most `NUM_INT_ALU` Int/Br ops, at most 1 FP op, at most 1 LSU op per cycle).
      4. Lane 0 is NOT a branch, jump, or `HALT`.
    - When Lane 0 issues (`issue0_ok_o == 1`) and Lane 1 is valid but blocked (`issue1_ok_o == 0`), **do NOT drop Lane 1!** Hold Lane 1 in `inorder_core.v`'s 1-entry skid/issue buffer (stalling `fetch_stall_o = 1`) and promote it to Lane 0 on the next cycle.
  - **Policy B (`POLICY == `POLICY_B` = 1): In-Order Issue / Out-of-Order Completion:**
    - Maintain a 32-bit pending-write scoreboard (tracking registers with an in-flight writer not yet written back, e.g. multi-cycle `FP_ALU` or `LOAD`).
    - Stall issue on:
      - **RAW:** source register is pending in scoreboard and cannot be forwarded yet (e.g., FP op still in EX stage 1/2, or load-use).
      - **WAW:** `rd` is already marked pending-write in scoreboard (an older multi-cycle op is still writing `rd`).
      - **WAR:** prevent any younger fast write from clobbering a register still unread by an older stalled op (remember `R0`!).
    - Younger independent 1-cycle integer ops **MAY complete and write back out-of-order** while an older 3-cycle FP op is still in the FP pipeline!
  - Drive `stall_data_o` and `stall_struct_o` cleanly for `perf_counters.v`.

### 3.3 `rtl/inorder_core.v`
- **Parameters:** `FETCH_WIDTH = 2`, `POLICY = `POLICY_A`, `NUM_INT_ALU = 2`, `FP_LATENCY = 3`, `REG_INIT_HEX = ""`.
- **Locked Ports:** Exact match with `ooo_core.v` (see `rtl/inorder_core.v` stub).
- **Behavior:**
  - Instantiate `regfile_arch`, `inorder_hazard_unit`, `NUM_INT_ALU` instances of `int_alu` (via `generate`), `fp_alu #(.FP_LATENCY(FP_LATENCY))`, and `lsu`.
  - **2-Slot Decode/Issue Buffer:** Holds Lane 1 cleanly whenever Lane 0 issues alone so zero instructions are ever lost.
  - **Forwarding Network:** Full EX→EX and MEM/WB→EX bypass paths for both lanes so back-to-back ALU ops run at 0-stall latency.
  - **Branch Resolution:** Evaluate branches in EX via `int_alu`. Compare actual `taken` & `actual_target` against `uop.pred_taken` & `uop.pred_target`. On mismatch:
    - Assert `redirect_valid_o = 1`, `redirect_pc_o = actual_taken ? branch_target : (uop.pc + 32'd4)`, `fetch_flush_o = 1`, `perf_stall_branch_o = 1`.
    - Squash all younger instructions in ID/issue buffer/EX.
    - Drive `bp_upd_*` outputs for every resolved branch.
  - **`HALT` Handling:** When `uop.is_halt` enters the core, assert `halt_fetch_o = 1` (squash any younger lane 1 in the same bundle), wait for all older in-flight INT/FP/LSU instructions to complete and write back, and latch `halted_o <= 1'b1`.
  - **Performance Counter Pulses:** Drive `perf_commit_cnt_o`, `perf_stall_data_o`, `perf_stall_struct_o`, `perf_stall_branch_o`, `perf_fu_int_active_o`, `perf_fu_fp_active_o`, `perf_fu_lsu_active_o`.
  - **Debug Read Port:** Wire `dbg_reg_addr_i` / `dbg_reg_data_o` directly to `regfile_arch`'s debug port.

---

## 4. Required Unit Testbench & Acceptance Criteria

Create **`tb/unit/tb_inorder_core.v`** (run with `make test_inorder`, dumps `build/tb_inorder_core.vcd`, self-checking):
1. **`regfile_arch` Test:** Verify writing and reading **`R0`** (must store non-zero value!), dual-write collision priority (port 1 wins), same-cycle WB-to-ID bypass, and `REG_INIT_HEX` reset initialization.
2. **Milestone 1 Scalar Policy A (`FETCH_WIDTH=1, POLICY=0`):** Feed decoded UOPs testing ALU forwarding, load-use stall, store+load round-trip, branch misprediction redirect & flush, `R0` write/read, and `HALT` draining.
3. **Milestone 2 2-Way Policy A (`FETCH_WIDTH=2, POLICY=0`):** Verify IPC > 1 on independent pairs, proper serialization on intra-bundle RAW/WAW and structural conflicts, and zero dropped instructions when Lane 1 stalls.
4. **Policy B (`FETCH_WIDTH=2, POLICY=1, FP_LATENCY=3`):** Feed an older 3-cycle `FADD` followed by independent `ADD` ops → verify the `ADD` ops complete out-of-order ahead of `FADD`, while a younger op writing the same `rd` (WAW) or reading `FADD`'s `rd` (RAW) stalls until `FADD` completes!

---

## 5. Merge Wave & Milestone Order

- **Wave 1 (Develop in parallel):** Implement `regfile_arch.v`, `inorder_hazard_unit.v`, `inorder_core.v`, and pass `make test_inorder` standalone.
- **Wave 2 — Milestones 1 & 2 (YOUR PRIMARY DEADLINE):** Rebase onto `main` after Wave 1 merges (Members 1, 2, 3), verify M1 (`FETCH_WIDTH=1, POLICY=0`), M2 (`FETCH_WIDTH=2, POLICY=0`), and Policy B (`FETCH_WIDTH=2, POLICY=1`) against Member 3's `make regress` (directed tests + Programs 1–4), and merge `feat/m4-inorder-core` into `main`!
- **Waves 3–4:** Support Policy A/B vs Policy C comparisons and final report tables.

---

## 6. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m4-inorder-core
# ... implement rtl/regfile_arch.v, rtl/inorder_hazard_unit.v, rtl/inorder_core.v, tb/unit/tb_inorder_core.v ...
make lint
make test_inorder
git status   # verify ONLY your 4 owned files are modified/added
git add rtl/regfile_arch.v rtl/inorder_hazard_unit.v rtl/inorder_core.v tb/unit/tb_inorder_core.v
git commit -m "feat(inorder-core): implement regfile_arch, hazard unit, Policy A/B core and unit tests"
git push -u origin feat/m4-inorder-core
```
Open a Pull Request targeting `main`, confirm CI is green, and request peer review.
