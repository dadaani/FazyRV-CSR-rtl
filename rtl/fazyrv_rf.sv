// Copyright (c) 2023 - 2026 Meinhard Kissich
// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// File  :  fazyrv_rf.sv
// Usage :  Regfile implemented with BRAM.
//
// Param
//  - CHUNKSIZE   Data path width of the core.
//  - RFTYPE      RAM type used for register file, selects single- or
//                dual-port RAM (BRAM, BRAM_BP, BRAM_DP, or BRAM_DP_BP).
//  - CONF        Configuration of the processor (MIN, INT, or CSR).
//  - ADRWIDTH    Address width.
//
// Ports
//  - clk_i           Clock input, sensitive to rising edge.
//  - rst_in          Reset, low active.
//
//  - rf_shft_i       Shift data to next chunk.
//  - rf_wstb_i       Strobe to write data to BRAM.
//  - rf_rstb_i       Strobe to read either ra or rb (alternating if s.p. ram).
//
//  - rf_rs1_i        Register address of ra.
//  - rf_rs2_i        Register address of rb.
//  - rf_ra_o         Register ra chunk data.
//  - rf_rb_o         Register rb chunk data.
//  - rf_rd_i         Register address to write.
//  - rf_res_i        Chunk data to write.
//  - rf_we_i         Write enable.
//
//  - ram_we_o        Write enable.
//  - ram_waddr_o     Write address.
//  - ram_wdata_o     Write data.
//  - ram_raddr_ab_o  Ra addr, or shared ra and rb addr if single port.
//  - ram_raddr_b_o   Rb addr, or ignored if single port.
//  - ram_rdata_ab_i  Ra, or shared ra and rb if single port.
//  - ram_rdata_b_i   Rb, or ignored if single port.
//
//  - dbg_res_o       Optional: debug output.
//  - rvfi_valid_i    Optional: RVFI valid, for formal checks.
//  - RVFI_OUTPUTS    Optional: RVFI used for formal checks.
// -----------------------------------------------------------------------------


