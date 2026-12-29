# Member 5 AI Task Sheet — Policy C Rename, PRF & Reorder Buffer

> **How to use this file:** Paste this entire document to your AI coding assistant inside your GitHub Codespace on branch `feat/m5-ooo-rename-rob`. Read `rtl/cpu_defs.vh` and `docs/design_spec.md` before writing code. You work in parallel with **Member 6** (`issue_queue.v`, `lsq.v`, `ooo_core.v`) across a 100% locked port boundary.

---

## 1. Branch & File Ownership (STRICT)

- **Git Branch:** `feat/m5-ooo-rename-rob` (branch directly off `main`)
- **Owned Files (ONLY edit/create these):**
  - `rtl/rename_unit.v`
  - `rtl/prf.v`
  - `rtl/rob.v`
  - `tb/unit/tb_rename_rob.v` (create this unit testbench)
- **STRICTLY FORBIDDEN:**
  - **DO NOT** edit `rtl/cpu_defs.vh`.
  - **DO NOT** modify the locked module names, parameter names, or port lists in `rtl/rename_unit.v`, `rtl/prf.v`, or `rtl/rob.v`.
  - **DO NOT** edit Member 6's files (`rtl/issue_queue.v`, `rtl/lsq.v`, `rtl/ooo_core.v`) or any file owned by Members 1–4.

---

## 2. Global Coding Rules (Verilog-2005)

- Must compile cleanly with `iverilog -g2005 -Wall -I rtl`.
- **No SystemVerilog:** no `logic`, `always_ff`, `always_comb`, `struct`, `enum`, `typedef`, or unpacked array ports. Use flattened buses + `` `BUS_SLICE(bus, idx, width) `` (`+:`) from `rtl/cpu_defs.vh`.
- Every sequential block uses `always @(posedge clk)` with **synchronous active-high reset** `if (rst)`.
- **CRITICAL: `R0` IS WRITABLE!** `R0` MUST be renamed just like `R1..R31` whenever `rd_valid == 1`! Never hardwire `RAT[0] = P0` or suppress renaming/commit for `rd == 5'd0` (`prog2_rename_8inst.asm` explicitly tests a WAR hazard on `R0`!).

---

## 3. Exact Module Contracts & Behavioral Requirements

