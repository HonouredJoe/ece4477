# ECE447 — 2-Way Superscalar 32-bit RISC Processor (Verilog-2005)

**Course:** ECE447 Advanced Computer Architecture (Fall 2026, Nile University)  
**Instructor:** Dr. Ibrahim Qamar  
**Language & Toolchain:** Synthesizable Verilog-2005 (`iverilog -g2005` / `vvp`), Python 3 (`matplotlib`), GitHub Codespaces, GitHub Actions CI, VaporView (`.vcd` waveform viewer)

---

## 3-Step Codespaces Onboarding

1. **Open in GitHub Codespaces:** Click **Code → Codespaces → Create codespace on `main`**. The `.devcontainer/devcontainer.json` automatically installs `iverilog`, `python3`, `python3-matplotlib`, `make`, `git`, and the VS Code extensions **VaporView** (`lramseyer.vaporview`) and **Verilog-HDL** (`mshr-h.veriloghdl`).
2. **Verify your environment:** Run:
   ```bash
   make lint
   ```
   You should see `[LINT] PASS — zero errors.`
3. **Create your assigned feature branch & paste your task sheet to your AI assistant:**
   ```bash
   git checkout -b <your-branch-name>
   ```
   Open your assigned file in `docs/tasks/member<N>.md` and follow the locked contract, unit testbench, and merge-wave plan.

---

## Team Ownership & Parallel Branch Map (Rebalanced 6-Member Split)

| Member | Branch | Role | Owned Files | Unit Test Target | Task Sheet |
|---|---|---|---|---|---|
| **Member 1** | `feat/m1-frontend` | Frontend, Perf Counters & Top Integration | `rtl/fetch_unit.v`, `rtl/branch_pred.v`, `rtl/decoder.v`, `rtl/perf_counters.v`, `rtl/cpu_top.v`, `tb/unit/tb_frontend.v` | `make test_frontend` | [member1.md](docs/tasks/member1.md) |
| **Member 2** | `feat/m2-exec-mem` | Execution Units & Behavioral Memories | `rtl/int_alu.v`, `rtl/fp_alu.v`, `rtl/lsu.v`, `rtl/imem.v`, `rtl/dmem.v`, `tb/unit/tb_exec_mem.v` | `make test_exec_mem` | [member2.md](docs/tasks/member2.md) |
| **Member 3** | `feat/m3-verification` | Assembler, Golden ISS, Benchmarks, Verification & Plots | `scripts/asm.py`, `scripts/golden_iss.py`, `scripts/gen_random.py`, `scripts/run_regression.py`, `scripts/plot_results.py`, `tb/tb_cpu_top.v`, `programs/prog1_dep_12inst.asm`, `programs/prog2_rename_8inst.asm`, `programs/prog3_bubblesort.asm`, `programs/prog4_array_x1.asm`, `programs/prog4_array_x2.asm`, `programs/prog4_array_x4.asm`, `programs/directed/test01..10.asm` | `make regress` | [member3.md](docs/tasks/member3.md) |
| **Member 4** | `feat/m4-inorder-core` | Policy A & Policy B In-Order / Scoreboard Core | `rtl/regfile_arch.v`, `rtl/inorder_hazard_unit.v`, `rtl/inorder_core.v`, `tb/unit/tb_inorder_core.v` | `make test_inorder` | [member4.md](docs/tasks/member4.md) |
| **Member 5** | `feat/m5-ooo-rename-rob` | Policy C Rename, PRF & Reorder Buffer | `rtl/rename_unit.v`, `rtl/prf.v`, `rtl/rob.v`, `tb/unit/tb_rename_rob.v` | `make test_rename_rob` | [member5.md](docs/tasks/member5.md) |
| **Member 6** | `feat/m6-ooo-sched-lsq` | Policy C Issue Queue, LSQ & OoO Core Integration | `rtl/issue_queue.v`, `rtl/lsq.v`, `rtl/ooo_core.v`, `tb/unit/tb_ooo_core.v` | `make test_ooo` | [member6.md](docs/tasks/member6.md) |

---

## Git Branch & Pull Request Workflow (Strict Rules)

1. **Never push directly to `main`.** All development happens on your assigned `feat/m<N>-...` branch.
2. **Never edit files outside your ownership list** and **NEVER modify `rtl/cpu_defs.vh`** or any locked module port list without full team approval via a dedicated contract-change PR.
3. **Sync with `main` before opening a PR:**
   ```bash
   git fetch origin
   git rebase origin/main
   make lint
   make test_unit
   ```
