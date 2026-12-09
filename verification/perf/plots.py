"""Figures for the DMA sweep, drawn from the measured CSVs."""
import csv
import math
import zipfile

def plot_deadlines(out, target):
    """Plot the empirical fraction of matched CPU reads exceeding each budget."""
    svg=['<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 740 310">',
         '<rect width="740" height="310" fill="white"/><g font-family="sans-serif" fill="#172939">',
         '<text x="42" y="30" font-size="20">CPU reads exceeding a latency budget</text>']
    with zipfile.ZipFile(out/'per-read.zip') as archive:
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
    x=60+620*target/limit
    svg.extend([f'<path d="M{x} 49v191" stroke="#555" stroke-dasharray="4 4"/>',
                f'<text x="{x+5}" y="79">Target {target}</text>',
                '<text x="440" y="32" fill="#ae3d29">Fixed DMA</text><text x="550" y="32" fill="#215da2">Round-robin</text>',
                '<text x="276" y="296">Latency budget (cycles)</text></g></svg>'])
    (out/'deadline-misses.svg').write_text('\n'.join(svg))

def plot_minimum(out, target):
    with (out/'minimized-trace.csv').open() as stream:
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
    svg.append(f'<text x="20" y="282">Active edge</text><text x="20" y="313">Arbitration wait {wait} cycles + SRAM service {service} cycles = {wait+service} cycles (target {target}). Levels sampled at each edge.</text></g></svg>')
    (out/'minimum-waveform.svg').write_text('\n'.join(svg))

def plot_bandwidth(out, rows):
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
    (out/'bandwidth.svg').write_text('\n'.join(svg))