### 3.1 `rtl/rename_unit.v`
- **Parameter:** `NUM_PREGS = `MAX_PREGS` (`64`).
- **Locked Ports:** see `rtl/rename_unit.v` stub (DO NOT modify).
- **Internal Structures:**
  - **Speculative RAT (`32 x 6-bit`):** On `rst`, `rat[i] <= i` (`0..31`).
  - **Committed RRAT (`32 x 6-bit`):** On `rst`, `rrat[i] <= i` (`0..31`). Updated strictly in-order on ROB commit (`cmt0_*`, `cmt1_*`).
  - **Free List (circular FIFO of `NUM_PREGS - 32 = 32` physical registers):**
    - On `rst`, populated with `P32..P63` (`fl_head <= 0`, `fl_tail <= 0`, `fl_count <= 32`).
    - Allocates up to 2 physical regs (`pd_0_o`, `pd_1_o`) when `dispatch_ok_i && v*_i && rd_valid_*_i` (note: if lane 0 does NOT need a dest reg and lane 1 DOES, lane 1 gets `fl[fl_head]`; if both need dest regs, lane 0 gets `fl[fl_head]` and lane 1 gets `fl[(fl_head + 1) % 32]`).
    - Reclaims up to 2 `cmt*_old_pd_i` into `fl[fl_tail]` when `cmt*_valid_i && cmt*_rd_valid_i`.
    - Asserts `stall_freelist_o = (fl_count < (need0 + need1))`.
  - **4-Entry Branch Checkpoint Table (`NUM_CKPTS = 4`):**
    - Stores per checkpoint `k ∈ {0..3}`: `ckpt_rat[k]` (`32 x 6-bit`), `ckpt_fl_head[k]`, and `ckpt_saved_used[k]` (4-bit mask of checkpoints occupied up to and including `k`, so younger squashed branch checkpoints are cleanly freed on recovery!).
    - **Intra-Bundle Checkpoint Timing Rule (CRITICAL):**
      - If `v0_i && is_branch_0_i`: `ckpt[ckpt_id_0]` snapshots the Speculative RAT & Free List `head` **after lane 0, BEFORE lane 1**!
      - If `v1_i && is_branch_1_i`: `ckpt[ckpt_id_1]` snapshots the Speculative RAT & Free List `head` **after lane 1**!
    - Asserts `stall_ckpt_o = (free_ckpt_cnt < (need_ckpt0 + need_ckpt1))`.
    - **1-Cycle Misprediction Recovery (`recover_valid_i`):**
      - Restores `rat <= ckpt_rat[recover_ckpt_id_i]` and `fl_head <= ckpt_fl_head[recover_ckpt_id_i]` in **1 clock cycle**.
      - Recomputes `fl_count` cleanly from `(fl_tail_next - ckpt_fl_head[recover_ckpt_id_i])` (accounting for any `cmt0`/`cmt1` retiring in the exact same cycle! Note: if `fl_tail_next == ckpt_fl_head` and all 32 non-RAT regs are free, `fl_count = 32` — track an extra wrap bit on `fl_head` and `fl_tail`, e.g., 6-bit pointers for a 32-entry FIFO, so `fl_count = 32 - (fl_head_ptr - fl_tail_ptr)` or `(fl_tail_ptr - fl_head_ptr)` is 100% unambiguous with ZERO full/empty confusion!).
      - Clears younger squashed checkpoints: `ckpt_used <= (ckpt_used & ckpt_saved_used[recover_ckpt_id_i])` (while still clearing any `cmt*_ckpt_id_i` retiring that same cycle!). When the mispredicted branch itself later commits at ROB head, `cmt*_is_branch_i` frees `recover_ckpt_id_i`.
    - **Fallback `flush_all_i`:** Restores `rat <= rrat`, clears `ckpt_used <= 4'b0`, rebuilds Free List with all physical regs not in `rrat`.
  - **Intra-Bundle RAW & WAW Bypass (Lane 0 → Lane 1):**
    - Lane 0: `ps1_0_o = rat[rs1_0_i]`, `ps2_0_o = rat[rs2_0_i]`, `old_pd_0_o = rat[rd_0_i]`.
    - Lane 1:
      - `ps1_1_o = (v0_i && rd_valid_0_i && (rs1_1_i == rd_0_i)) ? pd_0_o : rat[rs1_1_i]`
      - `ps2_1_o = (v0_i && rd_valid_0_i && (rs2_1_i == rd_0_i)) ? pd_0_o : rat[rs2_1_i]`
      - `old_pd_1_o = (v0_i && rd_valid_0_i && (rd_1_i == rd_0_i)) ? pd_0_o : rat[rd_1_i]` (so `pd_0_o` is freed when Lane 1 commits!)
  - **Debug Port:** `dbg_preg_o = rrat[dbg_areg_i]`.

### 3.2 `rtl/prf.v`
- **Parameters:** `NUM_PREGS = 64`, `NUM_INT_ALU = 2` (must support `1, 2, 4`), `NUM_READ_PORTS = 2*(NUM_INT_ALU+2)`, `NUM_CDB = NUM_INT_ALU+2`, `REG_INIT_HEX = ""`.
- **Locked Ports:** see `rtl/prf.v` stub (DO NOT modify).
- **Behavior:**
  - `reg [31:0] regs [0:NUM_PREGS-1];` and `reg [NUM_PREGS-1:0] ready_q;`.
  - On synchronous `rst`: zero `regs[0..NUM_PREGS-1]`; if `REG_INIT_HEX != ""` run `$readmemh(REG_INIT_HEX, regs, 0, 31);`; set `ready_q[31:0] <= 32'hFFFF_FFFF`, `ready_q[NUM_PREGS-1:32] <= 0`.
  - On `posedge clk`:
    - For each CDB channel `c` (`0..NUM_CDB-1`): extract `cdb_c = `BUS_SLICE(cdb_flat_i, c, `CDB_W)`; if `` `CDB_VALID(cdb_c) && `CDB_RD_VALID(cdb_c) ``, write `regs[`CDB_PD(cdb_c)] <= `CDB_VALUE(cdb_c)` and `ready_q[`CDB_PD(cdb_c)] <= 1'b1`.
    - If `alloc0_valid_i`: `ready_q[alloc0_pd_i] <= 1'b0`.
    - If `alloc1_valid_i`: `ready_q[alloc1_pd_i] <= 1'b0`.
  - **Same-Cycle CDB Bypass (Combinational):**
    - `ready_vec_o`: equals `ready_q` OR'd with any CDB channel writing `pd` this cycle (so newly dispatched instructions in `issue_queue` see same-cycle completions immediately!).
    - `rdata_flat_o`: for each read port `p`, if any valid CDB channel writes `raddr[p]` this cycle, forward `cdb.value`; else return `regs[raddr[p]]`.
  - **Debug Port:** `dbg_pdata_o = regs[dbg_paddr_i]`.

