// Copyright (c) 2023 - 2026 Meinhard Kissich
// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// File  :  fazyrv_spm_a.sv
// Usage :  Parallelize addresses for memory accesses.
//
// Param
//  - CHUNKSIZE   Data path width of the core.
//  - CONF        Configuration of the processor (MIN, INT, or CSR).
//
// Ports
//  - clk_i       Clock input, sensitive to rising edge.
//  - shft_i      Shift register, move to the next chunk.
//  - ls_h_i      If load or store then consider half word.
//  - ls_w_i      If load or store then consider word.
//  - ser_i       Serial input data chunk.
//  - ser_o       Serial output data chunk.
//  - par_o       Parallel output of register content.
//  - misalngd_o  Address is misaligned.
// -----------------------------------------------------------------------------


module fazyrv_spm_a #( parameter CHUNKSIZE=2, parameter CONF="MIN" )
(
  input  logic                  clk_i,
  input  logic                  shft_i,
  input  logic                  ls_h_i,
  input  logic                  ls_w_i,
  input  logic [CHUNKSIZE-1:0]  ser_i,
  output logic [CHUNKSIZE-1:0]  ser_o,
  output logic [31:0]           par_o,
  output logic                  misalngd_o
);

logic [31:0] reg_r;

assign ser_o = reg_r[CHUNKSIZE-1:0];
assign par_o = reg_r;

always_ff @(posedge clk_i) begin
  if (shft_i) begin
    reg_r <= {ser_i, reg_r[31:CHUNKSIZE]};
  end
end

// misalign exceptions

logic [1:0] adr_lsbs;
// Check for misalignment in the msb cycle, to be able to abort after icyc 1.
// lsbs are in the second to last chunk during msb cycle.
assign adr_lsbs = reg_r[CHUNKSIZE+1:CHUNKSIZE];

generate
if (CONF == "CSR")
  assign misalngd_o = ((|adr_lsbs) & ls_w_i) | (adr_lsbs[0] & ls_h_i);
else
`ifndef RISCV_FORMAL
  assign misalngd_o = 'b0;
`else
// Generate for Framework, because the ls masks are not restricted to
// aligned accesses otherwise
  assign misalngd_o = ((|adr_lsbs) & ls_w_i) | (adr_lsbs[0] & ls_h_i);
`endif
endgenerate

endmodule