4. **Open a Pull Request into `main`:**
   - GitHub Actions (`.github/workflows/ci.yml`) automatically runs `make lint`, `make test_unit`, and `scripts/run_regression.py`.
   - Require **1 peer review + green CI** before squash-merging into `main`.

---

## Merge Waves & Milestone Roadmap

- **Wave 1 — Foundation (Members 1, 2, 3):**
  - Member 1 merges `feat/m1-frontend` (`fetch_unit`, `branch_pred`, `decoder`, `perf_counters`, `cpu_top`).
  - Member 2 merges `feat/m2-exec-mem` (`int_alu`, `fp_alu`, `lsu`, `imem`, `dmem`).
  - Member 3 merges `feat/m3-verification` (`asm.py`, `golden_iss.py`, `tb_cpu_top.v`, directed tests `test01..10.asm`, mandatory benchmark `.asm` files, and regression runner).
- **Wave 2 — Milestones 1 & 2 (Member 4):**
  - Member 4 merges `feat/m4-inorder-core` (`regfile_arch`, `inorder_hazard_unit`, `inorder_core`).
  - Verifies **M1** (`FETCH_WIDTH=1, POLICY=0` scalar baseline), **M2** (`FETCH_WIDTH=2, POLICY=0` Policy A 2-way in-order), and **Policy B** (`FETCH_WIDTH=2, POLICY=1` scoreboard w/ OoO completion) against Member 3's Golden ISS & regression suite.
- **Wave 3 — Milestone 3 (Member 5 then Member 6):**
  - **First:** Member 5 merges `feat/m5-ooo-rename-rob` (`rename_unit`, `prf`, `rob`) passing `make test_rename_rob`.
  - **Second:** Member 6 rebases onto `main` and merges `feat/m6-ooo-sched-lsq` (`issue_queue`, `lsq`, `ooo_core`) passing `make test_ooo` and full Policy C (`POLICY=2`) Golden ISS regression across all parameter sweeps (`NUM_INT_ALU={1,2,4}`, `FP_LATENCY={1,3}`, `IQ_SIZE={8,16}`, `ROB_SIZE={16,32}`, `BP_MODE={0,1}`).
- **Wave 4 — Milestone 4 (Benchmarks, Waveforms & Report):**
  - Full team runs Member 3's `scripts/run_regression.py` (directed + all 4 mandatory programs + random tests) and `scripts/plot_results.py`, captures VaporView `.vcd` waveforms (Policy A vs B vs C, WAW/WAR renaming, branch recovery), and finalizes `docs/report/`.

---

## Repository Layout

```text
.
├── .devcontainer/devcontainer.json   # Codespaces environment + VaporView
├── .github/workflows/ci.yml          # CI: iverilog lint, unit tests, regression
├── Makefile                          # lint, test_unit, test_*, sim, regress, plots, clean
├── docs/
│   ├── design_spec.md                # Full LOCKED ISA & microarchitecture spec
│   ├── report/                       # Final report & generated figures
│   └── tasks/member1.md .. member6.md # Self-contained AI task sheets
├── programs/
│   └── directed/                     # 10+ directed hazard tests (Member 3)
├── rtl/
│   ├── cpu_defs.vh                   # LOCKED opcodes, functs, UOP/CDB macros
│   └── *.v                           # 19 locked-interface RTL modules
├── scripts/                          # Assembler, Golden ISS, Random gen, Plots (Member 3)
└── tb/
    └── unit/                         # Per-member unit testbenches (tb_*.v)
```

---

## Common Commands

```bash
make lint                                     # Verilog-2005 compile check (zero errors)
make test_unit                                # Run all existing unit testbenches in tb/unit/
make test_frontend                            # Member 1 unit testbench
make test_exec_mem                            # Member 2 unit testbench
make test_inorder                             # Member 4 unit testbench
make test_rename_rob                          # Member 5 unit testbench
make test_ooo                                 # Member 6 unit testbench
make sim POLICY=0 FETCH_WIDTH=1 PROG=...      # Run top-level simulation
make regress                                  # Full Golden ISS vs RTL regression
make plots                                    # Generate benchmark comparison plots
make clean                                    # Clean build/ and waveform files
```

For full ISA encodings, UOP/CDB bit layouts, FP rounding rules, and mandatory benchmark programs, see **[docs/design_spec.md](docs/design_spec.md)**.