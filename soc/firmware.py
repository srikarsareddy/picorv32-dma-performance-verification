"""Build the pinned RV32I loop without a cross compiler. Little-endian words."""
from pathlib import Path
from struct import pack

def branch(rs, offset):
    v = offset & 8191
    return ((v >> 12) << 31 | ((v >> 5) & 63) << 25 | rs << 15 |
            1 << 12 | ((v >> 1) & 15) << 8 | ((v >> 11) & 1) << 7 | 0x63)

words = [
    0x000010b7,         # lui x1,1 (CPU array)
    0x20000113,         # addi x2,x0,512
    0x00000213,         # addi x4,x0,0
    0x0000a183,         # loop: lw x3,0(x1)
    0x00320233,         # add x4,x4,x3
    0x00408093,         # addi x1,x1,4
    0xfff10113,         # addi x2,x2,-1
    branch(2,-16),      # bne x2,x0,loop
    0x000032b7,         # lui x5,3 (result mailbox)
    0x0042a023,         # sw x4,0(x5)
    0x0000006f,         # park
]
base = Path(__file__).parent
(base/'loop.bin').write_bytes(b''.join(pack('<I', w) for w in words))
(base/'loop.hex').write_text(''.join(f'{w:08x}\n' for w in words))
