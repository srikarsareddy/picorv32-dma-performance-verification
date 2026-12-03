#!/usr/bin/env python3
"""
Unified Regression & Coverage Runner for PicoRV32 UVM + Spike Lockstep (Verilator 5.032).

Builds two parameterized Verilator binaries in persistent WSL2 ext4 cache:
  - Vtb_top      (ENABLE_IRQ_DUT=0 -> full RV32IMC + Zicntr lockstep against Spike)
  - Vtb_top_irq  (ENABLE_IRQ_DUT=1 -> custom-0 IRQ controller + timer verification)

Tiers:
  --tier smoke    : 12 fast directed/reset/IRQ checks + 2 random seeds (~3s runtime)
  --tier standard : all 17 directed/stress/trap/reset/IRQ tests + 25 random seeds x 400 insns
  --tier closure  : all 17 directed/stress/trap/reset/IRQ tests + 100 random seeds x 600 insns (>60k insns)
"""

import argparse
import concurrent.futures
import csv
import json
import os
import re
import shutil
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SIM_DIR = ROOT / "sim"
REPORTS_FINAL = ROOT / "reports" / "final"
REPORTS_DIR = ROOT / "reports"
CACHE_BASE = Path("/home/srikar_reddy/.cache/picorv32_sim_build/final")
BIN_STD = CACHE_BASE / "obj_std" / "Vtb_top"
BIN_IRQ = CACHE_BASE / "obj_irq" / "Vtb_top_irq"
SCRATCH = Path("/home/srikar_reddy/.cache/picorv32_sim_build/final_runs")


def run_cmd(cmd, cwd=None, timeout=300):
    t0 = time.monotonic()
    p = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr, time.monotonic() - t0


def build_binaries(rebuild=False):
    for name, obj_dir, bin_path, extra in [
        ("Vtb_top (std)", CACHE_BASE / "obj_std", BIN_STD, []),
        ("Vtb_top_irq (ENABLE_IRQ_DUT=1)", CACHE_BASE / "obj_irq", BIN_IRQ, ["-GENABLE_IRQ_DUT=1"]),
    ]:
        if rebuild and obj_dir.exists():
            shutil.rmtree(obj_dir)
        if bin_path.exists():
            continue
        obj_dir.mkdir(parents=True, exist_ok=True)
        print(f"[BUILD] Compiling {name} with Verilator 5.032...")
        cmd = [
            "verilator", "--binary", "-j", "0", "--timing", "--assert", "--no-stop-fail",
            "--coverage-line", "--coverage-toggle", "--coverage-user",
            "-Wno-WIDTHEXPAND", "-Wno-WIDTHTRUNC", "-Wno-UNUSEDSIGNAL",
            "-Wno-UNUSEDPARAM", "-Wno-PINCONNECTEMPTY", "-Wno-CASEINCOMPLETE",
            "-Wno-CASEOVERLAP", "-Wno-TIMESCALEMOD", "-Wno-CONSTRAINTIGN",
            "-Wno-INITIALDLY", "-Wno-REALCVT",
            "-CFLAGS", "-std=c++17 -O2",
            "-f", "files_verilator.f", "--top-module", "tb_top",
        ] + extra + ["-Mdir", str(obj_dir), "-o", bin_path.name]
        rc, out, err, dt = run_cmd(cmd, cwd=str(SIM_DIR), timeout=360)
        if rc != 0 or not bin_path.exists():
            print(out[-2500:])
            print(err[-2500:])
            raise SystemExit(f"[BUILD] Failed building {name} (rc={rc})")
        print(f"[BUILD] Ready {bin_path.name} in {dt:.2f}s")


