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
  class checker_sb extends uvm_scoreboard;
    
    port_sink cpu,dma;
    byte unsigned mem[65536];
    bit pending,owner,last;
    port_sample saved;
    int req=-1,g=-1,reads,words,steps,loop_cycles,issued,fd;
    int age[2], cross_mask,winner_mask;
    function void putword(int a,int d);
      for(int j=0;j<4;j++) mem[a+j]=d>>(8*j);
    endfunction
    function new(string path);
      string fw;
      int f,d,a=0;
      super.new("scoreboard",null);  cpu=new; dma=new;
      void'($value$plusargs("fw=%s",fw)); f=$fopen(fw,"r");
      while($fscanf(f,"%h",d)==1) begin putword(a,d); a+=4; end
      $fclose(f);
      for(int i=0;i<512;i++) putword(4096+4*i,17*i+7);
      for(int i=0;i<4096;i++) putword(16384+4*i,'hbadc0000^(i*2654435761));
      fd=$fopen(path,"w"); if(!fd) $fatal;
      $fdisplay(fd,"load,request,grant,completion,wait,service,latency");
    endfunction
    function void tick(int t);
      bit grant_dma,load;
      int data;
      load=cpu.p.valid && !cpu.p.instr && !cpu.p.mask;
      if(load && req<0) req=t;
      if(req>=0 && (!load || cpu.p.addr!=4096+4*reads)) $fatal(1,"load_order cycle=%0d",t);
      if(`FABRIC_BUS.last_dma!=last) $fatal(1,"rr_history cycle=%0d",t);
      if(`FABRIC_BUS.busy!=pending || `FABRIC_BUS.trap) $fatal(1,"outstanding cycle=%0d",t);
      if(dma.p.valid!=(steps<2*issued)) $fatal(1,"dma_offer cycle=%0d",t);
      if(cpu.p.ready!=(pending && `FABRIC_BUS.available && !owner) ||
         dma.p.ready!=(pending && `FABRIC_BUS.available && owner)) $fatal(1,"response_owner cycle=%0d pending=%b owner=%b available=%b ready=%b%b",t,pending,owner,`FABRIC_BUS.available,cpu.p.ready,dma.p.ready);
      cross_mask |= 1 << {`FABRIC_BUS.rr,(cpu.p.valid && dma.p.valid),(pending && !`FABRIC_BUS.available)};
      for(int i=0;i<2;i++) begin
        if(!(i?dma.p.valid:cpu.p.valid) || (i?dma.p.ready:cpu.p.ready)) age[i]=0;
        else age[i]++;
        if(`FABRIC_BUS.rr && age[i]>7) $fatal(1,"rr_bound cycle=%0d",t);
      end
      if(pending) begin
        if(`FABRIC_BUS.owner!=owner || `FABRIC_BUS.addr!=saved.addr || `FABRIC_BUS.strb!=saved.mask || `FABRIC_BUS.wdata!=saved.data)
          $fatal(1,"held_payload cycle=%0d",t);
        if(`FABRIC_BUS.available) begin
          for(int j=0;j<4;j++) data[8*j+:8]=mem[saved.addr+j];
          if(data!=`FABRIC_BUS.rdata) $fatal(1,"read_response cycle=%0d",t);
          if(owner) begin
            if(saved.addr!=(steps%2?32768:16384)+4*(steps/2) || saved.mask!=(steps%2?15:0))
              $fatal(1,"dma_descriptor cycle=%0d",t);
            if(saved.mask) begin
              for(int j=0;j<4;j++) if(saved.data[8*j+:8]!=mem[16384+4*words+j]) $fatal;
              words++;
            end
            steps++;
          end else if(load) begin
            if(g<req || t<=g || (g-req)+(t-g)!=t-req) $fatal;
            $fdisplay(fd,"%0d,%0d,%0d,%0d,%0d,%0d,%0d",reads,req,g,t,g-req,t-g,t-req);
            reads++; req=-1; g=-1;
          end else if(saved.mask) begin
            if(saved.addr!=12288 || saved.mask!=15 || saved.data!=2227456) $fatal;
            loop_cycles=t+1;
          end
          for(int j=0;j<4;j++) if(saved.mask[j]) mem[saved.addr+j]=saved.data[8*j+:8];
          last=owner; pending=0;
        end
      end else if(cpu.p.valid || dma.p.valid) begin
        grant_dma=dma.p.valid && (!cpu.p.valid || !`FABRIC_BUS.rr || !last);
        if(`FABRIC_BUS.select_dma!=grant_dma) $fatal(1,"grant_owner cycle=%0d",t);
        if(last && cpu.p.valid && dma.p.valid) winner_mask |= 1 << {`FABRIC_BUS.rr,grant_dma};
        owner=grant_dma; saved=owner?dma.p:cpu.p; pending=1;
        if(!owner && load) g=t;
      end
      if(`FABRIC_BUS.release_dma) issued+=`FABRIC_BUS.burst_words;
    endfunction
  endclass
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
