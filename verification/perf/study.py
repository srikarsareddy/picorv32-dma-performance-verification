"""Run from the repository root using the soc-* Make targets."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import zipfile

from plots import plot_bandwidth, plot_deadlines, plot_minimum

FIRMWARE = Path('firmware')
OUT = Path('results')
TMP = Path('build/perf')
EXE = TMP / 'Vsoc'
WINDOW, SEED, TARGET = 40000, 3, 6
rows, configs = [], {}
archive = None

def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def build():
    TMP.mkdir(parents=True, exist_ok=True)
    binary = (FIRMWARE/'loop.bin').read_bytes()
    assert digest(FIRMWARE/'loop.bin') == 'eb808746cc617fd956c01b3584f16c95906947f46ae29ecd7bd4be30ccb76fdf'
    assert binary == b''.join(struct.pack('<I',int(v,16)) for v in (FIRMWARE/'loop.hex').read_text().split())
    assert digest('rtl/picorv32.v') == '0836050971b3c6cdd28ac3b1e5719a67fb645161912beF1e472e63995ceb0622'.lower()
    cmd = ['verilator','--cc','--exe','--build','-j','4','--top-module','soc',
           '-Wno-fatal','--Mdir',str(TMP),'rtl/soc.sv','rtl/picorv32.v',
           str((Path(__file__).with_name('bench.cpp')).resolve())]
    with (TMP/'build.log').open('w') as log:
        subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True)

def run(name,policy,stalls,schedule,window=WINDOW,seed=SEED):
    cfg = dict(policy=policy,stalls=stalls,schedule=schedule,window=window,seed=seed)
    configs[name] = cfg
    raw = TMP/'reads.csv'
    args = [str(EXE), str(int(policy=='B')), str(stalls),str(seed),str(window),
            ','.join(f'{t}:{w}' for t,w in schedule),str(raw),'+fw=firmware/loop.hex']
    if name=='minimized':
        args.append(str(OUT/'minimized-trace.csv'))
    output = subprocess.check_output(args,text=True)
    n, payload, loop, unfinished, offered = map(int,output.strip().splitlines()[-1].split())
    with raw.open() as stream:
        records = list(csv.DictReader(stream))
    if archive is not None:
        archive.write(raw,name+'.csv')
    lat = sorted(int(r['latency']) for r in records if r['completion'])
    misses = sum(v>TARGET for v in lat)
    pending_miss = sum(window-1-int(r['request'])>TARGET for r in records if not r['completion'])
    assert len(lat)==n and len(records)==n+unfinished
    row = dict(run=name,policy=policy,stalls=stalls,seed=seed,window=window,
               bursts=len(schedule),offered_bytes=offered,completed_bytes=payload,
               bytes_per_cycle=payload/window,reads=n,unfinished=unfinished,
               pending_over_target=pending_miss,timeout=int(loop<0),loop_cycles=loop if loop>=0 else '',
               misses=misses,miss_rate=misses/n if n else '',
               p50=lat[math.ceil(.5*n)-1] if n else '',p99=lat[math.ceil(.99*n)-1] if n else '',
               maximum=max(lat,default=''))
    rows.append(row)
    if window==WINDOW:
        assert loop>=0 and n==512 and not unfinished and payload==4*sum(w for _,w in schedule), name
    return records

def smoke():
    for p in 'AB':
        run('control_'+p,p,2,[])
    result=run('directed','A',2,[(22,2)])
    assert [int(result[0][k]) for k in ('request','grant','completion','wait','service','latency')]==[23,32,34,9,2,11]
    run('cutoff','A',2,[(22,16)],32)
    assert rows[-1]['timeout'] and rows[-1]['pending_over_target']==1
    print('Smoke passed: controls, hand-timed read, unfinished-read cutoff.')

def grid():
    for stalls in [0,1,2]:
        first=int(run(f'control_s{stalls}','A',stalls,[])[0]['request'])
        for words in [1,4,12]:
            for phase in [-2,0,2]:
                schedule=[(first-1+phase+97*i,words) for i in range(112)]
                for p in 'AB':
                    run(f'grid_s{stalls}_w{words}_ph{phase}_{p}',p,stalls,schedule)
    for words in [1,8]:
        run(f'bandwidth_w{words}','A',2,[(22+i*48*words,words) for i in range(256//words)])
    assert rows[-1]['completed_bytes']==rows[-2]['completed_bytes']==1024

def minimize():
    def attempt(name,sched):
        r=run(name,'A',2,sched)[0]
        assert r['load']=='0' and r['address']=='4096'
        return int(r['latency'])>TARGET
    original=[(22,12),(119,12),(216,12)]
    assert attempt('original',original)
    assert attempt('drop_last',original[:2])
    assert attempt('drop_last_two',original[:1])
    winner=None
    assert not attempt('min_empty',[])
    # With only one word, any of the three original slots could survive.
    for slot in (119,216):
        for phase in range(-6,7):
            assert not attempt(f'min_slot{slot}_w1_ph{phase}',[(slot+phase,1)])
    for words in range(1,13):
        for phase in range(-6,7):
            name=f'min_w{words}_ph{phase}'
            if attempt(name,[(22+phase,words)]) and winner is None:
                winner=name
        if winner:
            break
    assert winner
    assert configs[winner]['schedule'][0][1]==2, 'Recheck exhaustive lower-cost coverage'
    (OUT/'minimized.json').write_text(json.dumps(configs[winner],indent=2)+'\n')
    run('minimized',**configs[winner])

def regression():
    for stalls in range(3):
        for p in 'AB':
            run(f'regress_{stalls}_{p}',p,stalls,[(0,64),(1,4),(39000,5)])

def sweep():
    global archive
    OUT.mkdir(exist_ok=True)
    with zipfile.ZipFile(OUT/'per-read.zip','w',zipfile.ZIP_DEFLATED) as z:
        archive=z
        smoke()
        regression()
        grid()
        minimize()
    with (OUT/'runs.csv').open('w',newline='') as f:
        writer=csv.DictWriter(f,fieldnames=rows[0])
        writer.writeheader()
        writer.writerows(rows)
    (OUT/'configs.json').write_text(json.dumps(configs,separators=(',',':'))+'\n')
    versions=[subprocess.check_output([tool,'--version'],text=True).splitlines()[0]
              for tool in ('verilator','g++','make','python3')]
    for path in ['rtl/picorv32.v','rtl/soc.sv','verification/perf/bench.cpp','firmware/loop.bin','verification/perf/study.py']:
        versions.append(f'{digest(path)}  {path}')
    (OUT/'versions.txt').write_text('\n'.join(versions)+'\n')
    plot_bandwidth(OUT, rows)
    plot_deadlines(OUT, TARGET)
    plot_minimum(OUT, TARGET)
    print(f'Saved {len(rows)} simulations in {OUT}')

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('mode',choices=['smoke','regression','sweep','replay'])
    mode=parser.parse_args().mode
    build()
    if mode=='sweep':
        sweep()
    elif mode=='replay':
        result=run('replay',**json.loads((OUT/'minimized.json').read_text()))
        with zipfile.ZipFile(OUT/'per-read.zip') as z:
            assert (TMP/'reads.csv').read_bytes()==z.read('minimized.csv')
        print(result[0])
    else:
        smoke()
        if mode=='regression':
            regression()
            print('Regression passed: both policies, three traces, overlapping releases.')
