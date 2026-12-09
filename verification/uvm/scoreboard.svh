// Included inside fabric_pkg in top.sv.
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