module fazyrv_rf #(
  parameter CHUNKSIZE = 2,
  parameter RFTYPE    = "BRAM_DP_BP",
  parameter CONF      = "MIN",
  parameter ADRWIDTH  = 5
) (
  input  logic              clk_i,
  input  logic              rst_in,

  input  logic              rf_shft_i,
  input  logic              rf_wstb_i,
  input  logic              rf_rstb_i,

  // rf interface
  input  logic [ADRWIDTH-1:0]   rf_rs1_i,
  input  logic [ADRWIDTH-1:0]   rf_rs2_i,
  output logic [CHUNKSIZE-1:0]  rf_ra_o,
  output logic [CHUNKSIZE-1:0]  rf_rb_o,
  input  logic [ADRWIDTH-1:0]   rf_rd_i,
  input  logic [CHUNKSIZE-1:0]  rf_res_i,
  input  logic                  rf_we_i,

  // ram interface
  output logic                ram_we_o,
  output logic [ADRWIDTH-1:0] ram_waddr_o,
  output logic [31:0]         ram_wdata_o,
  output logic [ADRWIDTH-1:0] ram_raddr_ab_o,
  output logic [ADRWIDTH-1:0] ram_raddr_b_o,
  input  logic [31:0]         ram_rdata_ab_i,
  input  logic [31:0]         ram_rdata_b_i

`ifdef RISCV_FORMAL
  ,
  output logic [31:0]       dbg_res_o,
  input  logic              rvfi_valid_i,
  `RVFI_OUTPUTS
`endif
);

localparam REGW = 32;

// Timing
// ======
// LOGIC:       (F) write rd (D1) read regs
// BRAM:        (F) write rd (D1) read rs1 -> outreg (D2) rs1 into shifreg, read rs2 -> outreg (D3) rs2 into shifteg
// BRAM_BP:     (F) write rd (D1) read rs1 -> outreg (D2) rs1 into shfitreg, read rs2 -> outreg (C1) mux outreg into ALU
// BRAM_DP:     (F) write rd (D1) read rs1, rs2 -> outreg (D2) rs1, rs1 into shiftreg
// BRAM_DP_BP:  (F) write rd (D1) read rs1, rs2 -> outreg (C1) mux outreg into alu

logic [REGW-1:0]      ra_r;
logic [REGW-1:0]      rb_r;
logic [REGW-1:0]      rd_r;

logic                 ram_rs1_en;
logic                 ram_rs2_en;
logic                 ram_rd_en;

// Read data after considering CSR
logic [REGW-1:0]      rdata_ab;
logic [REGW-1:0]      rdata_b;

// Addresses to ram
logic [ADRWIDTH-1:0]  rs_ab_ram;
logic [ADRWIDTH-1:0]  rs_b_ram;

logic [ADRWIDTH-1:0]  rd_ram;

// SP
logic act_r;
logic ram_stb_dly_r;


// --- helper ---

/* verilator lint_off WIDTHEXPAND */
localparam SP     = (RFTYPE == "BRAM")     || (RFTYPE == "BRAM_BP");
localparam SP_BP  = (RFTYPE == "BRAM_BP");
localparam DP     = (RFTYPE == "BRAM_DP")  || (RFTYPE == "BRAM_DP_BP");
localparam DP_BP  = (RFTYPE == "BRAM_DP_BP");
/* verilator lint_on WIDTHEXPAND */

// --- dont write R0 ---

assign ram_we_o     = rf_wstb_i & rf_we_i & (rd_ram != 'b0);
assign ram_wdata_o  = rd_r;

// --- output FF bypass muxes ---

generate
  if (SP) begin
    assign rf_ra_o    = ra_r[CHUNKSIZE-1:0];
    if (SP_BP) begin
      assign rf_rb_o  = ram_stb_dly_r ? rdata_ab[CHUNKSIZE-1:0] : rb_r[CHUNKSIZE-1:0];
    end else begin
      assign rf_rb_o  = rb_r[CHUNKSIZE-1:0];
    end
  end

  if (DP) begin
    if (DP_BP) begin
      assign rf_ra_o  = ram_stb_dly_r ? rdata_ab[CHUNKSIZE-1:0] : ra_r[CHUNKSIZE-1:0];
      assign rf_rb_o  = ram_stb_dly_r ? rdata_b[CHUNKSIZE-1:0]  : rb_r[CHUNKSIZE-1:0];
    end else begin
      assign rf_ra_o  = ra_r[CHUNKSIZE-1:0];
      assign rf_rb_o  = rb_r[CHUNKSIZE-1:0];
    end
  end
endgenerate

// --- state machine for single port reads ---

always_ff @(posedge clk_i) begin
  if (~rst_in) begin
    act_r         <= 'b0;
    ram_stb_dly_r <= 'b0;
  end else begin

    // Cycle results if not read new
    if (rf_shft_i & ~rf_rstb_i) begin
      ra_r <= { ra_r[CHUNKSIZE-1:0], ra_r[31:CHUNKSIZE]};
      rb_r <= { rb_r[CHUNKSIZE-1:0], rb_r[31:CHUNKSIZE]};
    end

    // CSR: reg ok in write cycle, keep shifting
    // to load correct data for second cycle
    if (rf_shft_i) begin
      if (rf_we_i) begin
        rd_r  <= { rf_res_i, rd_r[31:CHUNKSIZE]};
      end else begin
        rd_r  <= { rd_r[CHUNKSIZE-1:0], rd_r[31:CHUNKSIZE]};
      end
    end

    // -- Single Port RAM ---
    if (SP) begin
      if (rf_rstb_i) begin
        act_r <= ~act_r;
      end
      ram_stb_dly_r <= rf_rstb_i;

      if (rf_rstb_i | ram_stb_dly_r) begin
        if (SP_BP) begin
          if (act_r) begin
            ra_r <= rdata_ab;
          end else begin
            rb_r <= { rdata_ab[CHUNKSIZE-1:0], rdata_ab[31:CHUNKSIZE]};;
          end
        end else begin
          rb_r <= rdata_ab;
          if (ram_stb_dly_r) begin
            ra_r <= rb_r;
          end
        end
      end
    end

    // -- Dual Port RAM ---
    if (DP) begin
      // Can be replace this with ~icyc1&~icyc2&lsb or
      // does it make the critical path longer?
      ram_stb_dly_r <= rf_rstb_i;

      if (DP_BP & ram_stb_dly_r) begin
        ra_r <= { rdata_ab[CHUNKSIZE-1:0], rdata_ab[31:CHUNKSIZE]};
        rb_r <= { rdata_b[CHUNKSIZE-1:0], rdata_b[31:CHUNKSIZE]};
      end

      if (~DP_BP & rf_rstb_i) begin
        ra_r <= rdata_ab;
        rb_r <= rdata_b;
      end
    end
  end
end

assign ram_waddr_o    = rd_ram;
assign ram_raddr_ab_o = rs_ab_ram;
assign ram_raddr_b_o  = rs_b_ram;

assign rd_ram = rf_rd_i;

// --- Single Port RAM ---
if (SP) begin
  assign rs_ab_ram    = act_r ? rf_rs2_i : rf_rs1_i;
  assign rs_b_ram     = 'b0;
  assign rdata_ab     = ram_rdata_ab_i;
end

// --- Dual Port RAM ---
if (DP) begin
  assign rs_ab_ram  = rf_rs1_i;
  assign rs_b_ram   = rf_rs2_i;
  assign rdata_ab   = ram_rdata_ab_i;
  assign rdata_b    = ram_rdata_b_i;
end


`ifdef RISCV_FORMAL
// We shift into the buffer register also when rd==0, we this is not written
// to the RAM. Thus, we need to mask with zero here.
always_comb begin
  dbg_res_o = rd_r;
  if (rf_rd_i == 0)
    dbg_res_o = 'b0;
end
`endif

endmodule

