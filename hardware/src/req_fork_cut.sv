// Copyright 2024-2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Author: Navaneeth Kunhi Purayil <nkunhi@iis.ee.ethz.ch>
//
// Description:
// Module to fork and cut the request interface.
// Helps pipeline the request interface from CVA6 to ARA Clusters

module req_fork_cut import ara_pkg::*; import rvv_pkg::*; #(
  parameter int unsigned NrCuts             = 1, 

  parameter type         cva6_to_acc_t      = logic,
  parameter type         acc_to_cva6_t      = logic
) (
  input logic clk_i, 
  input logic rst_ni,

  input cva6_to_acc_t   req_i,
  output acc_to_cva6_t resp_o,

  output cva6_to_acc_t [1:0] req_o,
  input acc_to_cva6_t [1:0] resp_i
);

  logic acc_req_valid_i, acc_req_ready_o;
  logic [1:0] acc_req_valid_o, acc_req_ready_i;

  cva6_to_acc_t  [1:0] req_cut_i, req_cut_o;
  acc_to_cva6_t [1:0] resp_cut_i, resp_cut_o;
  
  // From CVA6
  assign acc_req_valid_i = req_i.acc_req.req_valid;
  for (genvar i=0; i<2; i++) begin
    assign acc_req_ready_i[i] = resp_cut_o[i].acc_resp.req_ready;
  end

  stream_fork #(
    .N_OUP(2)
  ) i_request_fork (
    .clk_i  (clk_i            ),
    .rst_ni (rst_ni           ),
    
    // To CVA6
    .valid_i(acc_req_valid_i  ),
    .ready_o(acc_req_ready_o  ),
    
    // To Clusters
    .valid_o(acc_req_valid_o    ),
    .ready_i(acc_req_ready_i    )
  );

  for (genvar i=0; i<2; i++) begin
    if (NrCuts > 0) begin
      // Cut after a fork
      cva6_cut # (
        .NrCuts            (NrCuts               ), 
        .cva6_to_acc_t     (cva6_to_acc_t        ),
        .acc_to_cva6_t     (acc_to_cva6_t        )
      ) i_cva6_macro_cut (
        .clk_i       (clk_i            ), 
        .rst_ni      (rst_ni           ), 

        .acc_req_i   (req_cut_i[i]     ),
        .acc_resp_o  (resp_cut_o[i]    ),

        .acc_req_o   (req_cut_o[i]     ),
        .acc_resp_i  (resp_cut_i[i]    )
      );
    end else begin 
      assign req_cut_o[i] = req_cut_i[i];
      assign resp_cut_o[i] = resp_cut_i[i];
    end

    assign req_o[i] = req_cut_o[i];
    assign resp_cut_i[i] = resp_i[i];
  end

  always_comb begin
    for (int i=0; i<2; i++) begin
      req_cut_i[i] = req_i;
      req_cut_i[i].acc_req.req_valid = acc_req_valid_o[i];
    end

    // The instruction response and the load/store completions come from the first branch only
    // (every cluster decodes the same instruction stream, and CVA6 counts each completion once).
    resp_o = resp_cut_o[0];
    resp_o.acc_resp.req_ready = acc_req_ready_o;

    // FP exception flags and pending stores are produced by every cluster: merge both branches.
    resp_o.acc_resp.fflags          = '0;
    resp_o.acc_resp.fflags_valid    = 1'b0;
    resp_o.acc_resp.fflags_h        = '0;
    resp_o.acc_resp.store_pending   = 1'b0;
    resp_o.acc_resp.store_pending_h = '0;
    for (int unsigned i = 0; i < 2; i++) begin
      if (resp_cut_o[i].acc_resp.fflags_valid) begin
        resp_o.acc_resp.fflags |= resp_cut_o[i].acc_resp.fflags;
      end
      resp_o.acc_resp.fflags_valid |= resp_cut_o[i].acc_resp.fflags_valid;
      for (int unsigned h = 0; h < $bits(resp_o.acc_resp.fflags_valid_h); h++) begin
        if (resp_cut_o[i].acc_resp.fflags_valid_h[h]) begin
          resp_o.acc_resp.fflags_h[h] |= resp_cut_o[i].acc_resp.fflags_h[h];
        end
      end
      resp_o.acc_resp.store_pending   |= resp_cut_o[i].acc_resp.store_pending;
      resp_o.acc_resp.store_pending_h |= resp_cut_o[i].acc_resp.store_pending_h;
    end
    resp_o.acc_resp.fflags_valid_h = resp_cut_o[0].acc_resp.fflags_valid_h |
                                     resp_cut_o[1].acc_resp.fflags_valid_h;
  end

endmodule 