def get_tests_for_tier(tier: str) -> list[dict]:
    dh = SIM_DIR / "directed_hex"
    directed = [
        {"test": "base_test",                "hex": str(SIM_DIR / "sanity.hex"),          "seed": 1, "irq": False},
        {"test": "hazard_csr_test",          "hex": str(SIM_DIR / "hazard_csr_test.hex"), "seed": 1, "irq": False},
        {"test": "misaligned_trap_test",     "hex": str(SIM_DIR / "misaligned_trap_test.hex"), "seed": 1, "irq": False},
        {"test": "misaligned_half_trap_test","hex": str(dh / "misaligned_half_trap.hex"), "seed": 1, "irq": False},
        {"test": "illegal_insn_trap_test",   "hex": str(dh / "illegal_insn_trap.hex"),    "seed": 1, "irq": False},
        {"test": "csr_counter_test",         "hex": str(dh / "csr_counters.hex"),         "seed": 1, "irq": False},
        {"test": "misaligned_store_trap_test","hex": str(dh / "misaligned_store_trap.hex"),"seed": 1, "irq": False},
        {"test": "ecall_trap_test",          "hex": str(dh / "ecall_trap.hex"),           "seed": 1, "irq": False},
        {"test": "rv32i_alu_branches_test",  "hex": str(dh / "rv32i_alu_branches.hex"),   "seed": 1, "irq": False},
        {"test": "rv32i_jumps_upper_test",   "hex": str(dh / "rv32i_jumps_upper.hex"),    "seed": 1, "irq": False},
        {"test": "rv32im_corner_test",       "hex": str(dh / "rv32im_corners.hex"),       "seed": 1, "irq": False},
        {"test": "rv32c_compressed_test",    "hex": str(dh / "rv32c_compressed.hex"),     "seed": 1, "irq": False},
        {"test": "mem_edge_stress_test",     "hex": str(dh / "mem_edge_stress.hex"),      "seed": 1, "irq": False},
        {"test": "mem_zero_wait_test",       "hex": str(dh / "mem_edge_stress.hex"),      "seed": 1, "irq": False},
        {"test": "mem_long_stall_test",      "hex": str(dh / "mem_edge_stress.hex"),      "seed": 1, "irq": False},
        {"test": "mem_backpressure_test",    "hex": str(dh / "rv32im_corners.hex"),       "seed": 2, "irq": False},
        {"test": "reset_mid_exec_test",      "hex": str(dh / "rv32im_corners.hex"),       "seed": 3, "irq": False, "extra": ["+MID_RESET_CYCLE=80"]},
        {"test": "irq_basic_test",           "hex": str(dh / "irq_controller.hex"),       "seed": 1, "irq": True},
        {"test": "irq_masked_test",          "hex": str(dh / "irq_controller.hex"),       "seed": 2, "irq": True},
        {"test": "irq_timer_test",           "hex": str(dh / "irq_timer.hex"),            "seed": 1, "irq": True},
    ]
    if tier == "smoke":
        smoke_names = {
            "base_test", "hazard_csr_test", "misaligned_half_trap_test",
            "rv32i_alu_branches_test", "rv32im_corner_test", "rv32c_compressed_test",
            "mem_edge_stress_test", "reset_mid_exec_test", "irq_basic_test", "irq_timer_test",
        }
        runs = [dict(t) for t in directed if t["test"] in smoke_names]
        for s in (1, 2):
            runs.append({"test": "rand_prog_test", "hex": "", "seed": s, "n_insns": 250, "irq": False})
        return runs
    if tier == "standard":
        runs = [dict(t) for t in directed]
        for s in range(1, 26):
            runs.append({"test": "rand_prog_test", "hex": "", "seed": s, "n_insns": 400, "irq": False})
        return runs
    # closure tier (>= 60,000 instructions)
    runs = [dict(t) for t in directed]
    for s in range(1, 101):
        runs.append({"test": "rand_prog_test", "hex": "", "seed": s, "n_insns": 600, "irq": False})
    return runs


