// Copyright 2024-2025 ETH Zurich and University of Bologna.
// Solderpad Hardware License, Version 0.51, see LICENSE for details.
// SPDX-License-Identifier: SHL-0.51
//
// Author: Navaneeth Kunhi Purayil <nkunhi@iis.ee.ethz.ch>
//
// Description:
// Module to cut the request interface from CVA6

module cva6_cut import ara_pkg::*; import rvv_pkg::*; #(
  parameter int unsigned NrCuts = 1, 

  parameter type         cva6_to_acc_t      = logic,
  parameter type         acc_to_cva6_t      = logic
) (
    // Clock and Reset
    input  logic              clk_i,
    input  logic              rst_ni,

    // Interface with Ariane
    input  cva6_to_acc_t  acc_req_i,
    output acc_to_cva6_t acc_resp_o,

    // Interface with ARA
    output  cva6_to_acc_t  acc_req_o,
    input acc_to_cva6_t acc_resp_i
);
    `include "common_cells/registers.svh"

    typedef struct packed {
        cva6_to_acc_t  acc_req;
        acc_to_cva6_t acc_resp;

        //// Request signals
        logic                                 req_valid;
        logic                                 resp_ready;
        logic                                 acc_cons_en;
        logic                                 store_pending_req;
        // Scalar store-pending flag per hart: a level, registered every cycle like the one above
        logic [(1 << HartIdW)-1:0]            store_pending_h_req;
        logic                                 inval_ready;
        //// Response signals
        logic                                 req_ready;
        logic                                 resp_valid;
        // Metadata (load/store complete, store pending, fflags and their per-hart vectors).
        // These are level/pulse signals that bypass the response handshake: they are registered
        // every cycle, together, so that the per-hart vectors stay aligned with the legacy bits.
        acc_to_cva6_t                         sideband;
        // Invalidation interface
        logic                                 inval_valid;
        logic [63:0]                          inval_addr;
    } cva6_cut_t;

    // Overwrite the sideband fields of `base` with the ones of `sideband`
    function automatic acc_to_cva6_t with_sideband(acc_to_cva6_t base, acc_to_cva6_t sideband);
        acc_to_cva6_t result;
        result                           = base;
        result.acc_resp.load_complete    = sideband.acc_resp.load_complete;
        result.acc_resp.store_complete   = sideband.acc_resp.store_complete;
        result.acc_resp.store_pending    = sideband.acc_resp.store_pending;
        result.acc_resp.fflags_valid     = sideband.acc_resp.fflags_valid;
        result.acc_resp.fflags           = sideband.acc_resp.fflags;
        result.acc_resp.load_complete_h  = sideband.acc_resp.load_complete_h;
        result.acc_resp.store_complete_h = sideband.acc_resp.store_complete_h;
        result.acc_resp.store_pending_h  = sideband.acc_resp.store_pending_h;
        result.acc_resp.fflags_valid_h   = sideband.acc_resp.fflags_valid_h;
        result.acc_resp.fflags_h         = sideband.acc_resp.fflags_h;
        return result;
    endfunction : with_sideband

    cva6_cut_t cva6_cuts [NrCuts:0];

    for (genvar cut=0; cut < NrCuts; cut++) begin
        // Cut Request interface
        spill_register #(
            .T(cva6_to_acc_t)
        ) i_cva6_req_cut (
            .clk_i  (clk_i                         ),
            .rst_ni (rst_ni                        ),

            .valid_i(cva6_cuts[cut].req_valid      ),
            .ready_o(cva6_cuts[cut].req_ready      ),
            .data_i (cva6_cuts[cut].acc_req        ),

            .valid_o(cva6_cuts[cut+1].req_valid    ),
            .ready_i(cva6_cuts[cut+1].req_ready    ),
            .data_o (cva6_cuts[cut+1].acc_req      )
        );

        // Cut Response interface
        spill_register #(
            .T(acc_to_cva6_t)
        ) i_cva6_resp_cut (
            .clk_i  (clk_i                ),
            .rst_ni (rst_ni               ),

            .valid_i(cva6_cuts[NrCuts-cut].resp_valid      ),
            .ready_o(cva6_cuts[NrCuts-cut].resp_ready      ),
            .data_i (cva6_cuts[NrCuts-cut].acc_resp        ),

            .valid_o(cva6_cuts[NrCuts-cut-1].resp_valid    ),
            .ready_i(cva6_cuts[NrCuts-cut-1].resp_ready    ),
            .data_o (cva6_cuts[NrCuts-cut-1].acc_resp      )
        );

        // Invalidation interface
        spill_register #(
            .T(logic [63:0])
        ) i_cva6_invalid_cut (
            .clk_i  (clk_i                                   ),
            .rst_ni (rst_ni                                  ),

            .valid_i(cva6_cuts[NrCuts-cut].inval_valid       ),
            .ready_o(cva6_cuts[NrCuts-cut].inval_ready       ),
            .data_i (cva6_cuts[NrCuts-cut].inval_addr        ),

            .valid_o(cva6_cuts[NrCuts-cut-1].inval_valid     ),
            .ready_i(cva6_cuts[NrCuts-cut-1].inval_ready     ),
            .data_o (cva6_cuts[NrCuts-cut-1].inval_addr      )
        );

        `FF(cva6_cuts[NrCuts-cut-1].sideband, cva6_cuts[NrCuts-cut].sideband, '0, clk_i, rst_ni);

        `FF(cva6_cuts[cut+1].acc_cons_en       , cva6_cuts[cut].acc_cons_en       , '0, clk_i, rst_ni);
        `FF(cva6_cuts[cut+1].store_pending_req , cva6_cuts[cut].store_pending_req , '0, clk_i, rst_ni);
        `FF(cva6_cuts[cut+1].store_pending_h_req, cva6_cuts[cut].store_pending_h_req, '0,
            clk_i, rst_ni);
    end

    always_comb begin
        //// Resp to CVA6
        acc_resp_o                         = with_sideband(cva6_cuts[0].acc_resp,
                                                           cva6_cuts[0].sideband);
        acc_resp_o.acc_resp.req_ready      = cva6_cuts[0].req_ready;
        acc_resp_o.acc_resp.resp_valid     = cva6_cuts[0].resp_valid;
        acc_resp_o.acc_resp.inval_valid    = cva6_cuts[0].inval_valid;
        acc_resp_o.acc_resp.inval_addr     = cva6_cuts[0].inval_addr;

        //// Request to ARA
        acc_req_o                         = cva6_cuts[NrCuts].acc_req;
        acc_req_o.acc_req.req_valid       = cva6_cuts[NrCuts].req_valid;
        acc_req_o.acc_req.resp_ready      = cva6_cuts[NrCuts].resp_ready;
        acc_req_o.acc_req.inval_ready     = cva6_cuts[NrCuts].inval_ready;
        acc_req_o.acc_req.store_pending   = cva6_cuts[NrCuts].store_pending_req;
        acc_req_o.acc_req.store_pending_h = cva6_cuts[NrCuts].store_pending_h_req;
        acc_req_o.acc_req.acc_cons_en     = cva6_cuts[NrCuts].acc_cons_en;
    end

    always_comb begin
        //// Resp from ARA
        cva6_cuts[NrCuts].acc_resp       = acc_resp_i;
        cva6_cuts[NrCuts].req_ready      = acc_resp_i.acc_resp.req_ready;
        cva6_cuts[NrCuts].resp_valid     = acc_resp_i.acc_resp.resp_valid;
        cva6_cuts[NrCuts].sideband       = acc_resp_i;
        cva6_cuts[NrCuts].inval_valid    = acc_resp_i.acc_resp.inval_valid;
        cva6_cuts[NrCuts].inval_addr     = acc_resp_i.acc_resp.inval_addr;

        //// Request from CVA6
        cva6_cuts[0].acc_req            = acc_req_i;
        cva6_cuts[0].req_valid          = acc_req_i.acc_req.req_valid;  
        cva6_cuts[0].resp_ready         = acc_req_i.acc_req.resp_ready;
        cva6_cuts[0].inval_ready        = acc_req_i.acc_req.inval_ready;
        cva6_cuts[0].store_pending_req  = acc_req_i.acc_req.store_pending;
        cva6_cuts[0].store_pending_h_req = acc_req_i.acc_req.store_pending_h;
        cva6_cuts[0].acc_cons_en        = acc_req_i.acc_req.acc_cons_en;
    end

endmodule