"""Align the opening of two Verilator VCDs on their shared simulation clock."""
from itertools import groupby
from pathlib import Path

SIGNALS = ('clk','active_edge','cpu_address','cpu_load','load_grant','load_complete',
           'dma_request','dma_owns_port','sram_available')

def read_window(path, prefix):
    declarations, events, ids = [], [], {}
    now = 0
    unit = None
    with path.open() as f:
        for raw in f:
            fields = raw.split()
            if not fields:
                continue
            if fields[0]=='$timescale':
                unit=fields[1]
            if fields[0]=='$var' and fields[4] in SIGNALS:
                symbol=fields[3]
                ids[symbol]=fields[4]
                fields[3]=prefix+symbol
                declarations.append(' '.join(fields))
            if fields[0]=='$enddefinitions':
                break
        assert set(ids.values())==set(SIGNALS) and unit=='1ps'
        for line in f:
            line=line.strip()
            if line.startswith('#'):
                now=int(line[1:])
                if now>1_000_000: break
            elif line and line[0] in '01xz':
                value,symbol=line[0],line[1:]
                if symbol in ids: events.append((now,value+prefix+symbol))
            elif line.startswith('b'):
                value,symbol=line.split()
                if symbol in ids: events.append((now,value+' '+prefix+symbol))
    return declarations,events

def compare(directory):
    lines=['$timescale 1ps $end']
    changes=[]
    layout=['[*] Matched UVM runs | first microsecond','[size] 1250 700','* -17 275000 275000 315000 845000']
    for name,prefix in [('fixed','a'),('round_robin','b')]:
        declarations,events=read_window(directory/(name.replace('_','-')+'.vcd'),prefix)
        lines.extend([f'$scope module {name} $end',*declarations,'$upscope $end'])
        changes.extend(events)
        for signal in SIGNALS:
            vector=signal in ('active_edge','cpu_address')
            layout.extend(['@24' if signal=='active_edge' else '@22' if vector else '@28',
                           f'{name}.{signal}'+('[31:0]' if vector else '')])
    lines.append('$enddefinitions $end')
    for stamp,group in groupby(sorted(changes,key=lambda item:item[0]),lambda item:item[0]):
        lines.append(f'#{stamp}')
        lines.extend(change for _,change in group)
    (directory/'compare.vcd').write_text('\n'.join(lines)+'\n')
    (directory/'compare.gtkw').write_text('\n'.join(layout)+'\n')
