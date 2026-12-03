// Description:
// Accelerator arbiter for multithreading: NrHosts scalar cores share one vector unit.
//
// Hosts to vector unit:
//   A request is granted round-robin. The winner stays locked until the vector unit accepts it
//   (req_ready), so a host never sees its request withdrawn. The index of the winner is written
//   into acc_req.hart: this is the thread tag that travels with the instruction through Ara.
//   The scalar store-pending flag of each host is forwarded in acc_req.store_pending_h (one bit
//   per hart), so that a hart's vector memory operations only wait for its own scalar stores.
//
// Vector unit to hosts (stateless):
//   - Instruction response (resp_valid, result, exception, trans_id): routed with acc_resp.hart,
//     which the dispatcher echoes from the request it is answering.
//   - Sideband (load/store complete, store pending, fflags): Ara exports one bit (or flag field)
//     per hart, so host h takes element h. Several harts can be served in the same cycle.
//   - MMU requests are routed with mmu_hart (Ara does not use the MMU interface today).

module mt_arbiter import ara_pkg::*; #(
  parameter int unsigned NrHosts       = 2,  // Number of hosts: a power of two, at least 2
  parameter type         cva6_to_acc_t = logic,
  parameter type         acc_to_cva6_t = logic
) (
  input  logic                       clk_i,
  input  logic                       rst_ni,
  // Interface with the hosts
  input  cva6_to_acc_t [NrHosts-1:0] host_req_i,
  output acc_to_cva6_t [NrHosts-1:0] host_resp_o,
  // Interface with the shared vector unit
  output cva6_to_acc_t               shared_req_o,
  input  acc_to_cva6_t               shared_resp_i
);

  //////////////////////////
  // Hosts to vector unit //
  //////////////////////////

  logic         [NrHosts-1:0] arb_req, arb_gnt;
  cva6_to_acc_t [NrHosts-1:0] arb_in;
  cva6_to_acc_t               arb_data;
  logic                       arb_valid;
  logic         [HartIdW-1:0] arb_idx;

  for (genvar h = 0; h < NrHosts; h++) begin : gen_req
    assign arb_req[h] = host_req_i[h].acc_req.req_valid;
  end

  // Only the instruction itself is arbitrated. Levels that can toggle while a request is held
  // are removed from the arbitrated payload and handled explicitly in p_req.
  always_comb begin : p_arb_in
    arb_in = host_req_i;
    for (int unsigned h = 0; h < NrHosts; h++) begin
      arb_in[h].acc_req.resp_ready      = 1'b0;
      arb_in[h].acc_req.store_pending   = 1'b0;
      arb_in[h].acc_req.store_pending_h = '0;
      arb_in[h].acc_req.acc_cons_en     = 1'b0;
      arb_in[h].acc_req.inval_ready     = 1'b0;
      arb_in[h].acc_mmu_en              = 1'b0;
      arb_in[h].acc_mmu_resp            = '0;
    end
  end

  rr_arb_tree #(
    .NumIn    (NrHosts),
    .DataType (cva6_to_acc_t),
    .AxiVldRdy(1'b1),
    .LockIn   (1'b1)  // The winner stays selected until its request is accepted
  ) i_rr_arb (
    .clk_i,
    .rst_ni,
    .flush_i(1'b0),
    .rr_i   ('0),
    .req_i  (arb_req),
    .gnt_o  (arb_gnt),
    .data_i (arb_in),
    .req_o  (arb_valid),
    .gnt_i  (shared_resp_i.acc_resp.req_ready),
    .data_o (arb_data),
    .idx_o  (arb_idx)
  );

  // Tags coming back from the vector unit
  logic [HartIdW-1:0] resp_hart, mmu_hart;
  assign resp_hart = HartIdW'(shared_resp_i.acc_resp.hart);  // Echo of the request tag
  assign mmu_hart  = HartIdW'(shared_resp_i.acc_mmu_req.mmu_hart);

  logic [NrHosts-1:0] resp_sel, mmu_sel;
  for (genvar h = 0; h < NrHosts; h++) begin : gen_sel
    assign resp_sel[h] = (resp_hart == HartIdW'(h));
    assign mmu_sel[h]  = (mmu_hart == HartIdW'(h));
  end

  always_comb begin : p_req
    shared_req_o                       = arb_data;
    shared_req_o.acc_req.req_valid     = arb_valid;
    // The tag that travels with the instruction
    shared_req_o.acc_req.hart          = arb_idx;
    // The dispatcher only answers if resp_ready is set, so it must be the ready of the host that
    // the response belongs to. This relies on the dispatcher echoing the hart unconditionally.
    shared_req_o.acc_req.resp_ready    = host_req_i[resp_hart].acc_req.resp_ready;
    // Invalidation is not handled here, but by the axi_inval_filter in each host_system.
    shared_req_o.acc_req.inval_ready   = 1'b0;
    // Scalar stores pending, one bit per host: the address generator holds a vector memory
    // operation only while the CVA6 of the same hart has stores pending. With the OR over all the
    // hosts, one hart's scalar stores stalled the other harts' vector loads, at different times in
    // each cluster, which let the clusters drift apart. The legacy bit stays the OR.
    shared_req_o.acc_req.store_pending   = 1'b0;
    shared_req_o.acc_req.store_pending_h = '0;
    shared_req_o.acc_req.acc_cons_en     = 1'b0;
    for (int unsigned h = 0; h < NrHosts; h++) begin
      shared_req_o.acc_req.store_pending      |= host_req_i[h].acc_req.store_pending;
      shared_req_o.acc_req.store_pending_h[h]  = host_req_i[h].acc_req.store_pending;
      shared_req_o.acc_req.acc_cons_en        |= host_req_i[h].acc_req.acc_cons_en;
    end
    // MMU: the host whose memory instruction is currently being translated.
    shared_req_o.acc_mmu_en            = host_req_i[mmu_hart].acc_mmu_en;
    shared_req_o.acc_mmu_resp          = host_req_i[mmu_hart].acc_mmu_resp;
  end

  //////////////////////////
  // Vector unit to hosts //
  //////////////////////////

  always_comb begin : p_resp
    for (int unsigned h = 0; h < NrHosts; h++) begin
      host_resp_o[h]                         = shared_resp_i;
      host_resp_o[h].acc_resp.req_ready      = arb_gnt[h];
      // Instruction response: routed with the tag
      host_resp_o[h].acc_resp.resp_valid     = shared_resp_i.acc_resp.resp_valid && resp_sel[h];
      if (!resp_sel[h]) begin
        host_resp_o[h].acc_resp.result    = '0;
        host_resp_o[h].acc_resp.exception = '0;
        host_resp_o[h].acc_resp.trans_id  = '0;
      end
      // Sideband: per-hart vectors, host h takes element h
      host_resp_o[h].acc_resp.load_complete  = shared_resp_i.acc_resp.load_complete_h[h];
      host_resp_o[h].acc_resp.store_complete = shared_resp_i.acc_resp.store_complete_h[h];
      host_resp_o[h].acc_resp.store_pending  = shared_resp_i.acc_resp.store_pending_h[h];
      host_resp_o[h].acc_resp.fflags_valid   = shared_resp_i.acc_resp.fflags_valid_h[h];
      host_resp_o[h].acc_resp.fflags         = shared_resp_i.acc_resp.fflags_h[h];
      // Each host_system drives its own invalidation interface
      host_resp_o[h].acc_resp.inval_valid    = 1'b0;
      if (!mmu_sel[h]) host_resp_o[h].acc_mmu_req = '0;
    end
  end

  ////////////////
  // Assertions //
  ////////////////

  // HartIdW comes from ara_pkg (NR_HOSTS define): it must match NrHosts
  if (NrHosts < 2 || NrHosts != 2 ** HartIdW) begin : gen_nr_hosts_error
    $error("[mt_arbiter] NrHosts must be a power of two, at least 2, and equal to NR_HOSTS.");
  end

endmodule : mt_arbiter
