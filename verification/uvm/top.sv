interface fabric_if(input bit clk);
  logic resetn,rr,available,release_dma,cv,ci,cr,dv,dr,busy,owner,select_dma,accept,done,trap,last_dma;
  logic [15:0] burst_words;
  logic [31:0] ca,cw,da,dw,addr,wdata,rdata;
  logic [3:0] cs,ds,strb;
endinterface
`define FABRIC_BUS $root.fabric_top.bus
package fabric_pkg;
  bit reset_drive,policy_drive,release_drive,available_drive;
  bit [15:0] words_drive;
  import uvm_pkg::*;
  typedef struct packed {bit valid,instr,ready; bit [31:0] addr,data; bit [3:0] mask;} port_sample;
  class master_monitor extends uvm_monitor;
    
    bit dma;
    uvm_analysis_port #(port_sample) ap;
    function new(string name, bit d);
      super.new(name,null);  dma=d; ap=new("ap",this);
    endfunction
    function void sample();
      port_sample p;
      if(dma) p={`FABRIC_BUS.dv,1'b0,`FABRIC_BUS.dr,`FABRIC_BUS.da,`FABRIC_BUS.dw,`FABRIC_BUS.ds};
      else p={`FABRIC_BUS.cv,`FABRIC_BUS.ci,`FABRIC_BUS.cr,`FABRIC_BUS.ca,`FABRIC_BUS.cw,`FABRIC_BUS.cs};
      ap.write(p);
    endfunction
  endclass
  class port_sink extends uvm_tlm_if_base #(port_sample);
    port_sample p;
    virtual function void write(port_sample t); p=t; endfunction
  endclass
  class dma_agent extends uvm_agent;
    
    function new(); super.new("dma_config",null);  endfunction
    function void program_words(int words);
      release_drive=words!=0; words_drive=words;
    endfunction
  endclass
  class sram_agent extends uvm_agent;
    
    function new(); super.new("sram",null);  endfunction
    function void respond(bit available); available_drive=available; endfunction
  endclass
  `include "scoreboard.svh"
  class scenario extends uvm_sequence;
    
    checker_sb sb;
    dma_agent cfg;
    sram_agent ram;
    master_monitor cpu,dma;
    int seed,policy,randomize_traffic;
    string path;
    function new();
      super.new("scenario"); 
      void'($value$plusargs("seed=%d",seed)); void'($value$plusargs("policy=%d",policy));
      void'($value$plusargs("random=%d",randomize_traffic)); void'($value$plusargs("csv=%s",path));
      sb=new(path); cfg=new(); ram=new(); cpu=new("cpu",0); dma=new("dma",1);
      cpu.ap.connect(sb.cpu); dma.ap.connect(sb.dma);
    endfunction
    virtual task body();
      int unsigned rng;
      int words,blocked=0;
      bit avail;
      rng=seed; reset_drive=0; policy_drive=policy; cfg.program_words(0); ram.respond(1);
      repeat(4) @(negedge `FABRIC_BUS.clk);
      reset_drive=1;
      for(int t=0;t<40000;t++) begin
        rng=rng*1664525+1013904223;
        words=0;
        if(t>=22 && t<22+112*97 && (t-22)%97==0) words=randomize_traffic?1+rng[20:17]:12;
        avail=randomize_traffic?(blocked==2 || rng[31:30]!=0):((t+seed)%7>=2);
        blocked=avail?0:blocked+1;
        cfg.program_words(words); ram.respond(avail);
        #2; cpu.sample(); dma.sample(); sb.tick(t);
        @(negedge `FABRIC_BUS.clk);
      end
      if(sb.req>=0 || sb.pending || sb.words!=sb.issued || sb.reads!=512 || !`FABRIC_BUS.done)
        $fatal(1,"timeout_or_outstanding reads=%0d pending_load=%0d",sb.reads,sb.req);
      $fclose(sb.fd);
      $display("RESULT %0d %0d %0d %0d",sb.words*4,sb.loop_cycles,sb.cross_mask,sb.winner_mask);
    endtask
  endclass
endpackage
module fabric_top;
  import fabric_pkg::*;
  bit clk;
  always #5 clk=!clk;
  fabric_if bus(clk);
  always @(negedge clk) begin
    #1;
    {bus.resetn,bus.rr,bus.release_dma,bus.available,bus.burst_words} =
      {reset_drive,policy_drive,release_drive,available_drive,words_drive};
  end
  soc dut(.clk,.resetn(bus.resetn),.rr(bus.rr),.available(bus.available),.release_dma(bus.release_dma),
    .burst_words(bus.burst_words),.cv(bus.cv),.ci(bus.ci),.cr(bus.cr),.dv(bus.dv),.dr(bus.dr),
    .busy(bus.busy),.owner(bus.owner),.select_dma(bus.select_dma),.accept(bus.accept),.ca(bus.ca),
    .cw(bus.cw),.da(bus.da),.dw(bus.dw),.addr(bus.addr),.wdata(bus.wdata),.rdata(bus.rdata),
    .cs(bus.cs),.ds(bus.ds),.strb(bus.strb),.done(bus.done),.trap(bus.trap),.inspect('0),.inspected());
  assign bus.last_dma=dut.last_dma;
  wire cg=!bus.busy && bus.cv && !bus.select_dma;
  wire dg=!bus.busy && bus.dv && bus.select_dma;
`ifdef SOC_WAVES
  wire cpu_load=bus.cv && !bus.ci && bus.cs==0;
  wire load_grant=cpu_load && cg;
  wire load_complete=cpu_load && bus.cr;
  wire dma_request=bus.dv;
  wire dma_owns_port=bus.busy && bus.owner;
  wire sram_available=bus.available;
  wire [31:0] cpu_address=bus.ca;
  int unsigned active_edge;
  always @(posedge clk) if(bus.resetn) active_edge<=active_edge+1;
  initial begin
    string path;
    if (!$value$plusargs("wave=%s",path)) $fatal;
    $dumpfile(path);
    $dumpvars(1,fabric_top);
  end
`endif
  assert property (@(posedge clk) disable iff(!bus.resetn) $onehot0({cg,dg}));
  assert property (@(posedge clk) disable iff(!bus.resetn) bus.busy && !bus.available |=>
                   bus.busy && $stable({bus.owner,bus.addr,bus.strb,bus.wdata}));
  initial begin
    scenario seq=new();
    seq.start(null);
    for(int a=0;a<65536;a++)
      if(dut.ram[a/4][(a%4)*8+:8]!=seq.sb.mem[a]) $fatal(1,"final SRAM byte %0d",a);
    $finish;
  end
endmodule
