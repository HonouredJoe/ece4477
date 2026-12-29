# Member 6 AI Task Sheet — Policy C Issue Queue, LSQ & OoO Core Integration

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m6-ooo-sched-lsq`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code. You work in parallel with **Member 5** (`rename_unit.v`, `prf.v`, `rob.v`) across a 100% locked port boundary.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m6-ooo-sched-lsq` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `rtl/issue_queue.v`
  - `rtl/lsq.v`
  - `rtl/ooo_core.v`
  - `tb/unit/tb_ooo_core.v` (create this unit testbench)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh`.
  - **DO NOT** modify the locked module names, parameter names, or port lists in `rtl/issue_queue.v`, `rtl/lsq.v`, or `rtl/ooo_core.v`.
  - **DO NOT** edit Member 5's files (`rtl/rename_unit.v`, `rtl/prf.v`, `rtl/rob.v`) or any file owned by Members 1–4.

---

## 2. Global Coding Rules (Verilog-2005)

- Must compile cleanly with `iverilog -g2005 -Wall -I rtl`.
- **No SystemVerilog:** no `logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, or unpacked array ports. Use flattened buses + `` `BUS_SLICE(bus, idx, width) `` (`+:`) from `rtl/cpu_defs.vh`.
- Every sequential block uses `always @(posedge clk)` with **synchronous active-high reset** `if (rst)`.
- **CRITICAL: `R0` IS WRITABLE!** Always check `uop.rd_valid`, `uop.rs1_valid`, `uop.rs2_valid` — NEVER test `reg != 5'd0`!

---

## 3. Exact Module Contracts & Behavioral Requirements