def execute_one(job: tuple[int, dict, Path]) -> dict:
    idx, t, scratch_dir = job
    tname = t["test"]
    seed = t["seed"]
    bin_path = BIN_IRQ if t.get("irq") else BIN_STD
    wdir = scratch_dir / f"{idx:03d}_{tname}_s{seed}"
    wdir.mkdir(parents=True, exist_ok=True)
    stats_p = wdir / "stats.json"
    cov_p = wdir / "cov.json"
    dat_p = wdir / "cov.dat"

    cmd = [
        str(bin_path),
        f"+verilator+seed+{seed}",
        f"+verilator+coverage+file+{dat_p}",
        f"+UVM_TESTNAME={tname}",
        "+UVM_VERBOSITY=UVM_LOW",
        f"+STATS_JSON={stats_p}",
        f"+COV_JSON={cov_p}",
        "+MAX_CYCLES=300000",
    ]
    if t.get("hex"):
        cmd.append(f"+HEX_FILE={t['hex']}")
    else:
        n_insns = t.get("n_insns", 400)
        cmd.append(f"+NUM_RAND_INSNS={n_insns}")
        cmd.append(f"+GEN_HEX={wdir / f'rand_s{seed}.hex'}")
    for ex in t.get("extra", []):
        cmd.append(ex)

    rc, out, err, dt = run_cmd(cmd, cwd=str(wdir), timeout=120)
    (wdir / "sim.log").write_text(out + "\n" + err)

    stats = json.loads(stats_p.read_text()) if stats_p.exists() else {}
    cov = json.loads(cov_p.read_text()) if cov_p.exists() else {}

    m_err = re.search(r"UVM_ERROR\s*:\s*(\d+)", out)
    m_fat = re.search(r"UVM_FATAL\s*:\s*(\d+)", out)
    uvm_err = int(m_err.group(1)) if m_err else 0
    uvm_fat = int(m_fat.group(1)) if m_fat else 0
    comb = out + "\n" + err
    sva_fail = comb.count("Assertion failed") + comb.count("%Error:")
    passed = (rc == 0) and (uvm_err == 0) and (uvm_fat == 0) and (sva_fail == 0) and ("Spike lockstep co-simulation : PASSED" in out)

    return {
        "idx": idx,
        "test_name": tname,
        "seed": seed,
        "irq_dut": bool(t.get("irq")),
        "status": "PASS" if passed else "FAIL",
        "rc": rc,
        "wall_time_s": round(dt, 4),
        "sim_time_ps": stats.get("sim_time_ps", 0),
        "retired_insns": stats.get("n_checked", 0),
        "strict_compared": stats.get("n_strict_compared", 0),
        "counter_syncs": stats.get("n_counter_sync", 0),
        "mismatches": stats.get("n_mismatch", 0),
        "compressed": stats.get("n_compressed", 0),
        "loads": stats.get("n_loads", 0),
        "stores": stats.get("n_stores", 0),
        "traps": stats.get("n_traps", 0),
        "resets": stats.get("n_resets", 0),
        "uvm_errors": uvm_err,
        "uvm_fatals": uvm_fat,
        "sva_failures": sva_fail,
        "v1_cov_pct": cov.get("v1_baseline", {}).get("pct", 0.0),
        "v2_cov_pct": cov.get("v2_expanded", {}).get("pct", 0.0),
        "cov": cov,
        "isa_counts": stats.get("isa_counts", {}),
        "dat_path": str(dat_p) if dat_p.exists() else "",
        "log_path": str(wdir / "sim.log"),
    }


