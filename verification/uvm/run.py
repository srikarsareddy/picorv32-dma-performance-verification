import argparse
import csv
import math
import re
import subprocess
import zipfile
from pathlib import Path

base = Path('verification/uvm')
logs = Path('build/logs')
logs.mkdir(parents=True, exist_ok=True)
parser = argparse.ArgumentParser()
mode = parser.add_mutually_exclusive_group()
mode.add_argument('--fault',choices=['clean','advance_rr','wrong_route'])
parser.add_argument('--seed',type=int,default=19)
mode.add_argument('--waves',action='store_true')
mode.add_argument('--compare',action='store_true')
args = parser.parse_args()
build_dir=Path('build/waves' if args.waves else 'build/uvm')
build = ['verilator','--binary','--timing','--assert','-Wno-fatal','-j','4',
         '--Mdir',str(build_dir),'--top-module','fabric_top','-f',str(base/'files.f')]
if args.waves:
    build.extend(['--trace','--trace-depth','1','+define+SOC_WAVES'])
Path('build').mkdir(exist_ok=True)
with (logs/'build.log').open('w') as f:
    subprocess.run(build,stdout=f,stderr=subprocess.STDOUT,check=True)

def run(policy,seed,random,fault):
    tag=f'p{policy}_s{seed}_r{random}_{fault}'
    path=logs/(tag+'.csv')
    cmd=[str(build_dir/'Vfabric_top'),'+fw=firmware/loop.hex',f'+csv={path}',f'+policy={policy}',
         f'+seed={seed}',f'+random={random}']
    if fault!='clean': cmd.append('+'+fault)
    if args.waves:
        name='round-robin' if policy else 'fixed'
        cmd.append(f'+wave={build_dir}/{name}.vcd')
    result=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    (logs/(tag+'.log')).write_text(' '.join(cmd)+'\n'+result.stdout)
    if fault!='clean':
        expected_checker = {'advance_rr':'rr_history', 'wrong_route':'response_owner'}[fault]
        if result.returncode == 0:
            raise RuntimeError(f'{tag}: mutation survived; expected {expected_checker}')
        fatal = next((line for line in result.stdout.splitlines() if '%Fatal:' in line), '')
        found = re.search(r'\b(\w+) cycle=(\d+)\b', fatal)
        if not found or found[1] != expected_checker:
            raise RuntimeError(f'{tag}: expected {expected_checker}; inspect {logs}/{tag}.log')
        print(tag, *found.groups())
        return
    if result.returncode:
        raise RuntimeError(tag+' failed; inspect run log')
    payload,loop,cross,winner=map(int,re.search(r'RESULT ([\d ]+)',result.stdout)[1].split())
    with path.open() as stream:
        records=list(csv.DictReader(stream))
    if not random and seed==3:
        label='B' if policy else 'A'
        with zipfile.ZipFile('results/per-read.zip') as archived:
            reference=list(csv.DictReader(archived.read(f'grid_s2_w12_ph0_{label}.csv').decode().splitlines()))
        assert len(reference)==len(records)
        for measured,expected in zip(records,reference):
            assert all(value==expected[key] for key,value in measured.items()), (tag,measured,expected)
    lat=sorted(int(r['latency']) for r in records)
    p50 = lat[math.ceil(len(lat) * .50) - 1]
    p99 = lat[math.ceil(len(lat) * .99) - 1]
    misses = sum(cycles > 6 for cycles in lat)
    if args.compare:
        return (p50, p99, max(lat), f'{misses}/{len(lat)}', payload/40000, loop)
    print(f"{tag}: p50={p50} p99={p99} max={max(lat)} cycles, "
          f"{misses}/{len(lat)} loads over deadline, {payload/40000:g} DMA bytes/cycle, "
          f"loop={loop} cycles, coverage masks={cross:#x}/{winner:#x}")

if args.compare:
    fixed = run(0,3,0,'clean')
    rr = run(1,3,0,'clean')
    print(f"{'512-load loop, seed 3':<26}{'Fixed DMA':>12}{'Round-robin':>14}")
    metrics = ['Median (cycles)', 'p99 (cycles)', 'Maximum (cycles)', 'Loads over 6 cycles',
               'DMA bytes/cycle', 'Cycles to checksum']
    for metric,a,b in zip(metrics,fixed,rr):
        print(f'{metric:<26}{a:>12}{b:>14}')
elif args.waves:
    from waves import compare
    for policy in (0,1): run(policy,3,0,'clean')
    compare(build_dir)
elif args.fault:
    run(1,args.seed,1,args.fault)
else:
    for random,seed in [(0,3),(1,19),(1,43)]:
        for p in [0,1]: run(p,seed,random,'clean')
    for fault in ['advance_rr','wrong_route','clean']: run(1,19,1,fault)
