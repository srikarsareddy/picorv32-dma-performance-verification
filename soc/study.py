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

SOC = Path('soc')
OUT = SOC / 'results'
TMP = SOC / 'scratch'
EXE = SOC / 'build/Vsoc'
WINDOW, SEED, TARGET = 40000, 3, 6
rows, configs = [], {}
archive = None

def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def build():
    TMP.mkdir(exist_ok=True)
    binary = (SOC/'loop.bin').read_bytes()
    assert digest(SOC/'loop.bin') == 'eb808746cc617fd956c01b3584f16c95906947f46ae29ecd7bd4be30ccb76fdf'
    assert binary == b''.join(struct.pack('<I',int(v,16)) for v in (SOC/'loop.hex').read_text().split())
    assert digest('rtl/picorv32.v') == '0836050971b3c6cdd28ac3b1e5719a67fb645161912beF1e472e63995ceb0622'.lower()
    cmd = ['verilator','--cc','--exe','--build','-j','4','--top-module','soc',
           '-Wno-fatal','--Mdir','soc/build','soc/soc.sv','rtl/picorv32.v',
           str((SOC/'bench.cpp').resolve())]
    with (TMP/'build.log').open('w') as log:
        subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True)

def run(name,policy,stalls,schedule,window=WINDOW,seed=SEED):
    cfg = dict(policy=policy,stalls=stalls,schedule=schedule,window=window,seed=seed)
    configs[name] = cfg
    raw = TMP/'reads.csv'
    args = [str(EXE), str(int(policy=='B')), str(stalls),str(seed),str(window),
            ','.join(f'{t}:{w}' for t,w in schedule),str(raw),'+fw=soc/loop.hex']
    if name=='minimized':
        args.append(str(OUT/'minimized-trace.csv'))
    output = subprocess.check_output(args,text=True)
    n, payload, loop, unfinished, offered = map(int,output.strip().splitlines()[-1].split())
    records = list(csv.DictReader(raw.open()))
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
    for path in ['rtl/picorv32.v','soc/soc.sv','soc/bench.cpp','soc/loop.bin','soc/study.py']:
        versions.append(f'{digest(path)}  {path}')
    (OUT/'versions.txt').write_text('\n'.join(versions)+'\n')
    plot()
    plot_deadlines()
    plot_minimum()
    print(f'Saved {len(rows)} simulations in {OUT}')

def plot_deadlines():
    """Plot the empirical fraction of matched CPU reads exceeding each budget."""
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 740 310">',
         '<rect width="740" height="310" fill="white"/><g font-family="sans-serif" fill="#172939">',
         '<text x="42" y="30" font-size="20">CPU reads exceeding a latency budget</text>']
    with zipfile.ZipFile(OUT/'per-read.zip') as archive:
        samples={}
        for policy in 'AB':
            lines=archive.read(f'grid_s2_w12_ph0_{policy}.csv').decode().splitlines()
            samples[policy]=[int(r['latency']) for r in csv.DictReader(lines)]
    limit=10*math.ceil(max(map(max,samples.values()))/10)
    for pct in (0,25,50,75,100):
        y=240-1.8*pct
        svg.append(f'<path d="M60 {y}h620" stroke="#ddd"/><text x="52" y="{y+4}" text-anchor="end">{pct}%</text>')
    for budget in range(0,limit+1,10):
        svg.append(f'<text x="{60+620*budget/limit}" y="263" text-anchor="middle">{budget}</text>')
    for policy,color in [('A','#ae3d29'),('B','#215da2')]:
        values=samples[policy]
        path=['M60 60']
        for budget in range(1,limit+1):
            fraction=sum(v>budget for v in values)/len(values)
            path.append(f'H{60+620*budget/limit:.2f}V{240-180*fraction:.2f}')
        svg.append(f'<path d="{" ".join(path)}" fill="none" stroke="{color}" stroke-width="2.5"/>')
    x=60+620*TARGET/limit
    svg.extend([f'<path d="M{x} 49v191" stroke="#555" stroke-dasharray="4 4"/>',
                f'<text x="{x+5}" y="79">Target {TARGET}</text>',
                '<text x="440" y="32" fill="#ae3d29">Fixed DMA</text><text x="550" y="32" fill="#215da2">Round-robin</text>',
                '<text x="276" y="296">Latency budget (cycles)</text></g></svg>'])
    (OUT/'deadline-misses.svg').write_text('\n'.join(svg))

