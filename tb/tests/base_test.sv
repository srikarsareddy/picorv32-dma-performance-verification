// =============================================================================
// base_test.sv
//   Base UVM test for PicoRV32 (RV32IMC) lockstep co-simulation with Spike.
//
//   Responsibilities:
//     1. Parse +HEX_FILE=<path> (and optional +MAX_INSNS=<n>, +MAX_CYCLES=<n>).
//     2. Build picorv32_env and configure the memory agent (0..5 random wait
//        states by default).
//     3. Load the .hex file into the UVM memory associative array (mem_model).
//     4. Initialize the Spike golden reference via DPI-C spike_init(hex_file).
//     5. Run until the core halts (rvfi_halt / trap on ebreak/ecall), writes
//        to the tohost/signature exit address, or hits the instruction/cycle
//        limit.
// =============================================================================
`ifndef BASE_TEST_SV
`define BASE_TEST_SV

class base_test extends uvm_test;

  `uvm_component_utils(base_test)

  picorv32_env      env;
  picorv32_env_cfg  env_cfg;

  string            hex_file;
  int unsigned      max_insns  = 100_000;
  int unsigned      max_cycles = 1_000_000;
  int unsigned      drain_cycles = 20;

  function new(string name = "base_test", uvm_component parent = null);
    super.new(name, parent);
  endfunction

  // ---------------------------------------------------------------------------
  // build_phase: read +HEX_FILE, create env_cfg and env
  // ---------------------------------------------------------------------------
  virtual function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    env_cfg = picorv32_env_cfg::type_id::create("env_cfg");
    env_cfg.apply_plusargs();

    if (!$value$plusargs("HEX_FILE=%s", hex_file)) begin
      if (env_cfg.hex_file != "")
        hex_file = env_cfg.hex_file;
      else if (!uvm_config_db#(string)::get(this, "", "default_hex", hex_file))
        `uvm_fatal("NO_HEX_FILE", "Missing +HEX_FILE=<path> plusarg on simulation command line")
    end
    env_cfg.hex_file = hex_file;

    void'($value$plusargs("MAX_INSNS=%d",  max_insns));
    void'($value$plusargs("MAX_CYCLES=%d", max_cycles));

    // Configure random memory backpressure (0 to 5 wait states)
    configure_mem(env_cfg.mem_cfg);

    uvm_config_db#(picorv32_env_cfg)::set(this, "env", "env_cfg", env_cfg);
    env = picorv32_env::type_id::create("env", this);
  endfunction

  // Override in derived tests to customize wait-state delays
  virtual function void configure_mem(mem_agent_cfg mcfg);
    mcfg.set_delay_range(0, 5);
    mcfg.randomize_idle_rdata  = 1'b1;
    // Allow speculative fetches into uninitialized bytes right after branches/ret
    mcfg.uninit_fetch_is_error = 1'b0;
    mcfg.uninit_load_warn      = 1'b1;
  endfunction

  // ---------------------------------------------------------------------------
  // end_of_elaboration_phase: load UVM associative array & init Spike via DPI-C
  // ---------------------------------------------------------------------------
  virtual function void end_of_elaboration_phase(uvm_phase phase);
    super.end_of_elaboration_phase(phase);

    `uvm_info("TEST", $sformatf("Loading program image '%s' into UVM memory model...", hex_file), UVM_LOW)
    if (!env.get_mem().load_hex(hex_file, env_cfg.progaddr_reset))
      `uvm_fatal("HEX_LOAD_ERR", $sformatf("Failed to load '%s' into UVM memory", hex_file))

    if (env_cfg.cosim_enable) begin
      `uvm_info("TEST", $sformatf("Initializing Spike DPI-C reference with '%s'...", hex_file), UVM_LOW)
      // Calls spike_init(hex_file) via DPI-C and synchronizes scoreboard state
      env.m_scoreboard.init_spike();
    end
  endfunction

  // ---------------------------------------------------------------------------
  // run_phase: wait for program completion (halt / max_insns / timeout)
  // ---------------------------------------------------------------------------
  virtual task run_phase(uvm_phase phase);
    phase.raise_objection(this, "base_test: running program");

    // Wait for reset release
    wait (env_cfg.rvfi_vif.resetn === 1'b1);
    `uvm_info("TEST", "Reset released - core execution started", UVM_LOW)

    fork
      begin : watch_execution
        fork
          // 1. Normal completion: core asserts rvfi_halt (e.g., on ebreak/ecall)
          begin
            @(env.m_rvfi_mon.halt_e);
            `uvm_info("TEST", $sformatf("Core halted cleanly after %0d instructions",
                                        env.m_rvfi_mon.n_retired), UVM_LOW)
          end

          // 2. Instruction count limit reached (useful for long riscv-dv streams)
          begin
            wait (env.m_rvfi_mon.n_retired >= max_insns);
            `uvm_info("TEST", $sformatf("Reached MAX_INSNS=%0d - ending test", max_insns), UVM_LOW)
          end

          // 3. Cycle watchdog timeout
          begin
            repeat (max_cycles) @(posedge env_cfg.rvfi_vif.clk);
            `uvm_error("TEST_TIMEOUT", $sformatf("Timeout after %0d clock cycles (%0d insns retired)",
                                                 max_cycles, env.m_rvfi_mon.n_retired))
          end
        join_any
        disable fork;
      end
    join

    // Drain a few cycles so any final RVFI packets finish processing
    repeat (drain_cycles) @(posedge env_cfg.rvfi_vif.clk);

    phase.drop_objection(this, "base_test: program complete");
  endtask

endclass : base_test

`endif // BASE_TEST_SV
