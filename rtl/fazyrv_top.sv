// Copyright (c) 2023 - 2026 Meinhard Kissich
// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// File  :  fazyrv_top.sv
// Usage :  FazyRV core including the register file.
//
// Param
//  - CHUNKSIZE   Size of the chunks, i.e., the data path.
//                [1 (bit serial), 2, 4, or 8]
//  - RVC         Type of RVC implementation.
//                ["NONE": no compressed instruction support; 
//                 "COMB": combinational translation into uncompressed equivalent;
//                 "REG": instantiate registers prior to the unmodified non-RVC decoder;
//                 "HYBR": register only compressed instructions] 
//  - CONF        Configuration of the processor.
//                ["MIN": no interrupts, no CSRs;
//                "INT": reduced set of CSRs (mstatus, mie, mip, mcause, mepc,
//                       mtvec; misa & mtval read-only zero), no misaligned
//                       exceptions;
//                "CSR": a limited set of CSRs are available]
//  - MTVEC       Unused, kept for interface compatibility.
//  - BOOTADR     Address of first instruction to be fetched.
//  - RFTYPE      Implementation of the register file.
//                ["LOGIC": register file as distributed ram
//                "BRAM": register file as block ram.
//                "BRAM_BP": block ram with bypassing muxes.
//                "BRAM_DP": block ram with two read ports.
//                "BRAM_DP_BP": block ram with two read ports and bypassing muxes.]
//  - MEMDLY1    Use memory with a fixed delay of 1 clock cycle instead of
//                standard Wishbone interface.
//
// Ports
//  - clk_i       Clock input, sensitive to rising edge.
//  - rst_in      Reset, low active.
//  - tirq_i      Timer interrupt input.
//  - trap_o      Informing about trap.
//
//  - wb_imem_stb_o Wishbone instruction memory interface.
//  - wb_imem_cyc_o
//  - wb_imem_adr_o
//  - wb_imem_dat_i
//  - wb_imem_ack_i
//
//  - wb_dmem_cyc_o Wishbone data memory interface.
//  - wb_dmem_stb_o
//  - wb_dmem_we_o
//  - wb_dmem_ack_i
//  - wb_dmem_be_o
//  - wb_dmem_dat_i
//  - wb_dmem_adr_o
//  - wb_dmem_dat_o
//
//  - RVFI_OUTPUTS  RVFI used for formal checks.
// -----------------------------------------------------------------------------

