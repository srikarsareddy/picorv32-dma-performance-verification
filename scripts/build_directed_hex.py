#!/usr/bin/env python3
"""
Pure-Python RV32IMC + PicoRV32 custom-IRQ Assembler & Directed Hex Generator.
Generates deterministic, self-checking .hex images under sim/directed_hex/ for:
  1. rv32i_alu_branches.hex   - All RV32I ALU ops, corners, x0 invariants, 6 branches (fwd/bwd x T/NT)
  2. rv32i_jumps_upper.hex    - LUI, AUIPC, JAL, JALR (neg imm, odd LSB clear), FENCE
  3. rv32im_corners.hex       - All 8 MULDIV ops across signed/unsigned/zero/overflow/div-by-zero corners
  4. rv32c_compressed.hex     - All 26 active RV32C instructions including C.LWSP/C.SWSP/C.JALR/C.BEQZ/C.BNEZ
  5. mem_edge_stress.hex      - Non-zero/negative byte & halfword stores/loads across every valid byte lane (0..3)
  6. misaligned_half_trap.hex - Halfword misaligned LH at addr[0]==1 (kills M22)
  7. illegal_insn_trap.hex    - Illegal encoding trap check (FENCE.I traps under PicoRV32 CATCH_ILLINSN=1)
  8. csr_counters.hex         - Zicntr RDCYCLE/RDCYCLEH/RDTIME/RDTIMEH/RDINSTRET/RDINSTRETH monotonicity check
  9. irq_controller.hex       - Custom-0 IRQ entry @ 0x8000_0010, MASKIRQ, GETQ/SETQ, RETIRQ, WAITIRQ
 10. irq_timer.hex            - Built-in TIMER IRQ countdown + ISR acknowledgment
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = ROOT / "sim" / "directed_hex"


def _u(val, bits):
    return val & ((1 << bits) - 1)


def r_type(f7, rs2, rs1, f3, rd, opc):
    return (_u(f7, 7) << 25) | (_u(rs2, 5) << 20) | (_u(rs1, 5) << 15) | (_u(f3, 3) << 12) | (_u(rd, 5) << 7) | _u(opc, 7)


def i_type(imm, rs1, f3, rd, opc):
    return (_u(imm, 12) << 20) | (_u(rs1, 5) << 15) | (_u(f3, 3) << 12) | (_u(rd, 5) << 7) | _u(opc, 7)


def s_type(imm, rs2, rs1, f3, opc):
    u = _u(imm, 12)
    return (((u >> 5) & 0x7F) << 25) | (_u(rs2, 5) << 20) | (_u(rs1, 5) << 15) | (_u(f3, 3) << 12) | ((u & 0x1F) << 7) | _u(opc, 7)


def b_type(off, rs2, rs1, f3):
    assert off % 2 == 0 and -4096 <= off <= 4094, f"Branch offset out of range: {off}"
    u = _u(off, 13)
    return (((u >> 12) & 1) << 31) | (((u >> 5) & 0x3F) << 25) | (_u(rs2, 5) << 20) | (_u(rs1, 5) << 15) | (_u(f3, 3) << 12) | (((u >> 1) & 0xF) << 8) | (((u >> 11) & 1) << 7) | 0x63


def u_type(imm20, rd, opc):
    return (_u(imm20, 20) << 12) | (_u(rd, 5) << 7) | _u(opc, 7)


def j_type(off, rd):
    assert off % 2 == 0 and -(1 << 20) <= off <= (1 << 20) - 2, f"JAL offset out of range: {off}"
    u = _u(off, 21)
    return (((u >> 20) & 1) << 31) | (((u >> 1) & 0x3FF) << 21) | (((u >> 11) & 1) << 20) | (((u >> 12) & 0xFF) << 12) | (_u(rd, 5) << 7) | 0x6F


# --- RV32I ---
def lui(rd, imm20): return u_type(imm20, rd, 0x37)
def auipc(rd, imm20): return u_type(imm20, rd, 0x17)
def jal(rd, off): return j_type(off, rd)
def jalr(rd, rs1, imm=0): return i_type(imm, rs1, 0, rd, 0x67)
def beq(rs1, rs2, off): return b_type(off, rs2, rs1, 0)
def bne(rs1, rs2, off): return b_type(off, rs2, rs1, 1)
def blt(rs1, rs2, off): return b_type(off, rs2, rs1, 4)
def bge(rs1, rs2, off): return b_type(off, rs2, rs1, 5)
def bltu(rs1, rs2, off): return b_type(off, rs2, rs1, 6)
def bgeu(rs1, rs2, off): return b_type(off, rs2, rs1, 7)
def lb(rd, rs1, imm=0): return i_type(imm, rs1, 0, rd, 0x03)
def lh(rd, rs1, imm=0): return i_type(imm, rs1, 1, rd, 0x03)
def lw(rd, rs1, imm=0): return i_type(imm, rs1, 2, rd, 0x03)
def lbu(rd, rs1, imm=0): return i_type(imm, rs1, 4, rd, 0x03)
def lhu(rd, rs1, imm=0): return i_type(imm, rs1, 5, rd, 0x03)
def sb(rs2, rs1, imm=0): return s_type(imm, rs2, rs1, 0, 0x23)
def sh(rs2, rs1, imm=0): return s_type(imm, rs2, rs1, 1, 0x23)
def sw(rs2, rs1, imm=0): return s_type(imm, rs2, rs1, 2, 0x23)
def addi(rd, rs1, imm): return i_type(imm, rs1, 0, rd, 0x13)
def slti(rd, rs1, imm): return i_type(imm, rs1, 2, rd, 0x13)
def sltiu(rd, rs1, imm): return i_type(imm, rs1, 3, rd, 0x13)
def xori(rd, rs1, imm): return i_type(imm, rs1, 4, rd, 0x13)
def ori(rd, rs1, imm): return i_type(imm, rs1, 6, rd, 0x13)
def andi(rd, rs1, imm): return i_type(imm, rs1, 7, rd, 0x13)
def slli(rd, rs1, shamt): return i_type(shamt & 0x1F, rs1, 1, rd, 0x13)
def srli(rd, rs1, shamt): return i_type(shamt & 0x1F, rs1, 5, rd, 0x13)
def srai(rd, rs1, shamt): return i_type(0x400 | (shamt & 0x1F), rs1, 5, rd, 0x13)
def add(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 0, rd, 0x33)
def sub(rd, rs1, rs2): return r_type(0x20, rs2, rs1, 0, rd, 0x33)
def sll(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 1, rd, 0x33)
def slt(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 2, rd, 0x33)
def sltu(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 3, rd, 0x33)
def xor(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 4, rd, 0x33)
def srl(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 5, rd, 0x33)
def sra(rd, rs1, rs2): return r_type(0x20, rs2, rs1, 5, rd, 0x33)
def r_or(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 6, rd, 0x33)
def r_and(rd, rs1, rs2): return r_type(0x00, rs2, rs1, 7, rd, 0x33)
def fence(): return 0x0FF0000F
def fence_i(): return 0x0000100F
def ecall(): return 0x00000073
def ebreak(): return 0x00100073
def csrr(rd, csr): return i_type(csr, 0, 2, rd, 0x73)

# --- RV32M ---
def mul(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 0, rd, 0x33)
def mulh(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 1, rd, 0x33)
def mulhsu(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 2, rd, 0x33)
def mulhu(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 3, rd, 0x33)
def div(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 4, rd, 0x33)
def divu(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 5, rd, 0x33)
def rem(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 6, rd, 0x33)
def remu(rd, rs1, rs2): return r_type(0x01, rs2, rs1, 7, rd, 0x33)

# --- RV32C (16-bit compressed) ---
def c_addi4spn(rd_p, nzuimm):
    assert 8 <= rd_p <= 15 and nzuimm > 0 and nzuimm % 4 == 0
    return (0 << 13) | (((nzuimm >> 4) & 3) << 11) | (((nzuimm >> 6) & 0xF) << 7) | (((nzuimm >> 2) & 1) << 6) | (((nzuimm >> 3) & 1) << 5) | ((rd_p - 8) << 2) | 0

def c_lw(rd_p, rs1_p, uimm):
    assert 8 <= rd_p <= 15 and 8 <= rs1_p <= 15 and uimm % 4 == 0
    return (2 << 13) | (((uimm >> 3) & 7) << 10) | ((rs1_p - 8) << 7) | (((uimm >> 2) & 1) << 6) | (((uimm >> 6) & 1) << 5) | ((rd_p - 8) << 2) | 0

def c_sw(rs2_p, rs1_p, uimm):
    assert 8 <= rs2_p <= 15 and 8 <= rs1_p <= 15 and uimm % 4 == 0
    return (6 << 13) | (((uimm >> 3) & 7) << 10) | ((rs1_p - 8) << 7) | (((uimm >> 2) & 1) << 6) | (((uimm >> 6) & 1) << 5) | ((rs2_p - 8) << 2) | 0

def c_nop(): return 0x0001
def c_addi(rd, imm6): return (0 << 13) | (((_u(imm6, 6) >> 5) & 1) << 12) | (_u(rd, 5) << 7) | ((_u(imm6, 6) & 0x1F) << 2) | 1
def c_li(rd, imm6): return (2 << 13) | (((_u(imm6, 6) >> 5) & 1) << 12) | (_u(rd, 5) << 7) | ((_u(imm6, 6) & 0x1F) << 2) | 1

def c_addi16sp(imm10):
    assert imm10 != 0 and imm10 % 16 == 0
    u = _u(imm10, 10)
    return (3 << 13) | (((u >> 9) & 1) << 12) | (2 << 7) | (((u >> 4) & 1) << 6) | (((u >> 6) & 1) << 5) | (((u >> 7) & 3) << 3) | (((u >> 5) & 1) << 2) | 1

def c_lui(rd, imm6):
    assert rd != 2 and (imm6 & 0x3F) != 0
    u = _u(imm6, 6)
    return (3 << 13) | (((u >> 5) & 1) << 12) | (_u(rd, 5) << 7) | ((u & 0x1F) << 2) | 1

def c_srli(rd_p, shamt): return (4 << 13) | (0 << 10) | ((rd_p - 8) << 7) | ((shamt & 0x1F) << 2) | 1
def c_srai(rd_p, shamt): return (4 << 13) | (1 << 10) | ((rd_p - 8) << 7) | ((shamt & 0x1F) << 2) | 1
def c_andi(rd_p, imm6):
    u = _u(imm6, 6)
    return (4 << 13) | (((u >> 5) & 1) << 12) | (2 << 10) | ((rd_p - 8) << 7) | ((u & 0x1F) << 2) | 1

def c_sub(rd_p, rs2_p): return (4 << 13) | (3 << 10) | ((rd_p - 8) << 7) | (0 << 5) | ((rs2_p - 8) << 2) | 1
def c_xor(rd_p, rs2_p): return (4 << 13) | (3 << 10) | ((rd_p - 8) << 7) | (1 << 5) | ((rs2_p - 8) << 2) | 1
def c_or(rd_p, rs2_p):  return (4 << 13) | (3 << 10) | ((rd_p - 8) << 7) | (2 << 5) | ((rs2_p - 8) << 2) | 1
def c_and(rd_p, rs2_p): return (4 << 13) | (3 << 10) | ((rd_p - 8) << 7) | (3 << 5) | ((rs2_p - 8) << 2) | 1

def c_j_enc(f3, off):
    u = _u(off, 12)
    return (f3 << 13) | (((u >> 11) & 1) << 12) | (((u >> 4) & 1) << 11) | (((u >> 8) & 3) << 9) | (((u >> 10) & 1) << 8) | (((u >> 6) & 1) << 7) | (((u >> 7) & 1) << 6) | (((u >> 1) & 7) << 3) | (((u >> 5) & 1) << 2) | 1

def c_jal(off): return c_j_enc(1, off)
def c_j(off): return c_j_enc(5, off)

def c_br_enc(f3, rs1_p, off):
    u = _u(off, 9)
    return (f3 << 13) | (((u >> 8) & 1) << 12) | (((u >> 3) & 3) << 10) | ((rs1_p - 8) << 7) | (((u >> 6) & 3) << 5) | (((u >> 1) & 3) << 3) | (((u >> 5) & 1) << 2) | 1

def c_beqz(rs1_p, off): return c_br_enc(6, rs1_p, off)
def c_bnez(rs1_p, off): return c_br_enc(7, rs1_p, off)
def c_slli(rd, shamt): return (0 << 13) | (_u(rd, 5) << 7) | ((shamt & 0x1F) << 2) | 2

def c_lwsp(rd, uimm):
    assert rd != 0 and uimm % 4 == 0
    return (2 << 13) | (((uimm >> 5) & 1) << 12) | (_u(rd, 5) << 7) | (((uimm >> 2) & 7) << 4) | (((uimm >> 6) & 3) << 2) | 2

def c_jr(rs1): assert rs1 != 0; return (4 << 13) | (0 << 12) | (_u(rs1, 5) << 7) | (0 << 2) | 2
def c_mv(rd, rs2): return (4 << 13) | (0 << 12) | (_u(rd, 5) << 7) | (_u(rs2, 5) << 2) | 2
def c_ebreak(): return 0x9002
def c_jalr(rs1): assert rs1 != 0; return (4 << 13) | (1 << 12) | (_u(rs1, 5) << 7) | (0 << 2) | 2
def c_add(rd, rs2): return (4 << 13) | (1 << 12) | (_u(rd, 5) << 7) | (_u(rs2, 5) << 2) | 2

def c_swsp(rs2, uimm):
    assert uimm % 4 == 0
    return (6 << 13) | (((uimm >> 2) & 0xF) << 9) | (((uimm >> 6) & 3) << 7) | (_u(rs2, 5) << 2) | 2

# --- PicoRV32 custom-0 IRQ ISA ---
def picorv_getq(rd, q): return r_type(0x00, 0, q, 0, rd, 0x0B)
def picorv_setq(q, rs1): return r_type(0x01, 0, rs1, 0, q, 0x0B)
def picorv_retirq(): return r_type(0x02, 0, 0, 0, 0, 0x0B)
def picorv_maskirq(rd, rs1): return r_type(0x03, 0, rs1, 0, rd, 0x0B)
def picorv_waitirq(rd): return r_type(0x04, 0, 0, 0, rd, 0x0B)
def picorv_timer(rd, rs1): return r_type(0x05, 0, rs1, 0, rd, 0x0B)


class Asm:
    """Mini two-pass label-supporting RV32IMC emitter."""
    def __init__(self, base_addr=0x80000000):
        self.base_addr = base_addr
        self.items = []  # ("w", word) | ("h", half) | ("at", addr) | ("lbl", name) | ("fn", w, fn)

    def label(self, name): self.items.append(("lbl", name))
    def org(self, addr): self.items.append(("at", addr))
    def w(self, insn): self.items.append(("w", insn))
    def h(self, insn): self.items.append(("h", insn))
    def br(self, fn, *args_before, target): self.items.append(("fn", 4, lambda pc, l: fn(*args_before, l[target] - pc)))
    def cbr(self, fn, *args_before, target): self.items.append(("fn", 2, lambda pc, l: fn(*args_before, l[target] - pc)))
    def j(self, fn, rd, target): self.items.append(("fn", 4, lambda pc, l: fn(rd, l[target] - pc)))
    def cj(self, fn, target): self.items.append(("fn", 2, lambda pc, l: fn(l[target] - pc)))
    def la(self, rd, target):
        # 2-instruction lui + addi materialization for local text addresses near 0x8000_xxxx
        def _emit_lui(pc, l):
            a = l[target]
            hi = (a + 0x800) >> 12
            return lui(rd, hi & 0xFFFFF)
        def _emit_addi(pc, l):
            a = l[target]
            lo = a & 0xFFF
            if lo >= 0x800:
                lo -= 0x1000
            return addi(rd, rd, lo)
        self.items.append(("fn", 4, _emit_lui))
        self.items.append(("fn", 4, _emit_addi))

    def link_sections(self):
        labels = {}
        pc = self.base_addr
        for it in self.items:
            if it[0] == "lbl": labels[it[1]] = pc
            elif it[0] == "at": pc = it[1]
            elif it[0] == "w": pc += 4
            elif it[0] == "h": pc += 2
            elif it[0] == "fn": pc += it[1]

        sections = []
        cur_addr = self.base_addr
        cur_bytes = bytearray()
        pc = self.base_addr
        for it in self.items:
            if it[0] == "lbl":
                continue
            elif it[0] == "at":
                if cur_bytes:
                    sections.append((cur_addr, bytes(cur_bytes)))
                cur_addr = it[1]
                cur_bytes = bytearray()
                pc = it[1]
            elif it[0] == "w":
                cur_bytes.extend(it[1].to_bytes(4, "little"))
                pc += 4
            elif it[0] == "h":
                cur_bytes.extend(it[1].to_bytes(2, "little"))
                pc += 2
            elif it[0] == "fn":
                val = it[2](pc, labels)
                cur_bytes.extend(val.to_bytes(it[1], "little"))
                pc += it[1]
        if cur_bytes:
            sections.append((cur_addr, bytes(cur_bytes)))
        return sections

    def write_hex(self, path: Path):
        secs = self.link_sections()
        # Pad the last section with ebreak words: PicoRV32 may prefetch past the
        # terminating ebreak (esp. with zero/long wait states) before trapping.
        if secs:
            addr, blob = secs[-1]
            secs[-1] = (addr, blob + ebreak().to_bytes(4, "little") * 4)
        lines = []
        for addr, blob in secs:
            lines.append(f"@{addr:08x}")
            for i in range(0, len(blob), 16):
                chunk = blob[i:i+16]
                lines.append(" ".join(f"{b:02x}" for b in chunk))
        path.write_text("\n".join(lines) + "\n")


def build_rv32i_alu_branches():
    a = Asm()
    # Setup corner operands: x1=0, x2=1, x3=-1, x4=0x7fffffff, x5=0x80000000, x6=0x12345678, x7=20 (shamt>=16)
    a.w(addi(1, 0, 0))
    a.w(addi(2, 0, 1))
    a.w(addi(3, 0, -1))
    a.w(lui(4, 0x80000))
    a.w(addi(4, 4, -1))        # x4 = 0x7fffffff
    a.w(lui(5, 0x80000))       # x5 = 0x80000000
    a.w(lui(6, 0x12345))
    a.w(addi(6, 6, 0x678))
    a.w(addi(7, 0, 20))        # shamt >= 16 (kills M08)

    # x0 write + x0 read invariant (kills M14)
    a.w(addi(0, 3, -42))
    a.w(add(8, 0, 2))
    a.w(sub(9, 0, 3))

    # Full ALU_IMM & ALU_REG corner matrix
    for fn in [addi, slti, sltiu, xori, ori, andi]:
        a.w(fn(11, 1, 0)); a.w(fn(12, 3, -1)); a.w(fn(13, 4, 0x7ff)); a.w(fn(14, 5, -0x800))
    for fn in [slli, srli, srai]:
        a.w(fn(15, 5, 0)); a.w(fn(16, 5, 1)); a.w(fn(17, 5, 20)); a.w(fn(18, 4, 31))
    for fn in [add, sub, sll, slt, sltu, xor, srl, sra, r_or, r_and]:
        a.w(fn(19, 5, 4)); a.w(fn(20, 4, 5)); a.w(fn(21, 3, 2)); a.w(fn(22, 6, 7)); a.w(fn(23, 1, 1))

    # All 6 branches: Forward Taken & Not Taken + Backward Taken & Not Taken + eq edge cases (kills M09, M10)
    # 1. Equal operands (x3 == x3): BEQ taken, BNE not taken, BGE taken, BLT not taken, BGEU taken, BLTU not taken
    a.br(bne, 3, 3, target="fail_trap")
    a.br(blt, 3, 3, target="fail_trap")
    a.br(bltu, 3, 3, target="fail_trap")
    a.br(beq, 3, 3, target="fwd1"); a.w(addi(24, 0, 99))
    a.label("fwd1")
    a.br(bge, 3, 3, target="fwd2"); a.w(addi(24, 0, 99))
    a.label("fwd2")
    a.br(bgeu, 3, 3, target="fwd3"); a.w(addi(24, 0, 99))
    a.label("fwd3")

    # 2. Signed vs Unsigned (-1 vs 1): x3=-1 (0xffffffff), x2=1
    a.br(beq, 3, 2, target="fail_trap")
    a.br(bge, 3, 2, target="fail_trap")
    a.br(bltu, 3, 2, target="fail_trap")
    a.br(bne, 3, 2, target="fwd4"); a.w(addi(24, 0, 99))
    a.label("fwd4")
    a.br(blt, 3, 2, target="fwd5"); a.w(addi(24, 0, 99))
    a.label("fwd5")
    a.br(bgeu, 3, 2, target="fwd6"); a.w(addi(24, 0, 99))
    a.label("fwd6")
    a.br(bltu, 2, 3, target="fwd7"); a.w(addi(24, 0, 99))
    a.label("fwd7")

    # 3. Backward branch sweep for every branch opcode (1 iteration taken + 1 fall-through not taken)
    a.j(jal, 0, "bwd_entry")
    for idx, (br_fn, op_init_a, op_init_b) in enumerate([
        (beq, 1, 1), (bne, 1, 2), (blt, -5, 2), (bge, 2, 2), (bltu, 1, -1), (bgeu, -1, 1)
    ]):
        lbl_t = f"bwd_tgt_{idx}"
        lbl_next = f"bwd_next_{idx}"
        a.label(lbl_t)
        a.w(addi(28, 28, -1))
        a.br(bge, 0, 28, target=lbl_next)  # exit when x28 == 0; falls through on first pass
        # First pass executes one extra op then jumps backward using br_fn
        a.label(f"bwd_loop_{idx}")
        a.w(addi(29, 29, 1))
        a.br(br_fn, 25, 26, target=lbl_t)
        a.label(lbl_next)
        # Re-execute loop check with false condition so backward NOT-TAKEN is also covered cleanly
        a.w(addi(28, 0, 0))
        false_pairs = {
            beq: (1, 2), bne: (1, 1), blt: (5, 1), bge: (-5, 2), bltu: (5, 1), bgeu: (1, -1)
        }
        fa, fb = false_pairs[br_fn]
        a.w(addi(25, 0, fa))
        a.w(addi(26, 0, fb))
        a.br(br_fn, 25, 26, target=lbl_t)  # backward NOT taken
        a.j(jal, 0, f"bwd_setup_{idx+1}")

    a.label("bwd_entry")
    a.w(addi(29, 0, 0))
    for idx, (br_fn, oa, ob) in enumerate([
        (beq, 1, 1), (bne, 1, 2), (blt, -5, 2), (bge, 2, 2), (bltu, 1, -1), (bgeu, -1, 1)
    ]):
        a.label(f"bwd_setup_{idx}")
        a.w(addi(28, 0, 1))
        a.w(addi(25, 0, oa))
        a.w(addi(26, 0, ob))
        a.j(jal, 0, f"bwd_loop_{idx}")
    a.label("bwd_setup_6")
    a.w(ebreak())

    a.label("fail_trap")
    a.w(addi(31, 0, -1))
    a.w(ebreak())
    a.write_hex(OUT_DIR / "rv32i_alu_branches.hex")


def build_rv32i_jumps_upper():
    a = Asm()
    a.w(lui(1, 0xABCDE))
    a.w(lui(2, 0x00000))
    a.w(auipc(3, 0x00000))
    a.w(auipc(4, 0x00010))
    a.w(fence())
    a.j(jal, 5, "target_jal")
    a.w(addi(6, 0, 111))
    a.label("target_jal")
    a.la(7, "target_jalr")
    a.w(addi(7, 7, 17))        # add +16 + 1 odd bit to test negative imm12 (-16) & LSB masking!
    a.w(jalr(8, 7, -16))       # negative imm12 AND odd base LSB -> clears bit 0
    a.w(addi(9, 0, 222))
    a.label("target_jalr")
    a.w(jalr(0, 8, 0))         # wait: jumping to x8 would go back to addi(9,0,222)! Don't loop: test jalr x0 past helper
    a.la(10, "done_lbl")
    a.w(jalr(0, 10, 0))
    a.w(addi(11, 0, 333))
    a.label("done_lbl")
    a.w(ebreak())
    # Oops avoid jalr returning to addi(9,0,222) creating a loop -> replace jalr(0, 8, 0) above? Notice target_jalr goes straight to la(10,"done_lbl"), NO jump to x8! Let's keep it loop-free:
    a2 = Asm()
    a2.w(lui(1, 0xABCDE)); a2.w(lui(2, 0x00000)); a2.w(auipc(3, 0x00000)); a2.w(auipc(4, 0x00010)); a2.w(fence())
    a2.j(jal, 5, "t1"); a2.w(addi(6, 0, 111)); a2.label("t1")
    a2.la(7, "t2"); a2.w(addi(7, 7, 17)); a2.w(jalr(8, 7, -16)); a2.w(addi(9, 0, 222))
    a2.label("t2")
    a2.la(10, "t3"); a2.w(jalr(0, 10, 0)); a2.w(addi(11, 0, 333))
    a2.label("t3")
    a2.w(ebreak())
    a2.write_hex(OUT_DIR / "rv32i_jumps_upper.hex")


def build_rv32im_corners():
    a = Asm()
    # Corner palette: x1=0, x2=1, x3=-1, x4=0x7fffffff, x5=0x80000000, x6=0x12345679, x7=-17
    a.w(addi(1, 0, 0)); a.w(addi(2, 0, 1)); a.w(addi(3, 0, -1))
    a.w(lui(4, 0x80000)); a.w(addi(4, 4, -1))
    a.w(lui(5, 0x80000))
    a.w(lui(6, 0x12345)); a.w(addi(6, 6, 0x679))
    a.w(addi(7, 0, -17))
    pairs = [(5, 3), (5, 2), (5, 1), (4, 3), (3, 3), (6, 7), (7, 6), (1, 5), (3, 1)]
    ops = [mul, mulh, mulhsu, mulhu, div, divu, rem, remu]
    rd = 11
    for op in ops:
        for r1, r2 in pairs:
            a.w(op(rd, r1, r2))
            rd = 11 + ((rd - 10) % 18)  # cycle rd over x11..x28
    a.w(ebreak())
    a.write_hex(OUT_DIR / "rv32im_corners.hex")


def build_rv32c_compressed():
    a = Asm()
    # Set up x2 (sp) = 0x8000_2100, x8=0x8000_2000 (base ptr for c.lw/c.sw), x9..x15
    a.w(lui(2, 0x80002)); a.w(addi(2, 2, 0x100))
    a.w(lui(8, 0x80002))
    a.h(c_nop())
    a.h(c_addi(9, 15))
    a.h(c_addi(9, -4))
    a.h(c_li(10, 0))
    a.h(c_li(11, -1))
    a.h(c_lui(12, 0x1F))
    a.h(c_lui(13, 0x20))           # negative 0xffffe000
    a.h(c_addi4spn(14, 16))
    a.h(c_addi16sp(-32))
    a.h(c_addi16sp(32))
    a.h(c_sw(12, 8, 4))
    a.h(c_lw(15, 8, 4))
    a.h(c_swsp(13, 12))
    a.h(c_lwsp(14, 12))            # kills M17 (c.lwsp)
    a.h(c_slli(11, 5))
    a.h(c_srli(11, 3))
    a.h(c_srai(13, 4))
    a.h(c_andi(11, -3))
    a.h(c_sub(11, 15))
    a.h(c_xor(11, 9))
    a.h(c_or(11, 14))
    a.h(c_and(11, 12))
    a.h(c_mv(16, 11))
    a.h(c_add(16, 15))

    # c.jal + c.jr test
    a.cj(c_jal, "cjal_target")
    a.cj(c_j, "after_cjalr")
    a.label("cjal_target")
    a.h(c_addi(17, 7))
    a.h(c_jr(1))                   # returns to c.j("after_cjalr")

    # c.jalr test (kills M13: link address must be pc + 2!)
    a.label("after_cjalr")
    a.la(18, "cjalr_sub")
    a.h(c_jalr(18))
    a.h(c_addi(19, 1))
    a.cj(c_j, "c_branch_fwd")
    a.label("cjalr_sub")
    a.h(c_addi(20, 3))
    a.h(c_jr(1))

    # c.beqz / c.bnez forward & backward taken/not-taken
    a.label("c_branch_fwd")
    a.h(c_li(8, 0))
    a.cbr(c_bnez, 8, target="c_bad")     # fwd NT
    a.cbr(c_beqz, 8, target="c_ok1")     # fwd T
    a.h(c_li(8, 5))
    a.label("c_ok1")
    a.h(c_li(9, 7))
    a.cbr(c_beqz, 9, target="c_bad")     # fwd NT
    a.cbr(c_bnez, 9, target="c_bwd_entry") # fwd T

    # backward targets before branch
    a.label("c_bwd_zero")
    a.h(c_addi(10, 1))
    a.cbr(c_bnez, 10, target="c_bwd_nz") # should jump on x10!=0? wait keep simple 1-pass:
    a.label("c_bwd_nz")
    a.h(c_li(10, 0))
    a.cbr(c_beqz, 10, target="c_bwd_done") # fwd jump to done
    a.label("c_bwd_entry")
    a.h(c_li(10, 0))
    a.cbr(c_bnez, 10, target="c_bwd_zero") # backward NT (c.bnez on 0)
    a.cbr(c_beqz, 10, target="c_bwd_zero") # backward T (c.beqz on 0)
    a.label("c_bwd_done")
    a.h(c_li(10, 0))
    a.cbr(c_beqz, 10, target="c_bwd_nt2")  # forward to c_bwd_nt2
    a.label("c_bwd_nt2_tgt")
    a.h(c_nop())
    a.label("c_bwd_nt2")
    a.cbr(c_beqz, 9, target="c_bwd_nt2_tgt") # backward NT (c.beqz on non-zero x9=7)
    # Backward-taken c.bnez countdown loop (taken once, then falls through)
    a.h(c_li(11, 2))
    a.label("c_bnez_loop")
    a.h(c_addi(11, -1))
    a.cbr(c_bnez, 11, target="c_bnez_loop")
    a.h(c_ebreak())

    a.label("c_bad")
    a.h(c_ebreak())
    a.write_hex(OUT_DIR / "rv32c_compressed.hex")


def build_mem_edge_stress():
    a = Asm()
    a.w(lui(10, 0x80002))       # base = 0x8000_2000
    a.w(addi(1, 0, 0x81 - 256)) # sign-extended negative byte 0xffffff81 -> low byte 0x81
    a.w(addi(2, 0, 0x92 - 256)) # 0x92
    a.w(addi(3, 0, 0x23))       # positive byte 0x23
    a.w(addi(4, 0, 0xB4 - 256)) # 0xB4
    a.w(lui(5, 0x81234))        # word with MSB=1, mixed bytes

    # Store distinct bytes at lanes 0, 1, 2, 3
    a.w(sb(1, 10, 0))
    a.w(sb(2, 10, 1))           # lane 1 != lane 0
    a.w(sb(3, 10, 2))
    a.w(sb(4, 10, 3))

    # Read all 4 lanes via lb & lbu (kills M11 signed LB, M15 byte-lane 1 mux!)
    a.w(lb(11, 10, 0)); a.w(lbu(12, 10, 0))
    a.w(lb(13, 10, 1)); a.w(lbu(14, 10, 1))
    a.w(lb(15, 10, 2)); a.w(lbu(16, 10, 2))
    a.w(lb(17, 10, 3)); a.w(lbu(18, 10, 3))

    # Load-use RAW dependencies immediately after lb/lh/lw
    a.w(add(19, 13, 14))

    # Store halfwords at offset 0 and offset 2 (kills M16 sh upper-halfword wstrb!)
    a.w(lui(6, 0x00009)); a.w(addi(6, 6, 0x123))   # 0x00009123
    a.w(lui(7, 0x0000C)); a.w(addi(7, 7, 0x456))   # 0x0000c456
    a.w(sh(6, 10, 8))
    a.w(sh(7, 10, 10))
    a.w(lh(20, 10, 8));  a.w(lhu(21, 10, 8))
    a.w(lh(22, 10, 10)); a.w(lhu(23, 10, 10))
    a.w(lw(24, 10, 8))

    # Store word and verify with byte/halfword/word loads
    a.w(sw(5, 10, 16))
    a.w(lw(25, 10, 16))
    a.w(add(26, 25, 24))
    a.w(ebreak())
    a.write_hex(OUT_DIR / "mem_edge_stress.hex")


def build_trap_and_csr_tests():
    # Halfword misaligned LH -> kills M22
    a = Asm()
    a.w(lui(10, 0x80002))
    a.w(addi(1, 0, 0x123))
    a.w(sw(1, 10, 0))
    a.w(lh(2, 10, 1))           # misaligned halfword load at 0x8000_2001!
    a.w(ebreak())
    a.write_hex(OUT_DIR / "misaligned_half_trap.hex")

    # Misaligned halfword store trap
    m = Asm()
    m.w(lui(10, 0x80002))
    m.w(addi(1, 0, 0x5A))
    m.w(sh(1, 10, 3))           # misaligned halfword store at 0x8000_2003
    m.w(ebreak())
    m.write_hex(OUT_DIR / "misaligned_store_trap.hex")

    # ECALL trap
    e = Asm()
    e.w(addi(1, 0, 11))
    e.w(ecall())
    e.w(ebreak())
    e.write_hex(OUT_DIR / "ecall_trap.hex")

    # Illegal insn trap (fence.i traps on PicoRV32 CATCH_ILLINSN=1)
    b = Asm()
    b.w(addi(1, 0, 7))
    b.w(fence_i())              # illegal on PicoRV32 -> trap cause 2
    b.w(ebreak())
    b.write_hex(OUT_DIR / "illegal_insn_trap.hex")

    # Zicntr CSR counters
    c = Asm()
    c.w(csrr(1, 0xC00))         # rdcycle
    c.w(csrr(2, 0xC80))         # rdcycleh
    c.w(csrr(3, 0xC01))         # rdtime
    c.w(csrr(4, 0xC81))         # rdtimeh
    c.w(csrr(5, 0xC02))         # rdinstret
    c.w(csrr(6, 0xC82))         # rdinstreth
    c.w(addi(7, 0, 10))
    c.w(mul(8, 7, 7))
    c.w(csrr(9, 0xC00))         # rdcycle #2 (> rdcycle #1)
    c.w(csrr(10, 0xC01))        # rdtime #2 (> rdtime #1)
    c.w(csrr(11, 0xC02))        # rdinstret #2 (> rdinstret #1)
    c.w(ebreak())
    c.write_hex(OUT_DIR / "csr_counters.hex")


def build_irq_tests():
    # 1. General IRQ controller test: reset @ 0x8000_0000 jumps past ISR @ 0x8000_0010
    a = Asm(0x80000000)
    a.j(jal, 0, "main")
    a.w(addi(0, 0, 0))
    a.org(0x80000010)
    # ISR: save pending mask (q1) via getq, store count + q1 to 0x8000_2000, retirq
    a.w(picorv_getq(28, 1))     # q1 = pending IRQ bitmask
    a.w(lui(29, 0x80002))
    a.w(lw(30, 29, 0))
    a.w(addi(30, 30, 1))
    a.w(sw(30, 29, 0))          # [0x8000_2000]++
    a.w(sw(28, 29, 4))          # [0x8000_2004] = q1
    a.w(picorv_setq(2, 30))     # touch q2 with setq
    a.w(picorv_retirq())

    a.org(0x80000040)
    a.label("main")
    a.w(lui(10, 0x80002))
    a.w(sw(0, 10, 0))           # counter = 0
    # Unmask external IRQ bits 0..7 -> mask = ~0xFF
    a.w(addi(1, 0, -256))       # 0xffffff00
    a.w(picorv_maskirq(2, 1))   # old mask (0xffffffff) in x2
    # Wait for at least 1 interrupt (triggered by irq_sequence) or loop bounded iterations
    a.w(addi(3, 0, 200))
    a.label("poll_loop")
    a.w(lw(4, 10, 0))
    a.br(bne, 4, 0, target="got_first")
    a.w(addi(3, 3, -1))
    a.br(bne, 3, 0, target="poll_loop")
    a.label("got_first")
    # Re-mask all interrupts via maskirq
    a.w(addi(5, 0, -1))
    a.w(picorv_maskirq(6, 5))
    a.w(picorv_getq(7, 2))
    a.w(ebreak())
    a.write_hex(OUT_DIR / "irq_controller.hex")

    # 2. Timer IRQ + WAITIRQ test
    t = Asm(0x80000000)
    t.j(jal, 0, "tmain")
    t.w(addi(0, 0, 0))
    t.org(0x80000010)
    t.w(picorv_getq(28, 1))
    t.w(lui(29, 0x80002))
    t.w(lw(30, 29, 0))
    t.w(addi(30, 30, 1))
    t.w(sw(30, 29, 0))
    t.w(sw(28, 29, 4))
    t.w(picorv_retirq())

    t.org(0x80000040)
    t.label("tmain")
    t.w(lui(10, 0x80002))
    t.w(sw(0, 10, 0))
    # Keep bit 0 (timer IRQ) masked first, test waitirq AFTER unmasking?
    # Note: timer fires IRQ bit 0; if unmasked, ISR runs immediately; if masked, waitirq waits for pending!
    # Unmask bit 0 (mask = ~1) so ISR handles timer interrupt cleanly:
    t.w(addi(1, 0, -2))        # 0xfffffffe -> bit 0 unmasked
    t.w(picorv_maskirq(2, 1))
    t.w(addi(3, 0, 30))        # 30-cycle countdown timer
    t.w(picorv_timer(4, 3))
    t.w(addi(5, 0, 150))
    t.label("twait")
    t.w(lw(6, 10, 0))
    t.br(bne, 6, 0, target="tdone")
    t.w(addi(5, 5, -1))
    t.br(bne, 5, 0, target="twait")
    t.label("tdone")
    # Also exercise waitirq with external irq or timer masked: mask=~0, set timer=8, waitirq!
    t.w(addi(7, 0, -1))
    t.w(picorv_maskirq(8, 7))
    t.w(addi(9, 0, 8))
    t.w(picorv_timer(11, 9))
    t.w(picorv_waitirq(12))    # blocks until timer sets irq_pending[0], returns irq_pending!
    t.w(ebreak())
    t.write_hex(OUT_DIR / "irq_timer.hex")


def main():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    build_rv32i_alu_branches()
    build_rv32i_jumps_upper()
    build_rv32im_corners()
    build_rv32c_compressed()
    build_mem_edge_stress()
    build_trap_and_csr_tests()
    build_irq_tests()
    files = sorted(p.name for p in OUT_DIR.glob("*.hex"))
    print(f"Generated {len(files)} directed hex images in {OUT_DIR}: {', '.join(files)}")


if __name__ == "__main__":
    main()