### 3.1 `rtl/issue_queue.v`
- **Parameters:** `IQ_SIZE = 16` (must support `8` and `16`), `ROB_SIZE = 32` (must support `16` and `32`), `NUM_INT_ALU = 2` (must support `1, 2, 4`), `NUM_PREGS = 64`, `NUM_CDB = NUM_INT_ALU + 2`.
- **Locked Ports:** see `rtl/issue_queue.v` stub (DO NOT modify).
- **Behavior:**
  - Stores up to `IQ_SIZE` entries: `valid`, `uop`, `ps1`, `ps2`, `pd`, `rdy1`, `rdy2`, `rob_idx`, `lsq_idx`, `ckpt_id`.
  - **Dispatch (`dispatch_ok_i`):**
    - Only ops with `uop.fu_type` in `{FU_INT, FU_BR, FU_FP, FU_LSU}` enter the IQ (`NOP` and `HALT` do NOT consume IQ slots!).
    - Initial operand readiness at dispatch:
      - `rdy1 = !uop.rs1_valid || prf_ready_vec_i[ps1]` (recall Member 5's `prf_ready_vec_i` already includes same-cycle CDB wakeup!).
      - `rdy2 = !uop.rs2_valid || prf_ready_vec_i[ps2]`.
    - `iq_full_o = (free_iq_slots < (need_iq0 + need_iq1))`.
  - **Wakeup (every cycle):**
    - Compare every valid waiting entry's `ps1` and `ps2` against all `NUM_CDB` channels of `cdb_flat_i`; if `` `CDB_VALID(c) && `CDB_RD_VALID(c) `` matches `ps1`/`ps2`, set `rdy1`/`rdy2` (and allow same-cycle select or next-cycle select cleanly — document timing consistently with `ooo_core`).
  - **Oldest-First Select:**
    - Compute circular age relative to ROB head: `age = (entry.rob_idx - rob_head_i) & (ROB_SIZE - 1)`.
    - Among valid entries with `rdy1 && rdy2`:
      - Select up to **`NUM_INT_ALU`** oldest entries with `fu_type == FU_INT || fu_type == FU_BR` → pack into `iss_int_*_flat_o` (works cleanly for `NUM_INT_ALU = 1, 2, 4`!).
      - Select the oldest entry with `fu_type == FU_FP` → `iss_fp_*_o`.
      - Select the oldest entry with `fu_type == FU_LSU` → `iss_lsu_*_o`.
    - Free issued entries on `posedge clk`.
  - **Recovery / Squash:**
    - On `recover_valid_i`: invalidate every entry whose circular age `((entry.rob_idx - rob_head_i) & (ROB_SIZE - 1)) > ((recover_rob_idx_i - rob_head_i) & (ROB_SIZE - 1))`.
    - On `flush_all_i`: invalidate all entries.

### 3.2 `rtl/lsq.v`
- **Parameters:** `LSQ_SIZE = 16`, `ROB_SIZE = 32`.
- **Locked Ports:** see `rtl/lsq.v` stub (DO NOT modify).
- **Behavior:**
  - Circular in-order FIFO (`head`, `tail`, `count`, indices `0..LSQ_SIZE-1`) storing `valid`, `is_store`, `pd`, `rob_idx`, `addr`, `store_data`, `addr_ready`, `done`.
  - **2-Wide Dispatch Allocation (`dispatch_ok_i`):**
    - Allocates 0, 1, or 2 slots for `alloc0_valid_i` / `alloc1_valid_i` (`is_load || is_store`).
    - Exposes `alloc0_idx_o = tail`, `alloc1_idx_o = (tail + alloc0_valid_i) & (LSQ_SIZE - 1)`, `lsq_full_o = ((LSQ_SIZE - count) < (alloc0_valid_i + alloc1_valid_i))`.
  - **AGU / Execution Update (`exec_valid_i`):**
    - Writes `addr[exec_lsq_idx_i] <= exec_addr_i`, `store_data[exec_lsq_idx_i] <= exec_store_data_i`, `addr_ready[exec_lsq_idx_i] <= 1'b1`.
    - If that entry is a `STORE`, notifies ROB via `store_done_valid_o = 1'b1`, `store_done_rob_idx_o = rob_idx[exec_lsq_idx_i]` (so ROB can mark the store ready to commit!).
  - **Strict In-Order Store Commit (`rob_store_cmt_valid_i`):**
    - When `rob_store_cmt_valid_i` matches the head store (`head` is valid, `is_store == 1`, `rob_idx == rob_store_cmt_rob_idx_i`): drive `dmem_we_o = 1'b1`, `dmem_waddr_o = addr[head]`, `dmem_wdata_o = store_data[head]`, and pop `head`!
    - **Speculative stores NEVER write `dmem`!**
  - **Load Disambiguation & Store-to-Load Forwarding:**
    - Scan from `head` to `tail` for the oldest `LOAD` with `addr_ready == 1 && !done` such that **no older `STORE` in the LSQ has `addr_ready == 0`**:
      - Check older `STORE`s in the LSQ for an address match (`older_store.addr == load.addr`):
        - If matched: forward the **youngest matching older store's `store_data`** directly onto `cdb_lsu_o` (no `dmem` read needed!).
        - Else: drive `dmem_re_o = 1'b1`, `dmem_raddr_o = load.addr`, and broadcast `dmem_rdata_i` on `cdb_lsu_o`!
      - Mark that load `done <= 1'b1` and assert `lsu_active_o = 1'b1`.
    - Pop completed `LOAD`s from `head` (when `head` is a `LOAD` with `done == 1`) to free LSQ entries!
  - **Recovery (`recover_valid_i`):**
    - Roll `tail` back past every entry whose circular ROB age is greater than `(recover_rob_idx_i - rob_head_i) & (ROB_SIZE - 1)` (while applying any simultaneous head store commit cleanly!).

### 3.3 `rtl/ooo_core.v`
- **Parameters:** `FETCH_WIDTH = 2`, `NUM_INT_ALU = 2` (must support `1, 2, 4`), `FP_LATENCY = 3` (must support `1, 3`), `IQ_SIZE = 16` (`8, 16`), `ROB_SIZE = 32` (`16, 32`), `NUM_PREGS = 64`, `REG_INIT_HEX = ""`.
- **Locked Ports:** Identical to `inorder_core.v` (see `rtl/ooo_core.v` stub).
- **Integration Responsibilities:**
  - Instantiate Member 5's `rename_unit`, `prf`, `rob`; Member 6's `issue_queue`, `lsq`; and Member 2's `NUM_INT_ALU` × `int_alu`, `fp_alu #(.FP_LATENCY(FP_LATENCY))`, and `lsu` (or effective-address adder).
  - **Dispatch Gate:** `dispatch_ok = !rob_full && !iq_full && !lsq_full && !stall_freelist && !stall_ckpt && !recover_valid && !halted_o && (u0_valid || u1_valid)`. If incoming ops cannot dispatch, assert `fetch_stall_o = 1` and `perf_stall_struct_o = 1`.
  - **Execution & CDB Assembly (`NUM_CDB = NUM_INT_ALU + 2`):**
    - Channels `0 .. NUM_INT_ALU-1`: Int/Branch ALUs (evaluate `result` or `branch_taken`; for branches, compute `mispred = (actual_taken != pred_taken) || (actual_taken && (actual_target != pred_target))` and `redirect_pc = actual_taken ? branch_target : (pc + 4)`).
    - Channel `NUM_INT_ALU`: `fp_alu` completion. **CRITICAL TIP:** Track a 32-bit `rob_active_q` bitmask (set on dispatch, cleared on commit & recovery) so if a younger branch mispredicts while an **older** multi-cycle FP op is in flight inside `fp_alu`, do **NOT** assert `fp_alu.flush_i` (which would kill the older FP op!) — instead, gate the exiting `fp_alu` CDB valid bit with `rob_active_q[fp_tag_rob_idx]`!
    - Channel `NUM_INT_ALU + 1`: `lsq.cdb_lsu_o`.
  - **Oldest Mispredict Resolution:** If >= 1 branch mispredicts on the Int CDB channels in the same cycle, pick the **oldest** (`min (rob_idx - rob_head)`), assert `recover_valid`, `recover_rob_idx`, `recover_ckpt_id`, `redirect_valid_o = 1`, `redirect_pc_o`, `fetch_flush_o = 1`, `perf_stall_branch_o = 1`, and drive `bp_upd_*`.
  - **Speculative `HALT` Guard:** Latch `halt_fetch_o = 1` when `HALT` dispatches into ROB, and clear `halt_fetch_o` if a prior branch mispredicts and squashes that speculative `HALT`!
  - **Store Commit Routing:** Mux `rob.cmt0_is_store_o` / `cmt1_is_store_o` (at most one active per cycle) into `lsq.rob_store_cmt_valid_i` / `rob_store_cmt_rob_idx_i`.
  - **Performance Counters & Debug Read:**
    - `perf_commit_cnt_o = cmt0_valid + cmt1_valid`.
    - `perf_stall_data_o = !perf_stall_struct_o && (iq_has_waiting_entries && no_fu_issued)`.
    - `perf_fu_int_active_o = |iss_int_valid`, `perf_fu_fp_active_o = iss_fp_valid`, `perf_fu_lsu_active_o = lsu_active`.
    - Debug read: `dbg_reg_addr_i` → `rename_unit.dbg_areg_i` → `dbg_preg_o` → `prf.dbg_paddr_i` → `dbg_reg_data_o`.

---

## 4. Shared Policy C Handshake Contract (Member 5 ↔ Member 6)

- **Parallel Development Before Wave 3 Merge:** While Member 5 is implementing `rename_unit`, `prf`, and `rob`, test `issue_queue.v` and `lsq.v` thoroughly in `tb/unit/tb_ooo_core.v` using direct stimulus drivers (no need to wait for Member 5!). Once Member 5 merges to `main`, rebase onto `main` and run the full `ooo_core.v` integration tests immediately!
- Rely strictly on the 5 handshake invariants documented in Member 5's task sheet (`cmt0/cmt1` combinational commit timing, atomic commit+recovery, at most 1 store commit/cycle, `prf_ready_vec_i` CDB bypass, RRAT→PRF debug read).

---

## 5. Required Unit Testbench & Acceptance Criteria

Create **`tb/unit/tb_ooo_core.v`** (run with `make test_ooo`, dumps `build/tb_ooo_core.vcd`, self-checking):
1. **`issue_queue` Standalone Test:** Verify CDB wakeup, oldest-first select across `NUM_INT_ALU = 1, 2, 4` + 1 FP + 1 LSU, `IQ_SIZE = 8` and `16`, `iq_full_o`, and selective squash on `recover_valid_i` (keeping older entries, dropping younger ones).
2. **`lsq` Standalone Test:** Verify store-to-load forwarding (including youngest matching store winning), load blocking behind an unresolved older store address, strict ROB-head store commit to `dmem`, and squashing a speculative store so `dmem` is never corrupted.
3. **Full `ooo_core` Integration Test (after Member 5 merges):**
   - Run Program 2 renaming pattern (`WAW` on `R7`, `WAR` on `R0`) with `NUM_INT_ALU = 2` and `NUM_INT_ALU = 4` → verify out-of-order issue and exact committed `RRAT -> PRF` values.
   - Verify branch misprediction 1-cycle recovery while an older 3-cycle FP op is in flight inside `fp_alu` (older FP op completes, younger speculative store & younger ops are squashed!).
   - Verify `FP_LATENCY = 1` & `3`, `IQ_SIZE = 8` & `16`, `ROB_SIZE = 16` & `32`, and clean `HALT` retirement.

---

## 6. Merge Wave & Milestone Order

- **Waves 1 & 2 (Develop in parallel):** Implement `issue_queue.v`, `lsq.v`, and `ooo_core.v` + standalone IQ/LSQ tests in `tb/unit/tb_ooo_core.v`.
- **Wave 3 — Milestone 3 (MERGE SECOND, RIGHT AFTER MEMBER 5):** Rebase onto `main` once Member 5 merges `feat/m5-ooo-rename-rob`, pass `make lint`, `make test_ooo`, and Member 3's full Policy C `make regress`, then merge `feat/m6-ooo-sched-lsq` into `main`!
- **Wave 4 — Milestone 4:** Support full benchmark sweeps, VaporView waveforms (highlighting Policy C OoO execution & renaming), and final report.

---

## 7. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m6-ooo-sched-lsq
# ... implement rtl/issue_queue.v, rtl/lsq.v, rtl/ooo_core.v, tb/unit/tb_ooo_core.v ...
make lint
make test_ooo
git status   # verify ONLY your 4 owned files are modified/added
git add rtl/issue_queue.v rtl/lsq.v rtl/ooo_core.v tb/unit/tb_ooo_core.v
git commit -m "feat(ooo-sched-lsq): implement Policy C issue_queue, LSQ, ooo_core and unit tests"
git push -u origin feat/m6-ooo-sched-lsq
```
Open a Pull Request targeting `main`, confirm CI is green, and request peer review (especially from Member 5!).
