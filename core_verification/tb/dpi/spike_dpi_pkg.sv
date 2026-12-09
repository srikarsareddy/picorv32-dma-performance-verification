// =============================================================================
// spike_dpi_pkg.sv
//   DPI-C imports for the Spike reference model (tb/dpi/spike_wrapper.cc).
//
//   C <-> SV type mapping (IEEE 1800-2012 Annex H):
//     const char*      <- input  string
//     uint32_t         <- input  int unsigned
//     uint32_t*        <- output int unsigned
//     uint64_t*        <- output longint unsigned
//     uint32_t regs[]  <- output int unsigned regs[32]   (fixed-size unpacked
//                                                         array = C array ptr)
//
//   All imports are plain functions (zero simulation time, no SV callbacks),
//   so no `context` qualifier is needed.
// =============================================================================
`ifndef SPIKE_DPI_PKG_SV
`define SPIKE_DPI_PKG_SV

package spike_dpi_pkg;

  // ---------------------------------------------------------------------------
  // Defaults - must match spike_wrapper.cc
  // ---------------------------------------------------------------------------
  localparam string     SPIKE_DEFAULT_ISA      = "rv32imc_zicsr_zicntr";
  localparam bit [31:0] SPIKE_DEFAULT_START_PC = 32'h8000_0000;
  localparam int        SPIKE_NUM_GPRS         = 32;

  // ---------------------------------------------------------------------------
  // Core API
  // ---------------------------------------------------------------------------

  // Create the Spike hart (ISA/start PC defaults above) and load a
  // $readmemh-style hex image (`@` = byte address). Re-callable.
  import "DPI-C" function void spike_init(input string hex_file);

  // Execute up to num_steps instructions; stops early on the first trap.
  import "DPI-C" function void spike_step(input int unsigned num_steps);

  // Architectural state after the last step:
  //   pc   : next PC to execute (zero-extended 32-bit value)
  //   regs : x0..x31
  //   trap : 1 if the last spike_step() call ended in a trap
  import "DPI-C" function void spike_get_state(output longint unsigned pc,
                                               output int unsigned     regs[SPIKE_NUM_GPRS],
                                               output int unsigned     trap);

  // ---------------------------------------------------------------------------
  // Extensions (used by the scoreboard)
  // ---------------------------------------------------------------------------

  // Full init. Empty isa/log_file select defaults / no log.
  // Returns 0 on success, -1 on failure.
  import "DPI-C" function int spike_init_ex(input string       hex_file,
                                            input string       isa,
                                            input int unsigned start_pc,
                                            input string       log_file);

  // Commit record of the last stepped instruction, RVFI convention:
  //   rd_addr == 0          -> no GPR write
  //   mem_addr word-aligned, mem_[rw]mask = byte lanes,
  //   mem_wdata in its lanes (other lanes 0), mem_rdata = full word.
  import "DPI-C" function void spike_get_commit(output int unsigned pc_rdata,
                                                output int unsigned pc_wdata,
                                                output int unsigned insn,
                                                output int unsigned rd_addr,
                                                output int unsigned rd_wdata,
                                                output int unsigned mem_addr,
                                                output int unsigned mem_rmask,
                                                output int unsigned mem_wmask,
                                                output int unsigned mem_rdata,
                                                output int unsigned mem_wdata,
                                                output int unsigned trap,
                                                output int unsigned cause);

  // Overwrite a GPR (x0 ignored). Used to copy non-deterministic results
  // (rdcycle/rdinstret/rdtime) from the DUT into Spike.
  import "DPI-C" function void spike_set_gpr(input int unsigned idx,
                                             input int unsigned value);

  // Print statistics and destroy the model.
  import "DPI-C" function void spike_fini();

endpackage : spike_dpi_pkg

`endif // SPIKE_DPI_PKG_SV
