// Description:
// The vector half of ara_system: Ara or AraXL only. In multithreading, one instance is shared by all hosts.
// The invalidation filters live in the hosts (host_system); this module exports its AXI


module ara_vector_unit import axi_pkg::*; import ara_pkg::*; #(
    parameter int unsigned NrHosts      = 2,
    parameter int unsigned NrVecCores = 1,
    parameter int unsigned NrLanes      = 0,
    parameter int unsigned NrClusters   = 0,
    parameter fpu_support_e   FPUSupport   = FPUSupportHalfSingleDouble,
    parameter fpext_support_e FPExtSupport = FPExtSupportEnable,
    parameter fixpt_support_e FixPtSupport = FixedPointEnable,
    parameter config_pkg::cva6_cfg_t CVA6Cfg = cva6_config_pkg::cva6_cfg,
    parameter type exception_t        = logic,
    parameter type accelerator_req_t  = logic,
    parameter type accelerator_resp_t = logic,
    parameter type acc_mmu_req_t      = logic,
    parameter type acc_mmu_resp_t     = logic,
    parameter type cva6_to_acc_t      = logic,
    parameter type acc_to_cva6_t      = logic,
    parameter int unsigned AxiAddrWidth        = 64,
    parameter int unsigned AxiIdWidth          = 6,
    parameter int unsigned AxiWideDataWidth    = 64*NrLanes*NrClusters/2,
    parameter int unsigned ClusterAxiDataWidth = 64*NrLanes/2,
    parameter type ara_axi_ar_t    = logic,
    parameter type ara_axi_r_t     = logic,
    parameter type ara_axi_aw_t    = logic,
    parameter type ara_axi_w_t     = logic,
    parameter type ara_axi_b_t     = logic,
    parameter type ara_axi_req_t   = logic,
    parameter type ara_axi_resp_t  = logic,
    parameter type cluster_axi_ar_t   = logic,
    parameter type cluster_axi_r_t    = logic,
    parameter type cluster_axi_aw_t   = logic,
    parameter type cluster_axi_w_t    = logic,
    parameter type cluster_axi_b_t    = logic,
    parameter type cluster_axi_req_t  = logic,
    parameter type cluster_axi_resp_t = logic,
    localparam int unsigned HartIdW = (NrHosts > 1) ? $clog2(NrHosts) : 1
  ) (
    input  logic                  clk_i,
    input  logic                  rst_ni,
    input  logic                  scan_enable_i,
    input  logic                  scan_data_i,
    output logic                  scan_data_o,
    // Accelerator port, behind the arbiter. The issuing hart travels in acc_req_i.acc_req.hart.
    input  cva6_to_acc_t          acc_req_i,
    output acc_to_cva6_t          acc_resp_o,
    // Memory, with a thread tag per transaction
    output ara_axi_req_t          axi_req_o,
    input  ara_axi_resp_t         axi_resp_i,
    output logic [HartIdW-1:0]    axi_aw_hart_o,
    output logic [HartIdW-1:0]    axi_ar_hart_o
  );

  // Thread tag of each memory transaction. The address generator writes the hart of the vector
  // instruction that generated a burst into the AXI user field of its AR/AW, and the global
  // load/store path (shuffle stage, GLSU, align stage, cuts) forwards the AR/AW user field
  // untouched, so the tag is valid together with ar_valid/aw_valid at this boundary.
  // W follows AW in order, R/B are steered back by the demux of the multithreading system.
  // All transactions keep the same AXI ID, so that responses remain in order across harts.
  assign axi_aw_hart_o = HartIdW'(axi_req_o.aw.user);
  assign axi_ar_hart_o = HartIdW'(axi_req_o.ar.user);

  if (NrHosts > 1 && $bits(axi_req_o.ar.user) < HartIdW)
    $error("[ara_vector_unit] The AXI user field is too narrow to carry the hart tag.");

