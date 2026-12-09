#include "Vsoc.h"
#include "verilated.h"
#include <algorithm>
#include <fstream>
#include <iostream>
#include <map>
#include <sstream>
#include <stdexcept>
#include <vector>

static void check(bool ok, const char* msg, int t) {
    if (!ok) throw std::runtime_error(std::string(msg)+" at cycle "+std::to_string(t));
}
struct Bus { bool dma; unsigned addr, data, mask; };
int main(int argc, char** argv) {
    Verilated::commandArgs(argc,argv);
    Vsoc s;
    bool rr=std::stoi(argv[1]);
    int stalls=std::stoi(argv[2]), seed=std::stoi(argv[3]), window=std::stoi(argv[4]);
    std::map<int,int> releases;
    std::stringstream list(argv[5]);
    std::string item;
    while(std::getline(list,item,',')) {
        auto pos=item.find(':');
        releases[std::stoi(item.substr(0,pos))]+=std::stoi(item.substr(pos+1));
    }
    std::ofstream reads(argv[6]);
    std::ofstream trace;
    if (argc>8) {
        trace.open(argv[8]);
        trace<<"cycle,available,cpu_valid,cpu_instr,cpu_address,dma_valid,event,owner,address,mask\n";
    }
    reads<<"load,address,request,grant,completion,wait,service,latency,status\n";
    auto edge=[&](){s.clk=1;s.eval();s.clk=0;s.eval();};
    s.resetn=0;s.clk=0;s.rr=rr;s.release_dma=0;s.available=1;s.eval();
    for(int i=0;i<4;i++) edge();
    s.resetn=1;
    std::vector<unsigned> memory(16384);
    for(int i=0;i<16384;i++){s.inspect=i;s.eval();memory[i]=s.inspected;}
    int req=-1,grant=-1,n=0,completed=-1,last=-1,writes=0,issued=0,steps=0;
    bool pending=false;
    Bus b{};
    for(int t=0;t<window;t++) {
        // A seven-cycle mask: zero, one or two contiguous blocked edges.
        s.available=(t+seed)%7>=stalls;
        auto release=releases.find(t);
        s.release_dma=release!=releases.end();
        s.burst_words=s.release_dma ? release->second : 0;
        s.eval();
        check(!s.trap,"CPU trap",t);
        check(bool(s.busy)==pending,"lost/duplicated outstanding transfer",t);
        check(bool(s.dv)==(steps<2*issued),"DMA offer",t);
        bool load=s.cv && !s.ci && !s.cs;
        if(trace.is_open() && t>=18 && t<=35) {
            bool dma=s.busy ? s.owner : s.select_dma;
            bool active=s.busy || s.cv || s.dv;
            const char* event=s.busy ? (s.available?"completion":"stall") : (active?"grant":"idle");
            trace<<t<<','<<int(s.available)<<','<<int(s.cv)<<','<<int(s.ci)<<','<<s.ca<<','
                 <<int(s.dv)<<','<<event<<','<<(active?(dma?"DMA":"CPU"):"")<<','
                 <<(s.busy?s.addr:(dma?s.da:s.ca))<<','<<int(s.busy?s.strb:(dma?s.ds:s.cs))<<'\n';
        }
        if(load && req<0) req=t;
        if(req>=0) check(load && s.ca==4096u+4*n,"CPU request changed",t);
        if(!pending && (s.cv || s.dv)) {
            bool dma=s.dv && (!s.cv || !rr || last!=1);
            check(dma==bool(s.select_dma),"arbitration",t);
            b={dma,dma?s.da:s.ca,dma?s.dw:s.cw,dma?s.ds:s.cs};
            if(!dma && load) {check(grant<0,"duplicate grant",t);grant=t;}
            pending=true;
        } else if(pending) {
            check(s.owner==b.dma && s.addr==b.addr && s.strb==b.mask &&
                  (!b.mask || s.wdata==b.data),"latched transfer changed",t);
            check(b.dma ? s.dv && s.da==b.addr && s.ds==b.mask :
                          s.cv && s.ca==b.addr && s.cs==b.mask,"owner withdrew",t);
            if(s.available) {
                check(b.addr<65536 && b.addr%4==0,"invalid address",t);
                unsigned &word=memory.at(b.addr/4);
                check(s.rdata==word,"SRAM read mismatch",t);
                if(b.dma) {
                    bool wr=steps%2;
                    check(b.addr==(wr?32768u:16384u)+4*(steps/2) &&
                          b.mask==(wr?15:0),"DMA sequence",t);
                    if(wr){check(b.data==memory[4096+writes],"DMA data",t);writes++;}
                    steps++;
                } else if(load) {
                    check(grant>=req && s.rdata==unsigned(17*n+7),"CPU load",t);
                    reads<<n<<','<<b.addr<<','<<req<<','<<grant<<','<<t<<','
                         <<grant-req<<','<<t-grant<<','<<t-req<<",complete\n";
                    n++; req=grant=-1;
                } else if(b.mask) {
                    check(b.addr==12288 && b.mask==15 && n==512 &&
                          b.data==17*511*512/2+7*512,"CPU checksum",t);
                    completed=t+1;
                }
                if(b.mask) word=b.data;
                last=b.dma; pending=false;
            }
        }
        check(s.cr==(s.busy && s.available && !s.owner) &&
              s.dr==(s.busy && s.available && s.owner),"response routing",t);
        issued+=s.burst_words;
        edge();
    }
    if(req>=0) {
        reads<<n<<','<<4096+4*n<<','<<req<<',';
        if(grant>=0) reads<<grant;
        reads<<",,,,,unfinished\n";
    }
    for(int i=0;i<16384;i++){s.inspect=i;s.eval();check(s.inspected==memory[i],"final SRAM",window);}
    check(bool(s.done)==(completed>=0),"completion flag",window);
    std::cout<<n<<" "<<writes*4<<" "<<completed<<" "<<(req>=0)<<" "<<issued*4<<"\n";
}