module fazyrv_top #(
  parameter CHUNKSIZE = 8,
  parameter RVC       = "NONE",
  parameter CONF      = "MIN",
  parameter MTVEC     = 'h300,
  parameter BOOTADR   = 'h0,
  parameter RFTYPE    = "BRAM_DP_BP",
  parameter MEMDLY1   = 0
) (
  input  logic        clk_i,
  input  logic        rst_in,
  input  logic        tirq_i,
  output logic        trap_o,

  output logic        wb_imem_stb_o,
  output logic        wb_imem_cyc_o,
  output logic [31:0] wb_imem_adr_o,
  input  logic [31:0] wb_imem_dat_i,
  input  logic        wb_imem_ack_i,

  output logic        wb_dmem_cyc_o,
  output logic        wb_dmem_stb_o,
  output logic        wb_dmem_we_o,
  input  logic        wb_dmem_ack_i,
  output logic [3:0]  wb_dmem_be_o,
  input  logic [31:0] wb_dmem_dat_i,
  output logic [31:0] wb_dmem_adr_o,
  output logic [31:0] wb_dmem_dat_o
`ifdef RISCV_FORMAL
  , output logic [31:0] fv_insn_dec_o,
  `RVFI_OUTPUTS
`endif
);

localparam REGW       = 32;
localparam NO_X_REGS  = 32;
localparam NO_CSRS    = (CONF == "CSR") ? 4 :
                        (CONF == "INT") ? 2 : 0;
localparam MEM_DEPTH  = NO_X_REGS+NO_CSRS;
localparam ADR_WIDTH  = $clog2(MEM_DEPTH);

logic                 rf_shft;
logic                 rf_ram_wstb;
logic                 rf_ram_rstb;
logic [ADR_WIDTH-1:0] rf_rs1;
logic [ADR_WIDTH-1:0] rf_rs2;
logic [ADR_WIDTH-1:0] rf_rd;
logic                 rf_we;
logic [CHUNKSIZE-1:0] rf_ra;
logic [CHUNKSIZE-1:0] rf_rb;
logic [CHUNKSIZE-1:0] rf_res;
logic                 csr_insn;
logic                 csr_bit_6;
logic                 csr_cyc_two;
logic                 csr_hpmtc;
logic                 csr_trap;
logic                 csr_mret;
logic [3:0]           csr_mcause30;
logic                 csr_mcause_int;
logic                 csr_mcause_int_n;
logic                 csr_mcause_stb;
logic                 csr_mtval;
logic                 csr_trap_stb;

logic                 csr_ti;
logic                 csr_ram_wstb;
logic [4:0]           csr_rs1;
logic [4:0]           csr_rs2;
logic [4:0]           csr_rd;
logic                 csr_we;
logic [CHUNKSIZE-1:0] csr_ra;
logic [CHUNKSIZE-1:0] csr_rb;
logic [CHUNKSIZE-1:0] csr_res;
logic [$clog2(REGW/CHUNKSIZE)-1:0] csr_icyc;


`ifdef RISCV_FORMAL
  logic [31:0] fv_res;
  always_ff @(posedge clk_i) begin
    if (wb_imem_ack_i)  rvfi_rd_wdata <= 'b0;
    if (rf_we)          rvfi_rd_wdata <= fv_res;
  end
`endif


fazyrv_core #(
  .CHUNKSIZE    ( CHUNKSIZE     ),
  .RVC          ( RVC           ),
  .CONF         ( CONF          ),
  .MTVEC        ( MTVEC         ),
  .BOOTADR      ( BOOTADR       ),
  .RFTYPE       ( RFTYPE        ),
  .MEMDLY1      ( MEMDLY1       ),
/* verilator lint_off WIDTHEXPAND */
  .ALIGN        ( RVC != "NONE" ),
/* verilator lint_on WIDTHEXPAND */
  .REGW         ( REGW          )
) i_fazyrv_core (
  .clk_i            ( clk_i             ),
  .rst_in           ( rst_in            ),
  .trap_o           ( trap_o            ),

  .wb_imem_stb_o    ( wb_imem_stb_o     ),
  .wb_imem_cyc_o    ( wb_imem_cyc_o     ),
  .wb_imem_adr_o    ( wb_imem_adr_o     ),
  .wb_imem_dat_i    ( wb_imem_dat_i     ),
  .wb_imem_ack_i    ( wb_imem_ack_i     ),

  .wb_dmem_cyc_o    ( wb_dmem_cyc_o     ),
  .wb_dmem_stb_o    ( wb_dmem_stb_o     ),
  .wb_dmem_we_o     ( wb_dmem_we_o      ),
  .wb_dmem_ack_i    ( wb_dmem_ack_i     ),
  .wb_dmem_be_o     ( wb_dmem_be_o      ),
  .wb_dmem_dat_i    ( wb_dmem_dat_i     ),
  .wb_dmem_adr_o    ( wb_dmem_adr_o     ),
  .wb_dmem_dat_o    ( wb_dmem_dat_o     ),

  .rf_shft_o        ( rf_shft           ),
  .rf_ram_wstb_o    ( csr_ram_wstb      ),
  .rf_ram_rstb_o    ( rf_ram_rstb       ),
  .rf_rs1_o         ( csr_rs1           ),
  .rf_rs2_o         ( csr_rs2           ),
  .rf_rd_o          ( csr_rd            ),
  .rf_we_o          ( csr_we            ),
  .rf_ra_i          ( csr_ra            ),
  .rf_rb_i          ( csr_rb            ),
  .rf_res_o         ( csr_res           ),
  .rf_cyc_two_o     ( csr_cyc_two       ),
  .rf_icyc_o        ( csr_icyc          ),
  .rf_hpmtc_o       ( csr_hpmtc         ),
  .rf_csr_o         ( csr_insn          ),
  .rf_csr_6_o       ( csr_bit_6         ),
  .rf_trap_o        ( csr_trap          ),
  .rf_mret_o        ( csr_mret          ),
  .rf_mcause30_o    ( csr_mcause30      ),
  .rf_mcause_int_o  ( csr_mcause_int_n  ),
  .rf_mcause_int_i  ( csr_mcause_int    ),
  .rf_mcause_stb_o  ( csr_mcause_stb    ),
  .rf_mtval_o       ( csr_mtval         ),
  .rf_trap_stb_o    ( csr_trap_stb      ),
  .rf_ti_i          ( csr_ti            )
`ifdef RISCV_FORMAL
  , .fv_insn_dec_o    ( fv_insn_dec_o     ),
  `RVFI_CONN,
`endif
);