def parse_rtl_and_sva(merged_dat: Path, ann_dir: Path, lcov_info: Path):
    ann_rtl = ann_dir / "picorv32.v"
    lines_total = lines_hit = 0
    core_total = core_hit = 0
    fsm_states = set()
    if ann_rtl.exists():
        for idx, line in enumerate(ann_rtl.read_text(errors="replace").splitlines(), 1):
            m = re.match(r"^\s*([%~ ])(\d{6})\s+(.*)$", line)
            if m:
                hits = int(m.group(2))
                lines_total += 1
                if hits > 0:
                    lines_hit += 1
                if idx <= 2095:
                    core_total += 1
                    if hits > 0:
                        core_hit += 1
                sm = re.search(r"(cpu_state_\w+)\s*:", m.group(3))
                if sm and hits > 0:
                    fsm_states.add(sm.group(1))

    brf = brh = 0
    in_p = False
    if lcov_info.exists():
        for line in lcov_info.read_text(errors="replace").splitlines():
            if line.startswith("SF:"):
                in_p = line.endswith("picorv32.v")
            elif in_p:
                if line.startswith("BRF:"):
                    brf += int(line.split(":")[1])
                elif line.startswith("BRH:"):
                    brh += int(line.split(":")[1])

    tgl_tot = tgl_hit = br_tot = br_hit = 0
    user_covers = {}
    for line in merged_dat.read_text(errors="replace").splitlines():
        m = re.match(r"^C '([^']+)' (\d+)$", line.strip())
        if not m:
            continue
        meta, cnt = m.groups()[0], int(m.groups()[1])
        fields = {}
        for kv in meta.split("\x01"):
            if "\x02" in kv:
                k, v = kv.split("\x02", 1)
                fields[k] = v
        fn = fields.get("f", "")
        page = fields.get("page", "")
        obj = fields.get("o", "")
        if fn.endswith("picorv32.v"):
            if page.startswith("v_toggle"):
                tgl_tot += 1
                if cnt > 0:
                    tgl_hit += 1
            elif page.startswith("v_branch"):
                br_tot += 1
                if cnt > 0:
                    br_hit += 1
        elif page.startswith("v_user"):
            key = f"{Path(fn).name}:{fields.get('l','')}:{obj or fields.get('h','')}"
            user_covers[key] = user_covers.get(key, 0) + cnt

    return {
        "full_file_lines_total": lines_total,
        "full_file_lines_hit": lines_hit,
        "full_file_line_pct": round(100.0 * lines_hit / lines_total, 2) if lines_total else 0.0,
        "active_core_lines_total": core_total,
        "active_core_lines_hit": core_hit,
        "active_core_line_pct": round(100.0 * core_hit / core_total, 2) if core_total else 0.0,
        "lcov_brf": brf,
        "lcov_brh": brh,
        "lcov_branch_pct": round(100.0 * brh / brf, 2) if brf else 0.0,
        "verilator_branch_total": br_tot,
        "verilator_branch_hit": br_hit,
        "verilator_branch_pct": round(100.0 * br_hit / br_tot, 2) if br_tot else 0.0,
        "toggle_total": tgl_tot,
        "toggle_hit": tgl_hit,
        "toggle_pct": round(100.0 * tgl_hit / tgl_tot, 2) if tgl_tot else 0.0,
        "fsm_states_total": 8,
        "fsm_states_hit": sorted(fsm_states),
        "fsm_state_pct": round(100.0 * len(fsm_states) / 8, 2),
        "condition_expr_pct": "NOT_SUPPORTED (Verilator 5.032)",
        "sva_cover_points": user_covers,
        "sva_cover_total": len(user_covers),
        "sva_cover_hit": sum(1 for v in user_covers.values() if v > 0),
    }


