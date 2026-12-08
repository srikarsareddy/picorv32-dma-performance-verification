module soc(input logic clk, resetn, rr, available, release_dma,
           input logic [15:0] burst_words,
           output logic cv, ci, cr, dv, dr, busy, owner, select_dma, accept,
           output logic [31:0] ca, cw, da, dw, addr, wdata, rdata,
           output logic [3:0] cs, ds, strb,
           output logic done, trap,
           input logic [13:0] inspect, output logic [31:0] inspected);
  logic cpu_valid, last_dma;
  logic [31:0] ram [0:16383];
  string firmware;
  initial begin
    for (int i=0;i<16384;i++) ram[i]=0;
    for (int i=0;i<512;i++) ram[1024+i]=17*i+7;
    for (int i=0;i<4096;i++) ram[4096+i]=32'hbadc0000 ^ (i*2654435761);
    if (!$value$plusargs("fw=%s",firmware)) $fatal;
    $readmemh(firmware,ram);
  end
  assign inspected=ram[inspect];
  picorv32 #(.COMPRESSED_ISA(0)) cpu (
    .clk(clk),.resetn(resetn),.trap(trap),.mem_valid(cpu_valid),.mem_instr(ci),
    .mem_ready(cr),.mem_addr(ca),.mem_wdata(cw),.mem_wstrb(cs),.mem_rdata(rdata),
    .irq(0),.pcpi_wr(0),.pcpi_rd(0),.pcpi_wait(0),.pcpi_ready(0));
  assign cv=cpu_valid && !done;
  // Each release adds words to the descriptor queue. Read then write each word.
  logic [15:0] released, copied;
  logic writing;
  assign dv=copied<released;
  assign da=(writing ? 32'h8000 : 32'h4000)+4*copied;
  assign ds=writing ? 4'hf : 0;
  always_ff @(posedge clk) begin
    if (!resetn) begin
      released<=0; copied<=0; writing<=0; dw<=0;
    end else begin
      if (release_dma) released<=released+burst_words;
      if (dr) begin
        writing<=!writing;
        if (writing) copied<=copied+1;
        else dw<=rdata;
      end
    end
  end
  assign select_dma=dv && (!cv || !rr || !last_dma);
  assign accept=busy && available;
  `ifdef SOC_DV_FAULTS
  wire wrong_route=$test$plusargs("wrong_route");
  assign cr=accept && (!owner ^ wrong_route);
  assign dr=accept && (owner ^ wrong_route);
`else
  assign cr=accept && !owner;
  assign dr=accept && owner;
`endif
  assign rdata=ram[addr[15:2]];
  always_ff @(posedge clk) begin
    if (!resetn) begin
      busy<=0; owner<=0; last_dma<=0; done<=0;
    end else if (busy) begin
      `ifdef SOC_DV_FAULTS
      if (!available && rr && $test$plusargs("advance_rr")) last_dma<=!last_dma;
`endif
      if (available) begin
        busy<=0; last_dma<=owner;
        for(int i=0;i<4;i++) if(strb[i]) ram[addr[15:2]][8*i+:8]<=wdata[8*i+:8];
        if (!owner && addr==32'h3000 && strb==15) done<=1;
      end
    end else if (cv || dv) begin
      busy<=1; owner<=select_dma;
      addr<=select_dma ? da : ca;
      wdata<=select_dma ? dw : cw;
      strb<=select_dma ? ds : cs;
    end
  end
endmodule

