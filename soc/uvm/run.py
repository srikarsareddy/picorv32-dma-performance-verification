import argparse
import csv
import math
import re
import subprocess
import zipfile
from pathlib import Path

base = Path('soc/uvm')
logs = base/'logs'
logs.mkdir(exist_ok=True)
parser = argparse.ArgumentParser()
parser.add_argument('--fault',choices=['clean','advance_rr','wrong_route'])
parser.add_argument('--seed',type=int,default=19)
parser.add_argument('--waves',action='store_true')
args = parser.parse_args()
build_dir=Path('soc/build/waves' if args.waves else 'soc/build/uvm')
build = ['verilator','--binary','--timing','--assert','-Wno-fatal','-j','4',
         '--Mdir',str(build_dir),'--top-module','fabric_top','-f',str(base/'files.f')]
if args.waves:
    build.extend(['--trace','--trace-depth','1','+define+SOC_WAVES'])
Path('soc/build').mkdir(exist_ok=True)
with (logs/'build.log').open('w') as f:
    subprocess.run(build,stdout=f,stderr=subprocess.STDOUT,check=True)

def run(policy,seed,random,fault):
    tag=f'p{policy}_s{seed}_r{random}_{fault}'
    path=logs/(tag+'.csv')
    cmd=[str(build_dir/'Vfabric_top'),'+fw=soc/loop.hex',f'+csv={path}',f'+policy={policy}',
         f'+seed={seed}',f'+random={random}']
    if fault!='clean': cmd.append('+'+fault)
    if args.waves:
        name='round-robin' if policy else 'fixed'
        cmd.append(f'+wave={build_dir}/{name}.vcd')
    result=subprocess.run(cmd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True)
    (logs/(tag+'.log')).write_text(' '.join(cmd)+'\n'+result.stdout)
    if result.returncode:
        found=re.search(r'(rr_history|response_owner) cycle=(\d+)',result.stdout)
        if fault!='clean' and found:
            print(tag,*found.groups()); return
        raise RuntimeError(tag+' failed; inspect run log')
    if fault!='clean':
        print(tag,'SURVIVED'); return
    payload,loop,cross,winner=map(int,re.search(r'RESULT ([\d ]+)',result.stdout)[1].split())
    with path.open() as stream:
        records=list(csv.DictReader(stream))
    if not random and seed==3:
        label='B' if policy else 'A'
        with zipfile.ZipFile('soc/results/per-read.zip') as archived:
            reference=list(csv.DictReader(archived.read(f'grid_s2_w12_ph0_{label}.csv').decode().splitlines()))
        assert len(reference)==len(records)
        for measured,expected in zip(records,reference):
            assert all(value==expected[key] for key,value in measured.items()), (tag,measured,expected)
    lat=sorted(int(r['latency']) for r in records)
    print(tag,lat[math.ceil(len(lat)*.5)-1],lat[math.ceil(len(lat)*.99)-1],max(lat),
          sum(x>6 for x in lat),len(lat),payload/40000,loop,hex(cross),hex(winner))

if args.waves:
    from waves import compare
    for policy in (0,1): run(policy,3,0,'clean')
    compare(build_dir)
elif args.fault:
    run(1,args.seed,1,args.fault)
else:
    for random,seed in [(0,3),(1,19),(1,43)]:
        for p in [0,1]: run(p,seed,random,'clean')
    for fault in ['advance_rr','wrong_route','clean']: run(1,19,1,fault)