def run_suite(tests: list[dict], workers: int, out_label: str = "final", save_outputs: bool = True) -> dict:
    if SCRATCH.exists():
        shutil.rmtree(SCRATCH)
    SCRATCH.mkdir(parents=True, exist_ok=True)

    t0 = time.monotonic()
    jobs = [(i, t, SCRATCH) for i, t in enumerate(tests)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=workers) as ex:
        results = list(ex.map(execute_one, jobs))
    wall_parallel_s = time.monotonic() - t0
    results.sort(key=lambda r: r["idx"])

    merged_v1 = {}
    merged_v2 = {}
    merged_isa = {}
    dat_std = []
    dat_irq = []

    for r in results:
        cov = r.pop("cov")
        for k, v in cov.get("v1_baseline", {}).get("bins", {}).items():
            merged_v1[k] = merged_v1.get(k, 0) + v
        for k, v in cov.get("v2_expanded", {}).get("bins", {}).items():
            merged_v2[k] = merged_v2.get(k, 0) + v
        for k, v in r.pop("isa_counts").items():
            merged_isa[k] = merged_isa.get(k, 0) + v
        dp = r.pop("dat_path")
        if dp:
            if r["irq_dut"]:
                dat_irq.append(dp)
            else:
                dat_std.append(dp)

    # Merge Verilator .dat cleanly (std + irq share exact picorv32.v source lines)
    all_dat = dat_std + dat_irq
    merged_dat = SCRATCH / f"{out_label}_merged.dat"
    ann_dir = SCRATCH / f"{out_label}_ann"
    lcov_info = SCRATCH / f"{out_label}.info"
    ann_dir.mkdir(exist_ok=True)
    if all_dat:
        subprocess.run(["verilator_coverage", "--write", str(merged_dat)] + all_dat, cwd=str(SIM_DIR), check=True)
        subprocess.run(["verilator_coverage", "--write-info", str(lcov_info), str(merged_dat)], cwd=str(SIM_DIR), check=True)
        subprocess.run(["verilator_coverage", "--annotate", str(ann_dir), str(merged_dat)], cwd=str(SIM_DIR), check=True)
        rtl_sva = parse_rtl_and_sva(merged_dat, ann_dir, lcov_info)
    else:
        rtl_sva = {}

    def group_breakdown(bins_dict, prefixes):
        res = {}
        for name, pfx in prefixes.items():
            ks = [k for k in bins_dict if k.startswith(pfx)]
            h = sum(1 for k in ks if bins_dict[k] > 0)
            res[name] = {"total": len(ks), "hit": h, "pct": round(100.0 * h / len(ks), 2) if ks else 0.0}
        return res

    v1_tot = len(merged_v1)
    v1_hit = sum(1 for v in merged_v1.values() if v > 0)
    v2_tot = len(merged_v2)
    v2_hit = sum(1 for v in merged_v2.values() if v > 0)

    passed_n = sum(1 for r in results if r["status"] == "PASS")
    failed_n = len(results) - passed_n
    tot_insns = sum(r["retired_insns"] for r in results)
    tot_strict = sum(r["strict_compared"] for r in results)
    tot_cnt_sync = sum(r["counter_syncs"] for r in results)
    tot_mism = sum(r["mismatches"] for r in results)
    sum_wall_s = sum(r["wall_time_s"] for r in results)
    tot_sim_cycles = int(sum(r["sim_time_ps"] for r in results) // 10000)

    sva_asserts = 34  # 15 mem_if + 17 rvfi_if + 2 irq_if (after hardening)
    sva_fails = sum(r["sva_failures"] for r in results)

    summary = {
        "stage": out_label,
        "simulator": "Verilator 5.032",
        "reference_iss": "Spike ABI C++17 RV32IMC ISS (spike_rv32imc_stub.cc)",
        "questa_status": "NOT_RUN (vsim/vlog not installed locally)",
        "vcs_status": "NOT_RUN (vcs not installed locally)",
        "runs_executed": len(results),
        "runs_passed": passed_n,
        "runs_failed": failed_n,
        "random_seeds_executed": sum(1 for r in results if r["test_name"] == "rand_prog_test"),
        "total_retired_insns": tot_insns,
        "total_strict_compared": tot_strict,
        "total_counter_syncs": tot_cnt_sync,
        "total_mismatches": tot_mism,
        "total_traps": sum(r["traps"] for r in results),
        "total_resets": sum(r["resets"] for r in results),
        "total_sim_cycles": tot_sim_cycles,
        "parallel_wall_time_s": round(wall_parallel_s, 3),
        "cumulative_cpu_time_s": round(sum_wall_s, 3),
        "throughput_insns_per_s": round(tot_insns / wall_parallel_s, 1) if wall_parallel_s else 0.0,
        "functional_coverage_v1": {
            "total_bins": v1_tot,
            "covered_bins": v1_hit,
            "pct": round(100.0 * v1_hit / v1_tot, 2) if v1_tot else 0.0,
            "groups": group_breakdown(merged_v1, {
                "cg_isa_opcode_operands": "cg1.",
                "cg_mem_access": "cg2.",
                "cg_bus_backpressure": "cg3.",
            }),
        },
        "functional_coverage_v2": {
            "total_bins": v2_tot,
            "covered_bins": v2_hit,
            "pct": round(100.0 * v2_hit / v2_tot, 2) if v2_tot else 0.0,
            "groups": group_breakdown(merged_v2, {
                "isa": "v2.isa.",
                "corners": "v2.corners.",
                "branch": "v2.branch.",
                "hazard": "v2.hazard.",
                "mem": "v2.mem.",
                "trap_irq": "v2.trap_irq.",
            }),
        },
        "rtl_code_coverage": rtl_sva,
        "assertions": {
            "implemented_assertions": sva_asserts,
            "assertion_failures": sva_fails,
            "cover_properties_total": rtl_sva.get("sva_cover_total", 0),
            "cover_properties_hit": rtl_sva.get("sva_cover_hit", 0),
            "cover_points": rtl_sva.get("sva_cover_points", {}),
        },
        "isa_counts": dict(sorted(merged_isa.items())),
        "runs": results,
    }

    if save_outputs:
        REPORTS_FINAL.mkdir(parents=True, exist_ok=True)
        REPORTS_DIR.mkdir(parents=True, exist_ok=True)
        shutil.copy2(merged_dat, REPORTS_FINAL / "final_verilator_cov.dat")
        (REPORTS_FINAL / "final_cov_bins.json").write_text(json.dumps({
            "v1_baseline": merged_v1,
            "v2_expanded": merged_v2,
        }, indent=2))
        (REPORTS_FINAL / "final_summary.json").write_text(json.dumps(summary, indent=2))
        (REPORTS_DIR / "regression_summary.json").write_text(json.dumps(summary, indent=2))

        fieldnames = [
            "idx", "test_name", "seed", "irq_dut", "status", "wall_time_s", "sim_time_ps",
            "retired_insns", "strict_compared", "counter_syncs", "mismatches",
            "compressed", "loads", "stores", "traps", "resets", "uvm_errors",
            "uvm_fatals", "sva_failures", "v1_cov_pct", "v2_cov_pct",
        ]
        for csv_out in (REPORTS_FINAL / "final_runs.csv", REPORTS_DIR / "regression_summary.csv"):
            with csv_out.open("w", newline="") as f:
                w = csv.DictWriter(f, fieldnames=fieldnames)
                w.writeheader()
                for r in results:
                    w.writerow({k: r[k] for k in fieldnames})

    return summary


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--tier", choices=["smoke", "standard", "closure"], default="smoke")
    parser.add_argument("--workers", type=int, default=min(8, os.cpu_count() or 4))
    parser.add_argument("--rebuild", action="store_true")
    args = parser.parse_args()

    build_binaries(rebuild=args.rebuild)
    tests = get_tests_for_tier(args.tier)
    summary = run_suite(tests, workers=args.workers, out_label=f"tier_{args.tier}", save_outputs=(args.tier != "smoke"))

    print(f"\n[REGRESS:{args.tier}] Runs={summary['runs_passed']}/{summary['runs_executed']} PASS | "
          f"Insns={summary['total_retired_insns']} (strict={summary['total_strict_compared']}) | "
          f"Mismatches={summary['total_mismatches']} | "
          f"v1_cov={summary['functional_coverage_v1']['pct']:.2f}% | "
          f"v2_cov={summary['functional_coverage_v2']['pct']:.2f}% | "
          f"RTL_line={summary['rtl_code_coverage'].get('active_core_line_pct', 0):.2f}% | "
          f"Wall={summary['parallel_wall_time_s']:.2f}s")
    if summary["runs_failed"] > 0:
        for r in summary["runs"]:
            if r["status"] != "PASS":
                print(f"  FAIL: {r['test_name']} seed={r['seed']} log={r['log_path']}")
        raise SystemExit(1)


if __name__ == "__main__":
    main()