### 3.3 `rtl/rob.v`
- **Parameters:** `ROB_SIZE = 32` (must support `16` and `32`), `NUM_INT_ALU = 2` (must support `1, 2, 4`), `NUM_CDB = NUM_INT_ALU + 2`.
- **Locked Ports:** see `rtl/rob.v` stub (DO NOT modify).
- **Behavior:**
  - Circular FIFO (`head`, `tail`, `count`, wrap modulo `ROB_SIZE` using mask `ROB_SIZE - 1`).
  - **2-Wide Allocation (`dispatch_ok_i`):**
    - Combinational outputs: `alloc0_idx_o = tail`, `alloc1_idx_o = (tail + alloc0_valid_i) & (ROB_SIZE - 1)`, `rob_head_o = head`.
    - `rob_full_o = ((ROB_SIZE - count) < (alloc0_valid_i + alloc1_valid_i))`.
    - Stores `pc`, `rd_valid`, `ard`, `pd`, `old_pd`, `is_store`, `is_branch`, `ckpt_id`, `is_halt`, and initializes `done <= alloc*_ready_init_i` (so `NOP`/`HALT` are immediately ready at dispatch!).
  - **Completion Marking:**
    - For each CDB channel `c` (`0..NUM_CDB-1`): if `` `CDB_VALID(cdb_c) ``, mark `done[`CDB_ROB_IDX(cdb_c)] <= 1'b1`.
    - If `store_done_valid_i`: mark `done[store_done_rob_idx_i] <= 1'b1`.
  - **2-Wide In-Order Commit (from `head`):**
    - `cmt0_valid_o = !halted_q && (count >= 1) && done[head]` (combinational or registered — **LOCKED TIMING: combinational commit outputs that advance `head`/`count` on the same `posedge clk`** so `rename_unit` and `lsq` act on `cmt0_*`/`cmt1_*` on that exact same clock edge!).
    - If `cmt0_valid_o && is_halt[head]`: latch `halted_q <= 1'b1` (and suppress `cmt1_valid_o = 1'b0`).
    - `cmt1_valid_o = cmt0_valid_o && !is_halt[head] && (count >= 2) && done[head_plus_1] && !(is_store[head] && is_store[head_plus_1]) && !is_halt[head_plus_1]` (guarantees **at most 1 store commits per cycle** and **`HALT` always commits alone at `head`**!).
    - Expose `cmt0_rob_idx_o = head` and `cmt1_rob_idx_o = head_plus_1`.
  - **1-Cycle Branch Recovery (`recover_valid_i`):**
    - Roll `tail <= (recover_rob_idx_i + 1) & (ROB_SIZE - 1)` and recompute `count` cleanly (accounting for `cmt0_valid_o`/`cmt1_valid_o` committing on the same clock edge!).
    - Note: if `recover_valid_i` is high, ignore `dispatch_ok_i` on that cycle.

---

## 4. Shared Policy C Handshake Contract (Member 5 ↔ Member 6)

Verify these 5 invariants in `tb/unit/tb_rename_rob.v` — Member 6 depends on them verbatim:
1. **Commit Timing:** `rob.cmt0_valid_o` / `cmt1_valid_o` are combinational for the current cycle and take effect in `rob`, `rename_unit`, and `lsq` on the same `posedge clk`.
2. **Simultaneous Commit + Recovery:** If `rob` commits slot 0/1 in the same cycle `recover_valid_i == 1`, both `rob` (`count`, `head`, `tail`) and `rename_unit` (`rrat`, `fl_tail`, `fl_count`, `ckpt_used`) apply the commit AND the rollback atomically with zero leaked physical registers!
3. **Store Commit Exclusivity:** `rob` NEVER asserts both `cmt0_is_store_o` and `cmt1_is_store_o` in the same cycle.
4. **PRF Allocation Clear:** Member 6 gates `prf.alloc*_valid_i` with `dispatch_ok && v* && rd_valid_*`; `prf.ready_vec_o` includes same-cycle CDB wakeup bypass.
5. **Debug State:** Reading `rename_unit.dbg_areg_i` → `dbg_preg_o` → `prf.dbg_paddr_i` → `dbg_pdata_o` returns the exact committed architectural value of `R0..R31` (including `R0`!).

---

## 5. Required Unit Testbench & Acceptance Criteria

Create **`tb/unit/tb_rename_rob.v`** (run with `make test_rename_rob`, dumps `build/tb_rename_rob.vcd`, self-checking):
1. **`rename_unit` Test:**
   - Intra-bundle RAW & WAW on Lane 0 → Lane 1 (including renaming **`R0`**!).
   - Free List full exhaustion (`stall_freelist_o == 1`) and full 32-reg reclaim via ROB commit without losing a single physical register.
   - 4-entry Branch Checkpoint allocation, `stall_ckpt_o == 1` when 4 branches are active, lane-0 branch vs lane-1 branch snapshot ordering, **1-cycle recovery** restoring exact RAT & Free List head while freeing younger checkpoints, and **simultaneous commit + recovery** with zero register leak!
2. **`prf` Test:**
   - Reset `REG_INIT_HEX` loading into `P0..P31`, `ready[0..31] == 1`, `ready[32..63] == 0`.
   - `NUM_INT_ALU = 2` and `NUM_INT_ALU = 4` multi-port reads & multi-CDB writes with same-cycle write-through bypass and `alloc*_valid_i` clearing ready bits.
3. **`rob` Test:**
   - Both `ROB_SIZE = 16` and `ROB_SIZE = 32`.
   - 2-wide allocation & 2-wide out-of-order completion → strictly in-order 2-wide commit.
   - Back-to-back stores serialize to 1 store commit/cycle; `HALT` commits alone and latches `halted_o == 1`.
   - 1-cycle rollback (`recover_valid_i`) + simultaneous commit edge case.
4. **Integrated Rename + PRF + ROB Mini-Loop:** Drive synthetic dispatch/CDB streams simulating `prog2_rename_8inst` (WAW on `R7`, WAR on `R0`) and verify committed `RRAT -> PRF` matches expected architectural values!

---

## 6. Merge Wave & Milestone Order

- **Waves 1 & 2 (Develop in parallel):** Implement `rename_unit.v`, `prf.v`, `rob.v`, and pass `make test_rename_rob` standalone.
- **Wave 3 — Milestone 3 (MERGE FIRST BEFORE MEMBER 6):** Rebase onto `main`, verify `make lint` and `make test_rename_rob`, and merge `feat/m5-ooo-rename-rob` into `main` so Member 6 can immediately rebase and integrate `ooo_core.v`!
- **Wave 4 — Milestone 4:** Support full Policy C debugging, benchmarks, waveforms & report.

---

## 7. Git Commit & Pull Request Workflow

```bash
git checkout main && git pull origin main
git checkout -b feat/m5-ooo-rename-rob
# ... implement rtl/rename_unit.v, rtl/prf.v, rtl/rob.v, tb/unit/tb_rename_rob.v ...
make lint
make test_rename_rob
git status   # verify ONLY your 4 owned files are modified/added
git add rtl/rename_unit.v rtl/prf.v rtl/rob.v tb/unit/tb_rename_rob.v
git commit -m "feat(ooo-rename-rob): implement Policy C rename_unit, PRF, ROB and unit tests"
git push -u origin feat/m5-ooo-rename-rob
```
Open a Pull Request targeting `main`, confirm CI is green, and request peer review (especially from Member 6!).