// -----------------------------------------------
// -----------------------------------------------

logic                 ram_we;
logic [ADR_WIDTH-1:0] ram_waddr;
logic [31:0]          ram_wdata;
logic [ADR_WIDTH-1:0] ram_raddr_ab;
logic [ADR_WIDTH-1:0] ram_raddr_b;
logic [31:0]          ram_rdata_ab;
logic [31:0]          ram_rdata_b;

generate
  /* verilator lint_off WIDTHEXPAND */
  if (RFTYPE == "LOGIC") begin
  /* verilator lint_on WIDTHEXPAND */

  // RF LUT
  //
    fazyrv_rf_lut #(
      .CHUNKSIZE  ( CHUNKSIZE ),
      .CONF       ( CONF      ),
      .DEPTH      ( MEM_DEPTH ),
      .ADRWIDTH   ( ADR_WIDTH )
    ) i_fazyrv_rf_lut (
      .clk_i                ( clk_i         ),
      .rst_in               ( rst_in        ),
      .shft_i               ( rf_shft       ),
      .ram_wstb_i           ( rf_ram_wstb   ),
      .ram_rstb_i           ( rf_ram_rstb   ),
      .rs1_i                ( rf_rs1        ),
      .rs2_i                ( rf_rs2        ),
      .rd_i                 ( rf_rd         ),
      .ra_o                 ( rf_ra         ),
      .rb_o                 ( rf_rb         ),
      .res_i                ( rf_res        ),
      .we_i                 ( rf_we         )
`ifdef RISCV_FORMAL
      , .dbg_res_o          ( fv_res        ),
      .rvfi_valid_i         ( rvfi_valid    ),
      `RVFI_CONN
`endif
    );
  end else begin
  // RF BRAM
  //
    fazyrv_rf #(
      .CHUNKSIZE  ( CHUNKSIZE ),
      .RFTYPE     ( RFTYPE    ),
      .CONF       ( CONF      ),
      .ADRWIDTH   ( ADR_WIDTH )
    ) i_fazyrv_regfile (
      .clk_i                ( clk_i         ),
      .rst_in               ( rst_in        ),
      .rf_shft_i            ( rf_shft       ),
      .rf_wstb_i            ( rf_ram_wstb   ),
      .rf_rstb_i            ( rf_ram_rstb   ),
      .rf_rs1_i             ( rf_rs1        ),
      .rf_rs2_i             ( rf_rs2        ),
      .rf_ra_o              ( rf_ra         ),
      .rf_rb_o              ( rf_rb         ),
      .rf_rd_i              ( rf_rd         ),
      .rf_res_i             ( rf_res        ),
      .rf_we_i              ( rf_we         ),

      .ram_we_o             ( ram_we        ),
      .ram_waddr_o          ( ram_waddr     ),
      .ram_wdata_o          ( ram_wdata     ),
      .ram_raddr_ab_o       ( ram_raddr_ab  ),
      .ram_raddr_b_o        ( ram_raddr_b   ),
      .ram_rdata_ab_i       ( ram_rdata_ab  ),
      .ram_rdata_b_i        ( ram_rdata_b   )
`ifdef RISCV_FORMAL
      , .dbg_res_o          ( fv_res        ),
      .rvfi_valid_i         ( rvfi_valid    ),
      `RVFI_CONN
`endif
        );
      end

endgenerate

// -----------------------------------------------