`ifndef USE_CLUSTER

  if (NrHosts > 1 && NrVecCores == 1)
    $error("[ara_vector_unit] Multithreading (NrHosts > 1) needs ara_cluster. Define USE_CLUSTER, or use NrHosts = 1 with plain Ara.");

  ara #(
    .NrLanes            (NrLanes            ),
    .NrHosts            (NrHosts            ),
    .FPUSupport         (FPUSupport         ),
    .FPExtSupport       (FPExtSupport       ),
    .FixPtSupport       (FixPtSupport       ),
    .CVA6Cfg            (CVA6Cfg            ),
    .exception_t        (exception_t        ),
    .accelerator_req_t  (accelerator_req_t  ),
    .accelerator_resp_t (accelerator_resp_t ),
    .cva6_to_acc_t      (cva6_to_acc_t      ),
    .acc_to_cva6_t      (acc_to_cva6_t      ),
    .AxiDataWidth       (AxiWideDataWidth   ),
    .AxiAddrWidth       (AxiAddrWidth       ),
    .axi_ar_t           (ara_axi_ar_t       ),
    .axi_r_t            (ara_axi_r_t        ),
    .axi_aw_t           (ara_axi_aw_t       ),
    .axi_w_t            (ara_axi_w_t        ),
    .axi_b_t            (ara_axi_b_t        ),
    .axi_req_t          (ara_axi_req_t      ),
    .axi_resp_t         (ara_axi_resp_t     )
  ) i_ara (
    .clk_i              (clk_i              ),
    .rst_ni             (rst_ni             ),
    .scan_enable_i      (scan_enable_i      ),
    .scan_data_i        (1'b0               ),
    .scan_data_o        (/* Unused */       ),
    .cluster_id_i       (id_cluster_t'(0)   ),
    .num_clusters_i     (num_cluster_t'(0)  ),
    .acc_req_i          (acc_req_i          ),
    .acc_resp_o         (acc_resp_o         ),
    .axi_req_o          (axi_req_o          ),
    .axi_resp_i         (axi_resp_i         )
  );

`else

  ara_cluster #(
    .NrLanes            (NrLanes             ),
    .NrClusters         (NrClusters          ),
    .NrHosts            (NrHosts             ),
    .FPUSupport         (FPUSupport          ),
    .FPExtSupport       (FPExtSupport        ),
    .FixPtSupport       (FixPtSupport        ),
    .CVA6Cfg            (CVA6Cfg             ),
    .exception_t        (exception_t         ),
    .accelerator_req_t  (accelerator_req_t   ),
    .accelerator_resp_t (accelerator_resp_t  ),
    .cva6_to_acc_t      (cva6_to_acc_t       ),
    .acc_to_cva6_t      (acc_to_cva6_t       ),
    .AxiDataWidth       (AxiWideDataWidth    ),
    .AxiAddrWidth       (AxiAddrWidth        ),
    .ClusterAxiDataWidth(ClusterAxiDataWidth ),
    .axi_ar_t           (ara_axi_ar_t        ),
    .axi_r_t            (ara_axi_r_t         ),
    .axi_aw_t           (ara_axi_aw_t        ),
    .axi_w_t            (ara_axi_w_t         ),
    .axi_b_t            (ara_axi_b_t         ),
    .axi_req_t          (ara_axi_req_t       ),
    .axi_resp_t         (ara_axi_resp_t      ),
    .cluster_axi_ar_t   (cluster_axi_ar_t    ),
    .cluster_axi_r_t    (cluster_axi_r_t     ),
    .cluster_axi_aw_t   (cluster_axi_aw_t    ),
    .cluster_axi_w_t    (cluster_axi_w_t     ),
    .cluster_axi_b_t    (cluster_axi_b_t     ),
    .cluster_axi_req_t  (cluster_axi_req_t   ),
    .cluster_axi_resp_t (cluster_axi_resp_t  )
  ) i_ara_cluster (
    .clk_i              (clk_i               ),
    .rst_ni             (rst_ni              ),
    .scan_enable_i      (scan_enable_i       ),
    .scan_data_i        (1'b0                ),
    .scan_data_o        (/* Unused */        ),
    .acc_req_i          (acc_req_i           ),
    .acc_resp_o         (acc_resp_o          ),
    .axi_req_o          (axi_req_o           ),
    .axi_resp_i         (axi_resp_i          )
  );

`endif

  assign scan_data_o = 1'b0;

endmodule : ara_vector_unit