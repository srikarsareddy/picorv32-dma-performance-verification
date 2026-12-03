// =============================================================================
// uvm_pkg_verilator.sv (Verilator 5.032 UVM-1.2 Compatibility Layer)
//   Provides the UVM 1.2 subset used by this repository so full regressions,
//   coverage collection, and mutation testing execute natively on Verilator.
// =============================================================================
`ifndef UVM_PKG_VERILATOR_SV
`define UVM_PKG_VERILATOR_SV

package uvm_pkg;

  typedef enum {
    UVM_PASSIVE = 0,
    UVM_ACTIVE  = 1
  } uvm_active_passive_enum;

  typedef enum int {
    UVM_NONE   = 0,
    UVM_LOW    = 100,
    UVM_MEDIUM = 200,
    UVM_HIGH   = 300,
    UVM_FULL   = 400,
    UVM_DEBUG  = 500
  } uvm_verbosity;

  typedef enum {
    UVM_DEFAULT_RADIX = 0,
    UVM_BIN           = 'h1000000,
    UVM_DEC           = 'h2000000,
    UVM_UNSIGNED      = 'h3000000,
    UVM_UNFORMAT2     = 'h4000000,
    UVM_UNFORMAT4     = 'h5000000,
    UVM_OCT           = 'h6000000,
    UVM_HEX           = 'h7000000
  } uvm_radix_enum;

  // ---------------------------------------------------------------------------
  // Global report counters & verbosity
  // ---------------------------------------------------------------------------
  int unsigned uvm_info_count    = 0;
  int unsigned uvm_warning_count = 0;
  int unsigned uvm_error_count   = 0;
  int unsigned uvm_fatal_count   = 0;
  int unsigned uvm_id_counts [string];
  int          uvm_global_verbosity = UVM_LOW;
  bit          uvm_verbosity_parsed = 0;

  function int uvm_get_verbosity();
    string v;
    if (!uvm_verbosity_parsed) begin
      uvm_verbosity_parsed = 1;
      if ($value$plusargs("UVM_VERBOSITY=%s", v)) begin
        case (v)
          "UVM_NONE":   uvm_global_verbosity = UVM_NONE;
          "UVM_LOW":    uvm_global_verbosity = UVM_LOW;
          "UVM_MEDIUM": uvm_global_verbosity = UVM_MEDIUM;
          "UVM_HIGH":   uvm_global_verbosity = UVM_HIGH;
          "UVM_FULL":   uvm_global_verbosity = UVM_FULL;
          "UVM_DEBUG":  uvm_global_verbosity = UVM_DEBUG;
          default:      uvm_global_verbosity = UVM_LOW;
        endcase
      end
    end
    return uvm_global_verbosity;
  endfunction

  function string uvm_scope_str();
    return "uvm_test_top";
  endfunction

  function void uvm_inc_warning(string id);
    uvm_warning_count++;
    uvm_id_counts[id] = uvm_id_counts.exists(id) ? (uvm_id_counts[id] + 1) : 1;
  endfunction

  function void uvm_inc_error(string id);
    uvm_error_count++;
    uvm_id_counts[id] = uvm_id_counts.exists(id) ? (uvm_id_counts[id] + 1) : 1;
  endfunction

  function void uvm_inc_fatal(string id);
    uvm_fatal_count++;
    uvm_id_counts[id] = uvm_id_counts.exists(id) ? (uvm_id_counts[id] + 1) : 1;
  endfunction

  function void uvm_report_summary();
    $display("--- UVM Report Summary ---");
    $display("UVM_WARNING : %4d", uvm_warning_count);
    $display("UVM_ERROR   : %4d", uvm_error_count);
    $display("UVM_FATAL   : %4d", uvm_fatal_count);
  endfunction

  // ---------------------------------------------------------------------------
  // Printer / Comparer
  // ---------------------------------------------------------------------------
  class uvm_printer;
    virtual function void print_field(string name, logic [63:0] value, int size, uvm_radix_enum radix = UVM_HEX);
      case (radix)
        UVM_DEC: $display("  %-18s : %0d", name, value);
        UVM_BIN: $display("  %-18s : %0b", name, value);
        default: $display("  %-18s : 0x%0h", name, value);
      endcase
    endfunction
  endclass

  class uvm_comparer;
    int unsigned result = 0;
    virtual function bit compare_field(string name, logic [63:0] lhs, logic [63:0] rhs, int size);
      logic [63:0] mask;
      mask = (size >= 64) ? ~64'h0 : ((64'h1 << size) - 64'h1);
      if ((lhs & mask) !== (rhs & mask)) begin
        result++;
        return 0;
      end
      return 1;
    endfunction
  endclass

  // ---------------------------------------------------------------------------
  // Base uvm_object / uvm_transaction / uvm_sequence_item
  // ---------------------------------------------------------------------------
  class uvm_object;
    string m_name;
    function new(string name = "");
      m_name = name;
    endfunction
    virtual function string get_name(); return m_name; endfunction
    virtual function string get_type_name(); return "uvm_object"; endfunction
    virtual function string convert2string(); return m_name; endfunction
    virtual function void do_copy(uvm_object rhs); endfunction
    virtual function bit do_compare(uvm_object rhs, uvm_comparer comparer); return 1; endfunction
    virtual function void do_print(uvm_printer printer); endfunction
    function void copy(uvm_object rhs); do_copy(rhs); endfunction
    function bit compare(uvm_object rhs, uvm_comparer comparer = null);
      uvm_comparer c;
      c = comparer;
      if (c == null) c = new();
      return do_compare(rhs, c);
    endfunction
    function void print(uvm_printer printer = null);
      uvm_printer p;
      p = printer;
      if (p == null) p = new();
      do_print(p);
    endfunction
  endclass

  class uvm_transaction extends uvm_object;
    function new(string name = "");
      super.new(name);
    endfunction
  endclass

  class uvm_sequence_item extends uvm_transaction;
    function new(string name = "uvm_sequence_item");
      super.new(name);
    endfunction
  endclass

  // ---------------------------------------------------------------------------
  // Phase & Objection
  // ---------------------------------------------------------------------------
  class uvm_phase extends uvm_object;
    int m_objections = 0;
    event obj_drop_e;
    function new(string name = "phase");
      super.new(name);
    endfunction
    function void raise_objection(uvm_object obj = null, string description = "", int count = 1);
      m_objections += count;
    endfunction
    function void drop_objection(uvm_object obj = null, string description = "", int count = 1);
      if (m_objections >= count) m_objections -= count;
      else m_objections = 0;
      if (m_objections == 0) -> obj_drop_e;
    endfunction
    task wait_for_dropped();
      while (m_objections > 0) @(obj_drop_e);
    endtask
  endclass

  // ---------------------------------------------------------------------------
  // Component hierarchy & Factory
  // ---------------------------------------------------------------------------
  typedef class uvm_component;

  class uvm_object_wrapper;
    virtual function uvm_object create_object(string name = ""); return null; endfunction
    virtual function uvm_component create_component(string name, uvm_component parent); return null; endfunction
  endclass

  class uvm_factory;
    static uvm_object_wrapper m_comp_types [string];
    static function void register_comp(string name, uvm_object_wrapper w);
      m_comp_types[name] = w;
    endfunction
  endclass

  class uvm_component extends uvm_object;
    uvm_component m_parent;
    uvm_component m_children [$];

    function new(string name, uvm_component parent);
      super.new(name);
      m_parent = parent;
      if (parent != null) parent.m_children.push_back(this);
    endfunction

    virtual function string get_full_name();
      if (m_parent == null) return m_name;
      return {m_parent.get_full_name(), ".", m_name};
    endfunction

    virtual function void build_phase(uvm_phase phase); endfunction
    virtual function void connect_phase(uvm_phase phase); endfunction
    virtual function void end_of_elaboration_phase(uvm_phase phase); endfunction
    virtual function void start_of_simulation_phase(uvm_phase phase); endfunction
    virtual task run_phase(uvm_phase phase); endtask
    virtual function void extract_phase(uvm_phase phase); endfunction
    virtual function void check_phase(uvm_phase phase); endfunction
    virtual function void report_phase(uvm_phase phase); endfunction
    virtual function void final_phase(uvm_phase phase); endfunction
  endclass

  class uvm_object_registry #(type T = uvm_object, string Tname = "") extends uvm_object_wrapper;
    static function T create(string name = "", uvm_component contxt = null);
      T obj = new(name);
      return obj;
    endfunction
  endclass

  class uvm_component_registry #(type T = uvm_component, string Tname = "") extends uvm_object_wrapper;
    static uvm_component_registry #(T, Tname) m_me = get();
    static function uvm_component_registry #(T, Tname) get();
      if (m_me == null) begin
        m_me = new();
        if (Tname != "") uvm_factory::register_comp(Tname, m_me);
      end
      return m_me;
    endfunction
    virtual function uvm_component create_component(string name, uvm_component parent);
      T obj = new(name, parent);
      return obj;
    endfunction
    static function T create(string name, uvm_component parent);
      T obj = new(name, parent);
      return obj;
    endfunction
  endclass

  // ---------------------------------------------------------------------------
  // Config DB (supports simple wildcards like "uvm_test_top*" and "*")
  // ---------------------------------------------------------------------------
  class uvm_config_db #(type T = int);
    static T m_db [string];

    static function string make_scope(uvm_component cntxt, string inst_name);
      string base;
      base = (cntxt == null) ? "" : cntxt.get_full_name();
      if (base == "") return inst_name;
      if (inst_name == "") return base;
      return {base, ".", inst_name};
    endfunction

    static function bit glob_match(string pat, string txt);
      if (pat == "*" || pat == txt) return 1;
      if (pat.len() >= 2 && pat.substr(pat.len()-2, pat.len()-1) == ".*") begin
        string root = (pat.len() == 2) ? "" : pat.substr(0, pat.len()-3);
        if (txt == root) return 1;
      end
      if (pat.len() > 0 && pat[pat.len()-1] == "*") begin
        string pfx = pat.substr(0, pat.len()-2);
        if (txt.len() >= pfx.len() && txt.substr(0, pfx.len()-1) == pfx) return 1;
      end
      return 0;
    endfunction

    static function void set(uvm_component cntxt, string inst_name, string field_name, T value);
      string sc = make_scope(cntxt, inst_name);
      m_db[{sc, "|", field_name}] = value;
    endfunction

    static function bit get(uvm_component cntxt, string inst_name, string field_name, inout T value);
      string target = make_scope(cntxt, inst_name);
      string exact  = {target, "|", field_name};
      if (m_db.exists(exact)) begin
        value = m_db[exact];
        return 1;
      end
      foreach (m_db[k]) begin
        int sep = -1;
        for (int i = 0; i < k.len(); i++) if (k[i] == "|") begin sep = i; break; end
        if (sep >= 0) begin
          string pat = (sep == 0) ? "" : k.substr(0, sep-1);
          string fld = k.substr(sep+1, k.len()-1);
          if (fld == field_name && glob_match(pat, target)) begin
            value = m_db[k];
            return 1;
          end
        end
      end
      return 0;
    endfunction
  endclass

  // ---------------------------------------------------------------------------
  // TLM Analysis Ports / Imps
  // ---------------------------------------------------------------------------
  virtual class uvm_tlm_if_base #(type T = int);
    pure virtual function void write(T t);
  endclass

  class uvm_analysis_port #(type T = int) extends uvm_tlm_if_base #(T);
    uvm_tlm_if_base #(T) m_subs [$];
    string m_name;
    function new(string name = "ap", uvm_component parent = null);
      m_name = name;
    endfunction
    function void connect(uvm_tlm_if_base #(T) imp);
      if (imp != null) m_subs.push_back(imp);
    endfunction
    virtual function void write(T t);
      foreach (m_subs[i]) m_subs[i].write(t);
    endfunction
  endclass

  class uvm_analysis_imp #(type T = int, type IMP = int) extends uvm_tlm_if_base #(T);
    IMP m_imp;
    string m_name;
    function new(string name = "imp", IMP imp = null);
      m_name = name;
      m_imp  = imp;
    endfunction
    virtual function void write(T t);
      if (m_imp != null) m_imp.write(t);
    endfunction
  endclass

  // ---------------------------------------------------------------------------
  // Sequencer / Driver / Sequence
  // ---------------------------------------------------------------------------
  class uvm_seq_item_pull_port #(type REQ = uvm_sequence_item);
    REQ m_q [$];
    bit m_done_flag = 0;
    event req_e, done_e;
    function void connect(uvm_seq_item_pull_port #(REQ) exp);
      // Handled via shared reference in uvm_sequencer
    endfunction
  endclass

  class uvm_sequencer #(type REQ = uvm_sequence_item) extends uvm_component;
    typedef uvm_component_registry #(uvm_sequencer #(REQ), "uvm_sequencer") type_id;
    REQ   m_req_q [$];
    event req_e;
    event item_done_e;
    uvm_sequencer #(REQ) seq_item_export;

    function new(string name, uvm_component parent);
      super.new(name, parent);
      seq_item_export = this;
    endfunction

    task put_item(REQ item);
      m_req_q.push_back(item);
      -> req_e;
      @(item_done_e);
    endtask

    task get_next_item(output REQ item);
      while (m_req_q.size() == 0) @(req_e);
      item = m_req_q.pop_front();
    endtask

    function void item_done();
      -> item_done_e;
    endfunction
  endclass

  class uvm_driver_port #(type REQ = uvm_sequence_item);
    uvm_sequencer #(REQ) m_seqr;
    function void connect(uvm_sequencer #(REQ) seqr);
      m_seqr = seqr;
    endfunction
    task get_next_item(output REQ item);
      m_seqr.get_next_item(item);
    endtask
    function void item_done();
      m_seqr.item_done();
    endfunction
  endclass

  class uvm_driver #(type REQ = uvm_sequence_item) extends uvm_component;
    uvm_driver_port #(REQ) seq_item_port;
    function new(string name, uvm_component parent);
      super.new(name, parent);
      seq_item_port = new();
    endfunction
  endclass

  class uvm_sequence #(type REQ = uvm_sequence_item) extends uvm_object;
    uvm_sequencer #(REQ) m_sequencer;
    function new(string name = "uvm_sequence");
      super.new(name);
    endfunction
    virtual task body(); endtask
    virtual task start(uvm_sequencer #(REQ) seqr);
      m_sequencer = seqr;
      body();
    endtask
    task start_item(REQ item);
    endtask
    task finish_item(REQ item);
      if (m_sequencer != null) m_sequencer.put_item(item);
    endtask
  endclass

  // ---------------------------------------------------------------------------
  // Standard Component Base Classes
  // ---------------------------------------------------------------------------
  class uvm_monitor extends uvm_component;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
  endclass

  class uvm_scoreboard extends uvm_component;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
  endclass

  class uvm_agent extends uvm_component;
    uvm_active_passive_enum is_active = UVM_ACTIVE;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
    function uvm_active_passive_enum get_is_active(); return is_active; endfunction
  endclass

  class uvm_env extends uvm_component;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
  endclass

  class uvm_test extends uvm_component;
    function new(string name, uvm_component parent); super.new(name, parent); endfunction
  endclass

  virtual class uvm_subscriber #(type T = int) extends uvm_component;
    uvm_analysis_imp #(T, uvm_subscriber #(T)) analysis_export;
    function new(string name, uvm_component parent);
      super.new(name, parent);
      analysis_export = new("analysis_export", this);
    endfunction
    pure virtual function void write(T t);
  endclass

  // ---------------------------------------------------------------------------
  // UVM Root & Phase Runner
  // ---------------------------------------------------------------------------
  class uvm_root;
    static uvm_root m_inst;
    time m_timeout = 100ms;

    static function uvm_root get();
      if (m_inst == null) m_inst = new();
      return m_inst;
    endfunction

    function void set_timeout(time timeout, bit overridable = 1);
      string s;
      m_timeout = timeout;
      if (overridable && $value$plusargs("UVM_TIMEOUT=%s", s)) begin
        longint unsigned val;
        if ($sscanf(s, "%d", val) == 1) m_timeout = time'(val) * 1000;
      end
    endfunction

    function void collect_all(uvm_component c, ref uvm_component q[$]);
      q.push_back(c);
      foreach (c.m_children[i]) collect_all(c.m_children[i], q);
    endfunction

    task run_build_topdown(uvm_component c, uvm_phase p);
      c.build_phase(p);
      foreach (c.m_children[i]) run_build_topdown(c.m_children[i], p);
    endtask

    task run_bottomup_connect(uvm_component c, uvm_phase p);
      foreach (c.m_children[i]) run_bottomup_connect(c.m_children[i], p);
      c.connect_phase(p);
    endtask

    task run_bottomup_eoe(uvm_component c, uvm_phase p);
      foreach (c.m_children[i]) run_bottomup_eoe(c.m_children[i], p);
      c.end_of_elaboration_phase(p);
    endtask

    task run_bottomup_sos(uvm_component c, uvm_phase p);
      foreach (c.m_children[i]) run_bottomup_sos(c.m_children[i], p);
      c.start_of_simulation_phase(p);
    endtask

    task run_test_root(string default_name = "");
      string testname = default_name;
      uvm_component top_test;
      uvm_component all_comps [$];
      uvm_phase ph = new("uvm_phase");

      void'($value$plusargs("UVM_TESTNAME=%s", testname));
      if (testname == "" || !uvm_factory::m_comp_types.exists(testname)) begin
        $display("UVM_FATAL @ 0: [RNTST] Test '%s' not found in factory", testname);
        $fatal(1, "UVM test not found");
      end
      $display("UVM_INFO @ 0: reporter [RNTST] Running test %s...", testname);

      top_test = uvm_factory::m_comp_types[testname].create_component("uvm_test_top", null);

      run_build_topdown(top_test, ph);
      run_bottomup_connect(top_test, ph);
      run_bottomup_eoe(top_test, ph);
      run_bottomup_sos(top_test, ph);

      collect_all(top_test, all_comps);
      foreach (all_comps[i]) begin
        automatic uvm_component comp = all_comps[i];
        fork
          comp.run_phase(ph);
        join_none
      end

      fork
        begin : timeout_guard
          fork
            begin
              #1;
              ph.wait_for_dropped();
            end
            begin
              #(m_timeout);
              uvm_inc_fatal("PH_TIMEOUT");
              $display("UVM_FATAL @ %0t: [PH_TIMEOUT] Global UVM timeout (%0t)", $time, m_timeout);
            end
          join_any
          disable fork;
        end
      join

      foreach (all_comps[i]) all_comps[i].extract_phase(ph);
      foreach (all_comps[i]) all_comps[i].check_phase(ph);
      foreach (all_comps[i]) all_comps[i].report_phase(ph);
      foreach (all_comps[i]) all_comps[i].final_phase(ph);

      uvm_report_summary();
      $finish;
    endtask
  endclass

  task run_test(string test_name = "");
    uvm_root::get().run_test_root(test_name);
  endtask

endpackage : uvm_pkg

`endif // UVM_PKG_VERILATOR_SV