generate
  /* verilator lint_off WIDTHEXPAND */
  if ((RFTYPE == "BRAM_DP") || (RFTYPE == "BRAM_DP_BP")) begin
  /* verilator lint_on WIDTHEXPAND */

  // --- BRAM Dual Port ---
  //
    fazyrv_ram_dp #(
      .REGW       ( REGW      ),
      .ADRW       ( ADR_WIDTH ),
      .DEPTH      ( MEM_DEPTH )
    ) i_bram_dp (
      .clk_i      ( clk_i     ),
`ifdef RISCV_FORMAL
      .we_i       ( ram_we & rst_in ),
`else
      .we_i       ( ram_we        ),
`endif
      .waddr_i    ( ram_waddr     ),
      .wdata_i    ( ram_wdata     ),
      .raddr_a_i  ( ram_raddr_ab  ),
      .rdata_a_o  ( ram_rdata_ab  ),
      .raddr_b_i  ( ram_raddr_b   ),
      .rdata_b_o  ( ram_rdata_b   )
    );

  /* verilator lint_off WIDTHEXPAND */
  end else if ((RFTYPE == "BRAM") || (RFTYPE == "BRAM_BP")) begin
  /* verilator lint_on WIDTHEXPAND */

  // --- BRAM Single Port ---
  //
    fazyrv_ram_sp #(
      .REGW     ( REGW      ),
      .ADRW     ( ADR_WIDTH ),
      .DEPTH    ( MEM_DEPTH )
    ) i_bram_sp (
      .clk_i    ( clk_i     ),
`ifdef RISCV_FORMAL
      .we_i     ( ram_we & rst_in ),
`else
      .we_i     ( ram_we        ),
`endif
      .waddr_i  ( ram_waddr     ),
      .wdata_i  ( ram_wdata     ),
      .raddr_i  ( ram_raddr_ab  ),
      .rdata_o  ( ram_rdata_ab  )
    );

  end
endgenerate


// CSRs
generate
  if (CONF == "MIN") begin
    assign rf_rs1         = csr_rs1;
    assign rf_rs2         = csr_rs2;
    assign rf_rd          = csr_rd;
    assign csr_ra         = rf_ra;
    assign csr_rb         = rf_rb;
    assign rf_res         = csr_res;
    assign rf_we          = csr_we;
    assign rf_ram_wstb    = csr_ram_wstb;
    assign csr_ti         = '0;
    assign csr_mcause_int = '0;
  end
  else begin
    fazyrv_csr #(
      .CONF      ( CONF      ),
      .RFTYPE    ( RFTYPE    ),
      .CHUNKSIZE ( CHUNKSIZE ),
      .REGW      ( REGW      ),
      .ADRW      ( ADR_WIDTH ),
      .RVC       ( RVC       )
    ) i_fazyrv_csr (
      .clk_i            ( clk_i ),
      .rst_in           ( rst_in ),
      .tirq_i           ( tirq_i ),

      .csr_i            ( csr_insn ),
      .csr_6_i          ( csr_bit_6 ),
      .csr_hpmtc_i      ( csr_hpmtc ),
      .we_i             ( csr_we ),
      .ram_wstb_i       ( csr_ram_wstb ),
      .cyc_two_i        ( csr_cyc_two ),
      .shft_i           ( rf_shft  ),

      .we_o             ( rf_we ),
      .ram_wstb_o       ( rf_ram_wstb ),

      .trap_i           ( csr_trap ),
      .mret_i           ( csr_mret ),
      .mtval_i          ( csr_mtval ),
      .mcause30_i       ( csr_mcause30 ),
      .mcause_int_i     ( csr_mcause_int_n ),
      .mcause_int_o     ( csr_mcause_int ),
      .mcause_stb_i     ( csr_mcause_stb ),
      .trap_stb_i       ( csr_trap_stb ),
      .ti_o             ( csr_ti ),

      .rs1_i            ( csr_rs1 ),
      .rs2_i            ( csr_rs2 ),
      .rd_i             ( csr_rd  ),

      .rs1_o            ( rf_rs1 ),
      .rs2_o            ( rf_rs2 ),
      .rd_o             ( rf_rd ),

      .ra_dat_i         ( rf_ra ),
      .rb_dat_i         ( rf_rb ),
      .res_dat_i        ( csr_res ),

      .ra_dat_o         ( csr_ra ),
      .rb_dat_o         ( csr_rb ),
      .res_dat_o        ( rf_res ),

      .icyc_i           ( csr_icyc )
`ifdef RISCV_FORMAL
      ,
      .rvfi_valid_i         ( rvfi_valid  ),
      `RVFI_CONN
`endif
    );
  end
endgenerate

endmodule
