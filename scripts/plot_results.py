#!/usr/bin/env python3
"""
ECE447 2-Way Superscalar 32-bit RISC Processor — Benchmark Sweep, Plots & Trace Tables
Owner: Member 3 (Branch: feat/m3-verification)

Generates publication-quality CSV tables, Matplotlib PNG charts, and
cycle-by-cycle execution tables in `docs/report/`:
  1. fig1_ipc_cycles.png          — IPC & Total Cycles (Scalar M1 vs Policy A/B/C, Progs 1–4)
  2. fig2_stall_breakdown.png     — Stall Breakdown Stacked Bar (Data/Struct/Branch/Active)
  3. fig3_prog2_rename_alu_width.png — Program 2 Renaming & ALU Width (NUM_INT_ALU=1,2,4)
  4. fig4_sensitivity_sweeps.png  — Policy C Sweeps (FP_LAT, IQ_SIZE, ROB_SIZE, BP_MODE)
  5. fig5_unrolling_fu_util.png   — Program 4 Loop Unrolling (x1/x2/x4) & FU Utilization
  6. trace_prog1_inorder_vs_ooo.{md,csv} & trace_prog2_before_vs_after_rename.{md,csv}

Usage:
    python3 scripts/plot_results.py
    python3 scripts/plot_results.py --from-csv docs/report
"""

from __future__ import annotations

import argparse
import csv
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

from asm import assemble_file, disassemble_word  # noqa: E402
from run_regression import (  # noqa: E402
    BUILD_DIR,
    PROGRAMS_DIR,
    compile_tb,
    detect_implemented_policies,
    parse_tb_dump,
)

REPORT_DIR = REPO_ROOT / "docs" / "report"

MANDATORY_PROGS = [
    ("Prog1 (Dep-12)", "prog1_dep_12inst"),
    ("Prog2 (Ren-8)", "prog2_rename_8inst"),
    ("Prog3 (Bubble)", "prog3_bubblesort"),
    ("Prog4 (Arr-x1)", "prog4_array_x1"),
    ("Prog4 (Arr-x2)", "prog4_array_x2"),
    ("Prog4 (Arr-x4)", "prog4_array_x4"),
]


def _import_plt():
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    plt.rcParams.update(
        {
            "figure.dpi": 150,
            "axes.grid": True,
            "grid.alpha": 0.3,
            "font.size": 10,
            "axes.titlesize": 11,
            "axes.labelsize": 10,
        }
    )
    return plt


def run_benchmark_point(
    prog_stem: str,
    fetch_width: int,
    policy: int,
    num_int_alu: int = 2,
    fp_latency: int = 3,
    iq_size: int = 16,
    rob_size: int = 32,
    bp_mode: int = 1,
    vvp_cache: Optional[Dict[str, Path]] = None,
    trace_out: Optional[Path] = None,
) -> Dict[str, float]:
    asm_path = PROGRAMS_DIR / f"{prog_stem}.asm"
    reg_path = PROGRAMS_DIR / f"{prog_stem}.reg.hex"
    dmem_path = PROGRAMS_DIR / f"{prog_stem}.dmem.hex"

    hex_dir = BUILD_DIR / "plot_hex"
    hex_dir.mkdir(parents=True, exist_ok=True)
    imem_hex = hex_dir / f"{prog_stem}.hex"
    assemble_file(asm_path, imem_hex)

    vvp_path = compile_tb(
        fetch_width=fetch_width,
        policy=policy,
        num_int_alu=num_int_alu,
        fp_latency=fp_latency,
        iq_size=iq_size,
        rob_size=rob_size,
        bp_mode=bp_mode,
        reg_init_hex=reg_path if reg_path.exists() else None,
        vvp_cache=vvp_cache,
    )

    dump_path = (
        BUILD_DIR
        / f"plot_{prog_stem}_fw{fetch_width}_p{policy}_alu{num_int_alu}_fp{fp_latency}_iq{iq_size}_rob{rob_size}_bp{bp_mode}.txt"
    )
    cmd = [
        "vvp",
        str(vvp_path),
        f"+IMEM_HEX={imem_hex.as_posix()}",
        f"+DUMP_OUT={dump_path.as_posix()}",
    ]
    if dmem_path.exists():
        cmd.append(f"+DMEM_HEX={dmem_path.as_posix()}")
    if trace_out is not None:
        trace_out.parent.mkdir(parents=True, exist_ok=True)
        cmd.append(f"+TRACE_OUT={trace_out.as_posix()}")

    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True)
    if proc.returncode != 0 or not dump_path.exists():
        raise RuntimeError(
            f"Simulation failed for {prog_stem} (fw={fetch_width}, p={policy}): {proc.stderr}"
        )

    parsed = parse_tb_dump(dump_path)
    perf: Dict[str, int] = parsed["perf"]  # type: ignore[assignment]
    total = float(perf.get("TOTAL_CYCLES", 0))
    cmt = float(perf.get("COMMITTED_INSTS", 0))
    s_data = float(perf.get("STALL_DATA_CYCLES", 0))
    s_struct = float(perf.get("STALL_STRUCT_CYCLES", 0))
    s_br = float(perf.get("STALL_BRANCH_CYCLES", 0))
    fu_int = float(perf.get("FU_INT_ACTIVE_CYCLES", 0))
    fu_fp = float(perf.get("FU_FP_ACTIVE_CYCLES", 0))
    fu_lsu = float(perf.get("FU_LSU_ACTIVE_CYCLES", 0))

    ipc = (cmt / total) if total > 0 else 0.0
    cpi = (total / cmt) if cmt > 0 else 0.0
    return {
        "total_cycles": total,
        "committed_insts": cmt,
        "ipc": ipc,
        "cpi": cpi,
        "stall_data": s_data,
        "stall_struct": s_struct,
        "stall_branch": s_br,
        "active_cycles": max(0.0, total - (s_data + s_struct + s_br)),
        "fu_int_util": (fu_int / total) if total > 0 else 0.0,
        "fu_fp_util": (fu_fp / total) if total > 0 else 0.0,
        "fu_lsu_util": (fu_lsu / total) if total > 0 else 0.0,
    }