def plot_minimum():
    with (OUT/'minimized-trace.csv').open() as stream:
        trace = list(csv.DictReader(stream))
    def cpu_load(row):
        return row['cpu_valid']=='1' and row['cpu_instr']=='0' and row['cpu_address']=='4096'
    def cpu_event(row, event):
        return cpu_load(row) and row['owner']=='CPU' and row['event']==event
    tracks = [
        ('CPU load at 0x1000', cpu_load),
        ('DMA requesting', lambda r: r['dma_valid']=='1'),
        ('SRAM available', lambda r: r['available']=='1'),
        ('CPU load grant', lambda r: cpu_event(r,'grant')),
        ('CPU load completion', lambda r: cpu_event(r,'completion')),
    ]
    cycles = [int(r['cycle']) for r in trace]
    request, grant, complete = [next(i for i,r in enumerate(trace) if test(r))
                                for _,test in (tracks[0],tracks[3],tracks[4])]
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 930 325">',
         '<rect width="930" height="325" fill="white"/><g font-family="sans-serif" fill="#172939">',
         '<text x="20" y="30" font-size="21">First load under fixed DMA priority</text>']
    left, step = 190, 40
    for i,cycle in enumerate(cycles):
        x=left+i*step
        svg.append(f'<path d="M{x} 85v180" stroke="#d4dbe0"/><text x="{x+2}" y="282">{cycle}</text>')
    for j,(label,test) in enumerate(tracks):
        low=111+j*36
        path=[]
        for i,row in enumerate(trace):
            x=left+i*step
            y=low-16*int(test(row))
            path.append((f'M{x} {y}' if i==0 else f'V{y}')+f'H{x+step}')
        svg.append(f'<text x="20" y="{low}">{label}</text><path d="{" ".join(path)}" fill="none" stroke="#13616b" stroke-width="3"/>')
    for i,label in [(request,'Request'),(grant,'Grant'),(complete,'Done')]:
        x=left+i*step
        svg.append(f'<text x="{x}" y="69">{label}</text><path d="M{x} 74v190" stroke="#ab4428" stroke-dasharray="3 4"/>')
    wait=cycles[grant]-cycles[request]
    service=cycles[complete]-cycles[grant]
    svg.append(f'<text x="20" y="282">Active edge</text><text x="20" y="313">Arbitration wait {wait} cycles + SRAM service {service} cycles = {wait+service} cycles (target {TARGET}). Levels sampled at each edge.</text></g></svg>')
    (OUT/'minimum-waveform.svg').write_text('\n'.join(svg))

def plot():
    # Dependency-free SVG scatter, with multiplicity encoded by marker area.
    from collections import Counter
    gridrows=[r for r in rows if r['run'].startswith('grid_')]
    ymax=math.ceil(max(r['p99'] for r in gridrows)/10)*10
    svg=['<svg xmlns="http://www.w3.org/2000/svg" width="760" height="420" viewBox="0 0 760 420">',
         '<rect width="100%" height="100%" fill="white"/>','<g font-family="sans-serif" fill="#162033">',
         '<text x="72" y="32" font-size="20">CPU p99 versus achieved DMA bandwidth</text>']
    for i in range(6):
        y=335-53*i
        svg.extend([f'<path d="M72 {y}H700" stroke="#ddd"/>',
                    f'<text x="61" y="{y+4}" text-anchor="end">{ymax*i/5:g}</text>'])
    for i in range(8):
        x=72+88*i
        svg.append(f'<text x="{x}" y="361" text-anchor="middle">{i*.02:.2f}</text>')
    svg.extend(['<text x="260" y="396">Completed DMA payload (bytes/cycle)</text>',
                '<text transform="translate(20 270) rotate(-90)">p99 (cycles)</text>'])
    for p,color in [('A','#ae3d29'),('B','#215da2')]:
        counts=Counter((r['bytes_per_cycle'],r['p99']) for r in gridrows if r['policy']==p)
        for (bw,lat),num in counts.items():
            svg.append(f'<circle cx="{72+4400*bw}" cy="{335-265*lat/ymax}" r="{2+1.6*math.sqrt(num)}" stroke="{color}" fill="{color}" fill-opacity=".35"><title>{p}: {num} runs, {bw} B/cycle, p99 {lat}</title></circle>')
    svg.append('<text x="390" y="59" fill="#ae3d29">A fixed</text><text x="475" y="59" fill="#215da2">B round-robin</text></g></svg>')
    (OUT/'bandwidth.svg').write_text('\n'.join(svg))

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
