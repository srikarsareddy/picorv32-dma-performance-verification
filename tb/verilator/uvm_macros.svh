// =============================================================================
// uvm_macros.svh (Verilator 5.032 UVM-1.2 Compatibility Layer)
//   Used ONLY when compiling with SIM=verilator (`define VERILATOR).
//   Commercial simulators (QuestaSim, Synopsys VCS) use vendor UVM 1.2.
// =============================================================================
`ifndef UVM_MACROS_VERILATOR_SVH
`define UVM_MACROS_VERILATOR_SVH

`define uvm_object_utils(T) \
  typedef uvm_object_registry #(T, `"T`") type_id; \
  virtual function string get_type_name(); return `"T`"; endfunction

`define uvm_component_utils(T) \
  typedef uvm_component_registry #(T, `"T`") type_id; \
  virtual function string get_type_name(); return `"T`"; endfunction

`define uvm_info(ID, MSG, VERBOSITY) \
  begin \
    if (uvm_pkg::uvm_get_verbosity() >= (VERBOSITY)) \
      $display("UVM_INFO @ %0t: %s [%s] %s", $time, uvm_pkg::uvm_scope_str(), ID, MSG); \
  end

`define uvm_warning(ID, MSG) \
  begin \
    uvm_pkg::uvm_inc_warning(ID); \
    $display("UVM_WARNING @ %0t: %s [%s] %s", $time, uvm_pkg::uvm_scope_str(), ID, MSG); \
  end

`define uvm_error(ID, MSG) \
  begin \
    uvm_pkg::uvm_inc_error(ID); \
    $display("UVM_ERROR @ %0t: %s [%s] %s", $time, uvm_pkg::uvm_scope_str(), ID, MSG); \
  end

`define uvm_fatal(ID, MSG) \
  begin \
    uvm_pkg::uvm_inc_fatal(ID); \
    $display("UVM_FATAL @ %0t: %s [%s] %s", $time, uvm_pkg::uvm_scope_str(), ID, MSG); \
    uvm_pkg::uvm_report_summary(); \
    $fatal(1, MSG); \
  end

`define uvm_analysis_imp_decl(SFX) \
  class uvm_analysis_imp``SFX #(type T = int, type IMP = int) extends uvm_tlm_if_base #(T); \
    IMP m_imp; \
    function new(string name = "imp", IMP imp = null); \
      m_imp = imp; \
    endfunction \
    virtual function void write(T t); \
      if (m_imp != null) m_imp.write``SFX(t); \
    endfunction \
  endclass

`endif // UVM_MACROS_VERILATOR_SVH