def write_csv(path: Path, fieldnames: List[str], rows: List[Dict[str, object]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=fieldnames)
        writer.writeheader()
        writer.writerows(rows)


def read_csv(path: Path) -> List[Dict[str, str]]:
    with path.open("r", newline="", encoding="utf-8") as fh:
        return list(csv.DictReader(fh))


def format_trace_table(
    title: str,
    traces: List[Tuple[str, Path]],
    md_out: Path,
    csv_out: Path,
) -> None:
    """Convert `+TRACE_OUT` logs from `tb_cpu_top.v` into Markdown & CSV tables."""
    md_lines = [f"# {title}", ""]
    csv_rows: List[Dict[str, object]] = []

    for label, tpath in traces:
        md_lines.append(f"## {label}")
        md_lines.append("")
        md_lines.append(
            "| Cycle | F0_PC | F0_Inst | F1_PC | F1_Inst | Commit | Stall(D/S/B) | FU(Int/FP/LSU) |"
        )
        md_lines.append("|---:|---|---|---|---|---:|---|---|")

        if not tpath.exists():
            md_lines.append("| — | (trace not generated) | | | | | | |")
            md_lines.append("")
            continue

        for raw in tpath.read_text(encoding="utf-8").splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or line.startswith("CYCLE"):
                continue
            parts = [p.strip() for p in line.split(",")]
            if len(parts) < 12:
                continue
            (
                cyc,
                f0_v,
                f0_pc,
                f0_word,
                f1_v,
                f1_pc,
                f1_word,
                cmt,
                sd,
                ss,
                sb,
                fi,
                ff,
                fl,
            ) = parts[:14]
            f0_dis = (
                disassemble_word(int(f0_word, 16), int(f0_pc, 16)) if f0_v == "1" else "—"
            )
            f1_dis = (
                disassemble_word(int(f1_word, 16), int(f1_pc, 16)) if f1_v == "1" else "—"
            )
            f0_pc_s = f"0x{f0_pc}" if f0_v == "1" else "—"
            f1_pc_s = f"0x{f1_pc}" if f1_v == "1" else "—"
            stall_s = f"{sd}/{ss}/{sb}"
            fu_s = f"{fi}/{ff}/{fl}"
            md_lines.append(
                f"| {cyc} | `{f0_pc_s}` | `{f0_dis}` | `{f1_pc_s}` | `{f1_dis}` | {cmt} | {stall_s} | {fu_s} |"
            )
            csv_rows.append(
                {
                    "config": label,
                    "cycle": cyc,
                    "f0_pc": f0_pc_s,
                    "f0_inst": f0_dis,
                    "f1_pc": f1_pc_s,
                    "f1_inst": f1_dis,
                    "commit": cmt,
                    "stall_d_s_b": stall_s,
                    "fu_int_fp_lsu": fu_s,
                }
            )
        md_lines.append("")

    md_out.parent.mkdir(parents=True, exist_ok=True)
    md_out.write_text("\n".join(md_lines), encoding="utf-8")
    write_csv(
        csv_out,
        [
            "config",
            "cycle",
            "f0_pc",
            "f0_inst",
            "f1_pc",
            "f1_inst",
            "commit",
            "stall_d_s_b",
            "fu_int_fp_lsu",
        ],
        csv_rows,
    )


def plot_all_from_csv(report_dir: Path) -> None:
    plt = _import_plt()

    # 1. IPC & Total Cycles (Scalar M1 vs Policy A/B/C)
    t1 = report_dir / "table1_ipc_cycles.csv"
    if t1.exists():
        rows = read_csv(t1)
        progs = list(dict.fromkeys(r["program"] for r in rows))
        configs = list(dict.fromkeys(r["config"] for r in rows))
        fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(13, 5))
        x = list(range(len(progs)))
        w = 0.8 / max(1, len(configs))

        for ci, cfg in enumerate(configs):
            lookup = {r["program"]: r for r in rows if r["config"] == cfg}
            ipcs = [float(lookup[p]["ipc"]) if p in lookup else 0.0 for p in progs]
            cycs = [float(lookup[p]["total_cycles"]) if p in lookup else 0.0 for p in progs]
            offs = [xi + (ci - (len(configs) - 1) / 2.0) * w for xi in x]
            ax1.bar(offs, ipcs, width=w, label=cfg)
            ax2.bar(offs, cycs, width=w, label=cfg)

        ax1.set_title("IPC Across Mandatory Benchmarks")
        ax1.set_ylabel("IPC (Committed Insts / Cycle)")
        ax1.set_xticks(x)
        ax1.set_xticklabels(progs, rotation=20, ha="right")
        ax1.legend()

        ax2.set_title("Total Execution Cycles")
        ax2.set_ylabel("Cycles")
        ax2.set_xticks(x)
        ax2.set_xticklabels(progs, rotation=20, ha="right")
        ax2.legend()

        fig.tight_layout()
        fig.savefig(report_dir / "fig1_ipc_cycles.png")
        plt.close(fig)

    # 2. Stall Breakdown Stacked Bar Chart
    t2 = report_dir / "table2_stalls.csv"
    if t2.exists():
        rows = read_csv(t2)
        labels = [f"{r['program']}\n({r['config']})" for r in rows]
        active = [float(r["active_cycles"]) for r in rows]
        s_data = [float(r["stall_data"]) for r in rows]
        s_struct = [float(r["stall_struct"]) for r in rows]
        s_br = [float(r["stall_branch"]) for r in rows]

        fig, ax = plt.subplots(figsize=(max(10, len(labels) * 0.65), 5))
        x = list(range(len(labels)))
        ax.bar(x, active, label="Active / Useful")
        ax.bar(x, s_data, bottom=active, label="Data Stall")
        b2 = [a + d for a, d in zip(active, s_data)]
        ax.bar(x, s_struct, bottom=b2, label="Structural Stall")
        b3 = [b + s for b, s in zip(b2, s_struct)]
        ax.bar(x, s_br, bottom=b3, label="Branch Stall")

        ax.set_title("Cycle Breakdown: Active vs Data / Structural / Branch Stalls")
        ax.set_ylabel("Cycles")
        ax.set_xticks(x)
        ax.set_xticklabels(labels, rotation=35, ha="right", fontsize=8)
        ax.legend()
        fig.tight_layout()
        fig.savefig(report_dir / "fig2_stall_breakdown.png")
        plt.close(fig)

    # 3. Renaming & ALU Width Study (Program 2: NUM_INT_ALU = 1, 2, 4)
    t3 = report_dir / "table3_prog2_alu_width.csv"
    if t3.exists():
        rows = read_csv(t3)
        alus = sorted({int(r["num_int_alu"]) for r in rows})
        policies = list(dict.fromkeys(r["config"] for r in rows))
        fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(11, 4.5))
        x = list(range(len(alus)))
        w = 0.8 / max(1, len(policies))

        for pi, pol in enumerate(policies):
            lookup = {int(r["num_int_alu"]): r for r in rows if r["config"] == pol}
            ipcs = [float(lookup[a]["ipc"]) if a in lookup else 0.0 for a in alus]
            cycs = [float(lookup[a]["total_cycles"]) if a in lookup else 0.0 for a in alus]
            offs = [xi + (pi - (len(policies) - 1) / 2.0) * w for xi in x]
            ax1.bar(offs, ipcs, width=w, label=pol)
            ax2.bar(offs, cycs, width=w, label=pol)

        ax1.set_title("Program 2 (Renaming): IPC vs NUM_INT_ALU")
        ax1.set_xlabel("NUM_INT_ALU")
        ax1.set_ylabel("IPC")
        ax1.set_xticks(x)
        ax1.set_xticklabels([str(a) for a in alus])
        ax1.legend()

        ax2.set_title("Program 2 (Renaming): Cycles vs NUM_INT_ALU")
        ax2.set_xlabel("NUM_INT_ALU")
        ax2.set_ylabel("Total Cycles")
        ax2.set_xticks(x)
        ax2.set_xticklabels([str(a) for a in alus])
        ax2.legend()

        fig.tight_layout()
        fig.savefig(report_dir / "fig3_prog2_rename_alu_width.png")
        plt.close(fig)

    # 4. Sensitivity Sweeps (Policy C)
    t4 = report_dir / "table4_sensitivity.csv"
    if t4.exists():
        rows = read_csv(t4)
        sweeps = list(dict.fromkeys(r["sweep"] for r in rows))
        fig, axes = plt.subplots(1, max(1, len(sweeps)), figsize=(4 * max(1, len(sweeps)), 4.2))
        if len(sweeps) == 1:
            axes = [axes]
        for ax, sw in zip(axes, sweeps):
            sub = [r for r in rows if r["sweep"] == sw]
            labels = [r["setting"] for r in sub]
            ipcs = [float(r["ipc"]) for r in sub]
            ax.bar(labels, ipcs)
            ax.set_title(sw)
            ax.set_ylabel("IPC")
            ax.tick_params(axis="x", rotation=20)
        fig.suptitle("Policy C Microarchitectural Sensitivity Sweeps", y=1.02)
        fig.tight_layout()
        fig.savefig(report_dir / "fig4_sensitivity_sweeps.png", bbox_inches="tight")
        plt.close(fig)

    # 5. Loop Unrolling Speedup & FU Utilization (Program 4)
    t5 = report_dir / "table5_unrolling_fu.csv"
    if t5.exists():
        rows = read_csv(t5)
        variants = list(dict.fromkeys(r["variant"] for r in rows))
        configs = list(dict.fromkeys(r["config"] for r in rows))
        fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(12, 4.8))
        x = list(range(len(variants)))
        w = 0.8 / max(1, len(configs))

        for ci, cfg in enumerate(configs):
            lookup = {r["variant"]: r for r in rows if r["config"] == cfg}
            base = float(lookup[variants[0]]["total_cycles"]) if variants[0] in lookup else 1.0
            speedups = [
                (base / float(lookup[v]["total_cycles"]))
                if v in lookup and float(lookup[v]["total_cycles"]) > 0
                else 0.0
                for v in variants
            ]
            offs = [xi + (ci - (len(configs) - 1) / 2.0) * w for xi in x]
            ax1.bar(offs, speedups, width=w, label=cfg)

        ax1.set_title("Program 4 Loop Unrolling Speedup (vs x1)")
        ax1.set_ylabel("Speedup (x)")
        ax1.set_xticks(x)
        ax1.set_xticklabels(variants)
        ax1.legend()

        # FU Utilization for highest available policy
        best_cfg = configs[-1]
        sub = [r for r in rows if r["config"] == best_cfg]
        vx = list(range(len(sub)))
        ax2.bar([i - 0.25 for i in vx], [float(r["fu_int_util"]) * 100 for r in sub], 0.25, label="Int ALU")
        ax2.bar(vx, [float(r["fu_fp_util"]) * 100 for r in sub], 0.25, label="FP ALU")
        ax2.bar([i + 0.25 for i in vx], [float(r["fu_lsu_util"]) * 100 for r in sub], 0.25, label="LSU")
        ax2.set_title(f"Program 4 FU Utilization ({best_cfg})")
        ax2.set_ylabel("Active Cycles (%)")
        ax2.set_xticks(vx)
        ax2.set_xticklabels([r["variant"] for r in sub])
        ax2.legend()

        fig.tight_layout()
        fig.savefig(report_dir / "fig5_unrolling_fu_util.png")
        plt.close(fig)


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="ECE447 Benchmark Sweep, Matplotlib Charts & Cycle Trace Generator"
    )
    parser.add_argument(
        "--from-csv",
        type=Path,
        default=None,
        help="Skip RTL simulation and regenerate PNG charts from existing CSVs in this folder",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        default=REPORT_DIR,
        help="Output directory for CSVs, PNGs, and trace tables (default: docs/report)",
    )
    args = parser.parse_args(argv)
    out_dir: Path = args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.from_csv is not None:
        plot_all_from_csv(args.from_csv)
        print(f"[PLOTS] Regenerated PNG charts from CSVs in {args.from_csv}")
        return 0

    if shutil.which("iverilog") is None or shutil.which("vvp") is None:
        print("[PLOTS] iverilog/vvp not found on PATH — cannot run RTL benchmark sweeps.")
        return 1

    detected = detect_implemented_policies()
    if not detected:
        print(
            "[PLOTS] Detected Wave 1 stub RTL cores — wait until Wave 2/3 cores are merged, "
            "or run with --from-csv <dir>."
        )
        return 0

    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    vvp_cache: Dict[str, Path] = {}

    cfg_labels = {
        (1, 0): "Scalar-M1",
        (2, 0): "Policy-A",
        (2, 1): "Policy-B",
        (2, 2): "Policy-C",
    }

    # 1 & 2. Mandatory Benchmarks across all detected policies
    rows_t1: List[Dict[str, object]] = []
    rows_t2: List[Dict[str, object]] = []
    for prog_label, stem in MANDATORY_PROGS:
        for fw, pol in detected:
            cfg_name = cfg_labels[(fw, pol)]
            m = run_benchmark_point(stem, fw, pol, vvp_cache=vvp_cache)
            rows_t1.append(
                {
                    "program": prog_label,
                    "config": cfg_name,
                    "total_cycles": int(m["total_cycles"]),
                    "committed_insts": int(m["committed_insts"]),
                    "ipc": f"{m['ipc']:.4f}",
                    "cpi": f"{m['cpi']:.4f}",
                }
            )
            rows_t2.append(
                {
                    "program": prog_label,
                    "config": cfg_name,
                    "active_cycles": int(m["active_cycles"]),
                    "stall_data": int(m["stall_data"]),
                    "stall_struct": int(m["stall_struct"]),
                    "stall_branch": int(m["stall_branch"]),
                }
            )

    write_csv(
        out_dir / "table1_ipc_cycles.csv",
        ["program", "config", "total_cycles", "committed_insts", "ipc", "cpi"],
        rows_t1,
    )
    write_csv(
        out_dir / "table2_stalls.csv",
        ["program", "config", "active_cycles", "stall_data", "stall_struct", "stall_branch"],
        rows_t2,
    )

    # 3. Program 2 Renaming & ALU Width Study (NUM_INT_ALU = 1, 2, 4)
    rows_t3: List[Dict[str, object]] = []
    for fw, pol in [c for c in detected if c[0] == 2]:
        cfg_name = cfg_labels[(fw, pol)]
        for n_alu in (1, 2, 4):
            m = run_benchmark_point(
                "prog2_rename_8inst", fw, pol, num_int_alu=n_alu, vvp_cache=vvp_cache
            )
            rows_t3.append(
                {
                    "config": cfg_name,
                    "num_int_alu": n_alu,
                    "total_cycles": int(m["total_cycles"]),
                    "committed_insts": int(m["committed_insts"]),
                    "ipc": f"{m['ipc']:.4f}",
                }
            )
    if rows_t3:
        write_csv(
            out_dir / "table3_prog2_alu_width.csv",
            ["config", "num_int_alu", "total_cycles", "committed_insts", "ipc"],
            rows_t3,
        )

    # 4. Sensitivity Sweeps (Policy C)
    if (2, 2) in detected:
        rows_t4: List[Dict[str, object]] = []
        sweep_specs = [
            ("FP_LATENCY (Prog1)", "prog1_dep_12inst", [("FP=1", {"fp_latency": 1}), ("FP=3", {"fp_latency": 3})]),
            ("IQ_SIZE (Prog4-x4)", "prog4_array_x4", [("IQ=8", {"iq_size": 8}), ("IQ=16", {"iq_size": 16})]),
            ("ROB_SIZE (Prog4-x4)", "prog4_array_x4", [("ROB=16", {"rob_size": 16}), ("ROB=32", {"rob_size": 32})]),
            ("BP_MODE (Prog3)", "prog3_bubblesort", [("Always-NT", {"bp_mode": 0}), ("BTFN", {"bp_mode": 1})]),
        ]
        for sw_name, stem, variants in sweep_specs:
            for v_label, kwargs in variants:
                m = run_benchmark_point(stem, 2, 2, vvp_cache=vvp_cache, **kwargs)
                rows_t4.append(
                    {
                        "sweep": sw_name,
                        "setting": v_label,
                        "total_cycles": int(m["total_cycles"]),
                        "ipc": f"{m['ipc']:.4f}",
                    }
                )
        write_csv(
            out_dir / "table4_sensitivity.csv",
            ["sweep", "setting", "total_cycles", "ipc"],
            rows_t4,
        )

    # 5. Program 4 Loop Unrolling & FU Utilization
    rows_t5: List[Dict[str, object]] = []
    for var_label, stem in [("x1", "prog4_array_x1"), ("x2", "prog4_array_x2"), ("x4", "prog4_array_x4")]:
        for fw, pol in detected:
            cfg_name = cfg_labels[(fw, pol)]
            m = run_benchmark_point(stem, fw, pol, vvp_cache=vvp_cache)
            rows_t5.append(
                {
                    "variant": var_label,
                    "config": cfg_name,
                    "total_cycles": int(m["total_cycles"]),
                    "ipc": f"{m['ipc']:.4f}",
                    "fu_int_util": f"{m['fu_int_util']:.4f}",
                    "fu_fp_util": f"{m['fu_fp_util']:.4f}",
                    "fu_lsu_util": f"{m['fu_lsu_util']:.4f}",
                }
            )
    write_csv(
        out_dir / "table5_unrolling_fu.csv",
        ["variant", "config", "total_cycles", "ipc", "fu_int_util", "fu_fp_util", "fu_lsu_util"],
        rows_t5,
    )

    # 6. Cycle-by-Cycle Execution Tables (Program 1 & Program 2)
    trace_dir = BUILD_DIR / "traces"
    p1_traces: List[Tuple[str, Path]] = []
    for fw, pol in [c for c in detected if c in ((2, 0), (2, 1), (2, 2))]:
        tp = trace_dir / f"prog1_fw{fw}_p{pol}.csv"
        run_benchmark_point("prog1_dep_12inst", fw, pol, fp_latency=1, vvp_cache=vvp_cache, trace_out=tp)
        p1_traces.append((f"{cfg_labels[(fw, pol)]} (FP_LAT=1)", tp))
    format_trace_table(
        "Program 1 (12-Instruction Dependency Test) — Cycle-by-Cycle Execution",
        p1_traces,
        out_dir / "trace_prog1_inorder_vs_ooo.md",
        out_dir / "trace_prog1_inorder_vs_ooo.csv",
    )

    p2_traces: List[Tuple[str, Path]] = []
    for fw, pol in [c for c in detected if c in ((2, 0), (2, 1), (2, 2))]:
        for n_alu in (2, 4):
            tp = trace_dir / f"prog2_fw{fw}_p{pol}_alu{n_alu}.csv"
            run_benchmark_point(
                "prog2_rename_8inst", fw, pol, num_int_alu=n_alu, vvp_cache=vvp_cache, trace_out=tp
            )
            p2_traces.append((f"{cfg_labels[(fw, pol)]}, NUM_INT_ALU={n_alu}", tp))
    format_trace_table(
        "Program 2 (8-Instruction Renaming Test) — Cycle-by-Cycle Execution",
        p2_traces,
        out_dir / "trace_prog2_before_vs_after_rename.md",
        out_dir / "trace_prog2_before_vs_after_rename.csv",
    )

    plot_all_from_csv(out_dir)
    print(f"[PLOTS] Generated CSVs, PNG figures, and cycle-by-cycle tables in {out_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
