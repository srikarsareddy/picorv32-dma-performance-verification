// =============================================================================
// picorv32_env.sv
//   Environment:
//     * m_mem_agent  : Reactive native memory slave agent (instruction + data)
//     * m_irq_agent  : Interrupt agent driving/monitoring irq[31:0] & eoi[31:0]
//     * m_rvfi_mon   : Passive RVFI retirement monitor
//     * m_scoreboard : Lockstep Spike DPI-C scoreboard
//     * m_cov        : Functional coverage subscriber (opcode x operand crosses,
//                      RAW pipeline hazards, memory strobes, bus backpressure)
// =============================================================================
`ifndef PICORV32_ENV_SV
`define PICORV32_ENV_SV

class picorv32_env extends uvm_env;

  `uvm_component_utils(picorv32_env)

  picorv32_env_cfg                    cfg;
  mem_agent                           m_mem_agent;
  irq_agent                           m_irq_agent;
  rvfi_monitor                        m_rvfi_mon;
  picorv32_scoreboard                 m_scoreboard;
  picorv32_irq_checker                m_irq_checker;
  rvfi_cov_subscriber                 m_cov;

  uvm_analysis_port #(rvfi_seq_item)  rvfi_ap;
  uvm_analysis_port #(mem_seq_item)   mem_ap;
  uvm_analysis_port #(irq_seq_item)   irq_ap;

  function new(string name, uvm_component parent);
    super.new(name, parent);
  endfunction

  // ---------------------------------------------------------------------------
  function void build_phase(uvm_phase phase);
    super.build_phase(phase);

    // ---- configuration -------------------------------------------------------
    if (!uvm_config_db#(picorv32_env_cfg)::get(this, "", "env_cfg", cfg)) begin
      `uvm_info("ENV", "no picorv32_env_cfg in config_db - using defaults", UVM_MEDIUM)
      cfg = picorv32_env_cfg::type_id::create("env_cfg");
    end

    cfg.apply_plusargs();

    if (cfg.mem_cfg.vif == null &&
        !uvm_config_db#(virtual picorv32_mem_if)::get(this, "", "mem_vif", cfg.mem_cfg.vif))
      `uvm_fatal("NOVIF", "picorv32_env: virtual picorv32_mem_if not found")

    if (cfg.irq_cfg.vif == null &&
        !uvm_config_db#(virtual picorv32_irq_if)::get(this, "", "irq_vif", cfg.irq_cfg.vif))
      `uvm_fatal("NOVIF", "picorv32_env: virtual picorv32_irq_if not found")

    if (cfg.rvfi_vif == null &&
        !uvm_config_db#(virtual picorv32_rvfi_if)::get(this, "", "rvfi_vif", cfg.rvfi_vif))
      `uvm_fatal("NOVIF", "picorv32_env: virtual picorv32_rvfi_if not found")

    void'(uvm_config_db#(bit [31:0])::get(this, "", "progaddr_reset", cfg.progaddr_reset));
    void'(uvm_config_db#(bit)::get(this, "", "irq_mode", cfg.irq_mode));

    // Create the shared memory here so the test can preload it right after
    // env build (before run_phase), independent of agent build order.
    if (cfg.mem_cfg.mem == null)
      cfg.mem_cfg.mem = mem_model::type_id::create("mem");

    uvm_config_db#(mem_agent_cfg)   ::set(this, "m_mem_agent",   "cfg",     cfg.mem_cfg);
    uvm_config_db#(irq_agent_cfg)   ::set(this, "m_irq_agent",   "cfg",     cfg.irq_cfg);
    uvm_config_db#(picorv32_env_cfg)::set(this, "m_scoreboard",  "env_cfg", cfg);
    uvm_config_db#(picorv32_env_cfg)::set(this, "m_irq_checker", "env_cfg", cfg);

    // ---- components ----------------------------------------------------------
    m_mem_agent      = mem_agent           ::type_id::create("m_mem_agent",   this);
    m_irq_agent      = irq_agent           ::type_id::create("m_irq_agent",   this);
    m_rvfi_mon       = rvfi_monitor        ::type_id::create("m_rvfi_mon",    this);
    m_scoreboard     = picorv32_scoreboard ::type_id::create("m_scoreboard",  this);
    m_irq_checker    = picorv32_irq_checker::type_id::create("m_irq_checker", this);
    m_rvfi_mon.vif   = cfg.rvfi_vif;
    m_scoreboard.cfg = cfg;
    m_irq_checker.cfg = cfg;

    if (cfg.cov_enable)
      m_cov = rvfi_cov_subscriber::type_id::create("m_cov", this);

    rvfi_ap = new("rvfi_ap", this);
    mem_ap  = new("mem_ap",  this);
    irq_ap  = new("irq_ap",  this);
  endfunction

  // ---------------------------------------------------------------------------
  function void connect_phase(uvm_phase phase);
    super.connect_phase(phase);
    m_rvfi_mon.ap.connect(rvfi_ap);
    m_rvfi_mon.ap.connect(m_scoreboard.rvfi_imp);
    m_rvfi_mon.ap.connect(m_irq_checker.rvfi_imp);
    m_mem_agent.ap.connect(mem_ap);
    m_irq_agent.ap.connect(irq_ap);
    m_irq_agent.ap.connect(m_irq_checker.irq_imp);

    if (m_cov != null) begin
      m_rvfi_mon.ap.connect(m_cov.analysis_export);
      m_mem_agent.ap.connect(m_cov.mem_imp);
      m_irq_agent.ap.connect(m_cov.irq_imp);
    end
  endfunction

  // Backdoor access for tests / hex loader.
  function mem_model get_mem();
    return cfg.get_mem();
  endfunction

endclass : picorv32_env

`endif // PICORV32_ENV_SV
