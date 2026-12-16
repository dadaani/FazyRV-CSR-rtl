// Copyright (c) 2023 - 2026 Meinhard Kissich
// SPDX-License-Identifier: MIT
// -----------------------------------------------------------------------------
// File  :  fazyrv_csr.sv
// Usage :  Implements CSRs.
//
// Param
//  - CONF          Features of core.
//  - RFTYPE        RAM type used for register file.
//  - CHUNKSIZE     Data path width (1, 2, 4, or 8).
//  - REGW          Width of the registers in bits.
//  - ADRW          Register file address width.
//  - RVC           Compressed instruction support (NONE, COMB, REG, HYBR).
//
// Ports
//  - clk_i         Clock input, sensitive to rising edge.
//  - rst_in        Reset, low active.
//
//  - csr_i         CSR instruction active.
//  - csr_6_i       Bit 6 of CSR address.
//  - csr_hpmtc_i   Is hpmtc address.
//  - we_i          Write enable from core.
//  - ram_wstb_i    BRAM write strobe from core.
//  - cyc_two_i     In second execution cycle.
//  - shft_i        Shift data to next chunk.
//
//  - we_o          Write enable to register file.
//  - ram_wstb_o    BRAM write strobe to register file.
//
//  - tirq_i        Timer interrupt request.
//  - trap_i        Inform about trap.
//  - mret_i        Inform about return from trap.
//  - mtval_i       Write result data into mtval.
//  - mcause30_i    Bits 3 to 0 of mcause.
//  - mcause_int_i  Trap is interrupt (high), or exception (low).
//  - mcause_int_o  Current bit 31 from mcause.
//  - mcause_stb_i  Mcause write strobe.
//  - trap_stb_i    Strobe to write CSRs while entering/returning from trap.
//  - ti_o          Fire timer interrupt.
//
//  - rs1_i         Source register 1 addr from core.
//  - rs2_i         Source register 2 addr from core.
//  - rd_i          Destination register addr from core.
//  - rs1_o         Source register 1 addr to regfile.
//  - rs2_o         Source register 2 addr to regfile.
//  - rd_o          Destination register addr to regfile.
//
//  - ra_dat_i      Register ra chunk data from regfile.
//  - rb_dat_i      Register rb chunk data from regfile.
//  - res_dat_i     Result chunk data from core.
//  - ra_dat_o      Register ra chunk data to core.
//  - rb_dat_o      Register rb chunk data to core.
//  - res_dat_o     Result chunk data to regfile.
//
//  - icyc_i        Number of instr. packed processed in that cycle.
//
//  - rvfi_valid_i  Optional: RVFI valid, for formal checks.
//  - RVFI_OUTPUTS  Optional: RVFI used for formal checks.
// -----------------------------------------------------------------------------


module fazyrv_csr #(
  parameter CONF      = "MIN",
  parameter RFTYPE    = "BRAM",
  parameter CHUNKSIZE = 1,
  parameter REGW      = 32,
  parameter ADRW      = 5,
  parameter RVC       = "NONE"
) (
  input  logic            clk_i,
  input  logic            rst_in,

  input  logic            csr_i,
  input  logic            csr_6_i,
  input  logic            csr_hpmtc_i,
  input  logic            we_i,
  input  logic            ram_wstb_i,
  input  logic            cyc_two_i,
  input  logic            shft_i,

  output logic            we_o,
  output logic            ram_wstb_o,

  input  logic            tirq_i,
  input  logic            trap_i,
  input  logic            mret_i,
  input  logic            mtval_i,
  input  logic [3:0]      mcause30_i,
  input  logic            mcause_int_i,
  output logic            mcause_int_o,
  input  logic            mcause_stb_i,
  input  logic            trap_stb_i,
  output logic            ti_o,

  input  logic [4:0]      rs1_i,
  input  logic [4:0]      rs2_i,
  input  logic [4:0]      rd_i,

  output logic [ADRW-1:0] rs1_o,
  output logic [ADRW-1:0] rs2_o,
  output logic [ADRW-1:0] rd_o,

  input  logic [CHUNKSIZE-1:0] ra_dat_i,
  input  logic [CHUNKSIZE-1:0] rb_dat_i,
  input  logic [CHUNKSIZE-1:0] res_dat_i,

  output logic [CHUNKSIZE-1:0] ra_dat_o,
  output logic [CHUNKSIZE-1:0] rb_dat_o,
  output logic [CHUNKSIZE-1:0] res_dat_o,

  input  logic [$clog2(REGW/CHUNKSIZE)-1:0] icyc_i
`ifdef RISCV_FORMAL
  ,
  input  logic              rvfi_valid_i,
  `RVFI_OUTPUTS
`endif
);

logic csr_en;
logic csr_we;
logic ram_csr;
logic [31:0] rdata;
logic [31:0] wdata;
logic [31:0] wmask;
logic [CHUNKSIZE-1:0] csr_dat;

// INT: mepc & mtvec in bram, misa & mtval read only zero
//      mscratch is not implemented, accesses are undefined
// CSR: mepc, mtvec, mscratch & mtval in bram, misa read only zero

// csr_en:  accessed CSR is not in bram
// ram_csr: high -> result is saved in RF
assign csr_en  = csr_i & ~rs2_i[0] & ~((CONF == "CSR") & csr_6_i&~rs2_i[2]&~rs2_i[1]);
/* verilator lint_off WIDTHEXPAND */
assign ram_csr = csr_i & (~cyc_two_i | ((RFTYPE != "LOGIC") & cyc_two_i & ram_wstb_i));
/* verilator lint_on WIDTHEXPAND */


/* verilator lint_off WIDTHEXPAND */
assign rs1_o = rs1_i;
/* verilator lint_on WIDTHEXPAND */
generate
  if (CONF != "MIN") begin
    logic [ADRW-1:0] bram_csr_addr;
    if (CONF == "CSR") begin
      // mepc     -> 6'b100000,
      // mtvec    -> 6'b100001,
      // mscratch -> 6'b100010,
      // mtval    -> 6'b100011,
      // misa     -> x0 (read only zero)
      assign bram_csr_addr = {csr_6_i|rs2_i[2], 3'b000, ~rs2_i[0]|rs2_i[1], rs2_i[2]|rs2_i[1]};
    end else begin
      // mepc  -> 6'b100000,
      // mtvec -> 6'b100001,
      // misa & mtval -> x0 (read only zero)
      assign bram_csr_addr = {(csr_6_i|rs2_i[2]) & ~rs2_i[1], 4'b0000, rs2_i[2]};
    end
    /* verilator lint_off WIDTHEXPAND */
    assign rs2_o = csr_en  ? '0            :
                   trap_i  ? 6'b100001     :
                   mret_i  ? 6'b100000     :
                   csr_i   ? bram_csr_addr :
                             rs2_i;

    assign rd_o  = mtval_i ? 6'b100011     :
                   trap_i  ? 6'b100000     :
                   ram_csr ? bram_csr_addr :
                             rd_i;
    /* verilator lint_on WIDTHEXPAND */
  end else begin
    assign rs2_o   = rs2_i;
    assign rd_o    = rd_i;
  end
endgenerate

/* verilator lint_off WIDTHEXPAND */
assign we_o       = we_i & ~((RFTYPE == "LOGIC") & csr_en & ~cyc_two_i);
/* verilator lint_on WIDTHEXPAND */

assign ra_dat_o   = ra_dat_i;
assign rb_dat_o   = rb_dat_i | csr_dat;

// Mask writes to mepc and mtvec:
// mepc[0] and mtvec[1:0] are always zero, mepc[1] is zero without RVC.
generate
  if (CONF == "CSR") begin
    /* verilator lint_off WIDTHEXPAND */
    localparam logic [31:0] MEPC_MASK  = (RVC == "NONE") ? 32'hFFFF_FFFC : 32'hFFFF_FFFE;
    localparam logic [31:0] MTVEC_MASK = 32'hFFFF_FFFC;
    /* verilator lint_on WIDTHEXPAND */
    logic [31:0] res_mask;

    always_comb begin
      res_mask = '1;
      if (~cyc_two_i & ~trap_i) begin
        /* verilator lint_off WIDTHEXPAND */
        if (rd_o == 6'b100000) res_mask = MEPC_MASK;
        if (rd_o == 6'b100001) res_mask = MTVEC_MASK;
        /* verilator lint_on WIDTHEXPAND */
      end
      // mtval is zero for illegal instruction, breakpoint, and ecall
      // shifted in during cycle two of trap entry.
      if (trap_i & cyc_two_i & mcause30_i[1] & ~mcause30_i[2])
        res_mask = '0;
    end

    assign res_dat_o = res_dat_i & res_mask[icyc_i*CHUNKSIZE +: CHUNKSIZE];
  end else begin
    assign res_dat_o = res_dat_i;
  end
endgenerate

assign ram_wstb_o = ram_wstb_i & ~(csr_en & cyc_two_i);


// ---------------------------
// CSRs not saved in RF
// ---------------------------

assign csr_we = csr_en & ~cyc_two_i & shft_i;
assign wdata = {(REGW/CHUNKSIZE){res_dat_i}};

always_comb begin
  wmask = '0;
  wmask[icyc_i*CHUNKSIZE +: CHUNKSIZE] = '1;
end

logic mstatus_mie_r;
logic mstatus_mpie_r;
logic mie_mtie_r;
logic mcause_int_r;
logic [3:0] mcause_30_r; // INT: only bits 3 and 0 used

assign mcause_int_o = mcause_int_r;

// --- Write interface ---

always_ff @(posedge clk_i) begin
  if (~rst_in) begin
`ifndef RISCV_FORMAL
    if (CONF != "MIN")
      mie_mtie_r                            <= 'b0;
    {mstatus_mpie_r, mstatus_mie_r}         <= 2'b00;
    {mcause_int_r, mcause_30_r}             <= 'b0;
`endif
  end else begin

    // Write user
    if (csr_we) begin
      if (CONF != "MIN") begin
        casez ({csr_6_i, rs2_i[2]})
        2'b01: begin
            if (wmask[7]) mie_mtie_r      <= wdata[7];
        end
        2'b00: if (~rs2_i[4]) begin // rs2_i[4]: mstatush, read-only zero
            if (wmask[7]) mstatus_mpie_r  <= wdata[7];
            if (wmask[3]) mstatus_mie_r   <= wdata[3];
        end
        default:;
      endcase
      end
    end

    // Modify through mret or trap
    if (mret_i & trap_stb_i) begin
      {mstatus_mpie_r, mstatus_mie_r} <= {1'b1, mstatus_mpie_r};
    end

    if (trap_i & trap_stb_i) begin
      {mstatus_mpie_r, mstatus_mie_r} <= {mstatus_mie_r, 1'b0};
    end

    if (mcause_stb_i) begin
      mcause_30_r                     <= mcause30_i;
      mcause_int_r                    <= mcause_int_i;
    end
  end
end

assign ti_o = mstatus_mie_r & mie_mtie_r & tirq_i;

// --- Read Interface ---

logic [31:0] mie_rdata;
logic [31:0] mip_rdata;
logic [31:0] mstatus_rdata;
logic [31:0] mcause_rdata;

assign mip_rdata     = {24'b0, tirq_i, 7'b0};
assign mie_rdata     = {24'b0, mie_mtie_r, 7'b0};
assign mstatus_rdata = {19'b0, 2'b11, 3'b0, mstatus_mpie_r, 3'b0, mstatus_mie_r, 3'b0}; // MPP hardwired to M-mode

generate
  if (CONF == "INT") begin // mcause[2:1] not stored in INT
    assign mcause_rdata  = {mcause_int_r, 27'b0, mcause_30_r[3], mcause_int_r, 1'b1, mcause_30_r[0]|mcause_int_r};
  end else begin
    assign mcause_rdata  = mcause_int_r ? {1'b1, 28'b0, 3'b111} : {28'b0, mcause_30_r};
  end
endgenerate

always_comb begin
  rdata = 'b0;
  if (csr_en) begin
    if (CONF != "MIN") begin
      casez ({csr_6_i, rs2_i[2]})
        2'b11:   rdata = mip_rdata;
        2'b01:   rdata = mie_rdata;
        2'b00:   rdata = rs2_i[4] ? '0 : mstatus_rdata; // mstatush reads zero
        2'b10:   rdata = mcause_rdata;
        default:;
      endcase
    end
  end
end

assign csr_dat = rdata[icyc_i*CHUNKSIZE +: CHUNKSIZE];

`ifdef RISCV_FORMAL

logic [31:0] fv_rd_r;

always_ff @(posedge clk_i) begin
  if (shft_i)
    fv_rd_r <= {res_dat_i, fv_rd_r[31:CHUNKSIZE]};
end

// Handle non rf file csrs (mstatus, mie, mip, mcause)
always_ff @(posedge clk_i) begin
  if (~rst_in) begin
    rvfi_csr_mstatus_wmask <= '0;
    rvfi_csr_mie_wmask     <= '0;
    rvfi_csr_mip_wmask     <= '0;
    rvfi_csr_mcause_wmask  <= '0;

    rvfi_csr_mstatus_wdata <= '0;
    rvfi_csr_mie_wdata     <= '0;
    rvfi_csr_mip_wdata     <= '0;
    rvfi_csr_mcause_wdata  <= '0;
  end else begin
    if (tirq_i & ~rvfi_csr_mip_rdata[7]) begin
      rvfi_csr_mip_wmask     <= 32'h80;
      rvfi_csr_mip_wdata     <= tirq_i << 7;
    end

    if (rvfi_valid_i) begin
      rvfi_csr_mstatus_wmask <= '0;
      rvfi_csr_mie_wmask     <= '0;
      rvfi_csr_mip_wmask     <= '0;
      rvfi_csr_mcause_wmask  <= '0;

      rvfi_csr_mstatus_wdata <= '0;
      rvfi_csr_mie_wdata     <= '0;
    end

    if (csr_en & shft_i & ~cyc_two_i) begin
      if (CONF != "MIN") begin
        casez ({csr_6_i, rs2_i[2]})
          2'b01: begin
            rvfi_csr_mie_wmask <= '1;
            rvfi_csr_mie_wdata <= {res_dat_i, rvfi_csr_mie_wdata[31:CHUNKSIZE]};
          end
          2'b00: begin
            rvfi_csr_mstatus_wmask <= '1;
            rvfi_csr_mstatus_wdata <= {res_dat_i, rvfi_csr_mstatus_wdata[31:CHUNKSIZE]};
          end
          default:;
        endcase
      end
    end

    // Modify through mret or trap
    if (trap_stb_i) begin
      if (mret_i) begin
        rvfi_csr_mstatus_wmask <= 32'h88;
        rvfi_csr_mstatus_wdata <= (1'b1 << 7) | (mstatus_mpie_r << 3);
      end
      if (trap_i) begin
        rvfi_csr_mstatus_wmask <= 32'h88;
        rvfi_csr_mstatus_wdata <= (mstatus_mie_r << 7);
      end
    end
    if (mcause_stb_i) begin
      rvfi_csr_mcause_wmask <= '1;
      if (CONF == "INT")
        rvfi_csr_mcause_wdata <= {mcause_int_i, 27'b0, mcause30_i[3], mcause_int_i, 1'b1, mcause30_i[0]|mcause_int_i};
      else
        rvfi_csr_mcause_wdata <= mcause_int_i ? {1'b1, 28'b0, 3'b111} : {28'b0, mcause30_i};
    end
  end
end

always_ff @(posedge clk_i) begin
  if (~rst_in) begin
    rvfi_csr_mstatus_rmask <= '0;
    rvfi_csr_mie_rmask     <= '0;
    rvfi_csr_mip_rmask     <= '0;
    rvfi_csr_mcause_rmask  <= '0;

    rvfi_csr_mstatus_rdata <= '0;
    rvfi_csr_mie_rdata     <= '0;
    rvfi_csr_mip_rdata     <= '0;
    rvfi_csr_mcause_rdata  <= '0;
  end else begin
    if (trap_stb_i) begin
      rvfi_csr_mcause_rmask  <= '0;
      rvfi_csr_mstatus_rmask <= 32'h8;
      rvfi_csr_mie_rmask     <= 32'h80;
      rvfi_csr_mip_rmask     <= 32'h80;

      rvfi_csr_mip_rdata     <= tirq_i << 7;
      rvfi_csr_mie_rdata     <= mie_mtie_r << 7;
      rvfi_csr_mstatus_rdata <= mstatus_mie_r << 3;
    end
    if (trap_stb_i & csr_en) begin
      casez ({csr_6_i, rs2_i[2]})
        2'b11: begin
          rvfi_csr_mip_rmask <= '1;
          rvfi_csr_mip_rdata <= rdata;
        end
        2'b01: begin
          rvfi_csr_mie_rmask <= '1;
          rvfi_csr_mie_rdata <=  rdata;
        end
        2'b00: begin
          rvfi_csr_mstatus_rmask <= '1;
          rvfi_csr_mstatus_rdata <= rdata;
        end
        2'b10: begin
          rvfi_csr_mcause_rmask <= '1;
          rvfi_csr_mcause_rdata <= rdata;
        end
      endcase
    end
    // Read through mret or trap
    if (trap_stb_i) begin
      if (mret_i) begin
        rvfi_csr_mstatus_rmask <= 32'h80;
        rvfi_csr_mstatus_rdata <= mstatus_mpie_r << 7;
      end
      if (trap_i) begin
        rvfi_csr_mstatus_rmask <= 32'h8;
        rvfi_csr_mstatus_rdata <= mstatus_mie_r << 3;
      end
    end
  end
end

// Handle rf file csrs (mepc, mtval, mtvec, mscratch)
// INT: only mepc & mtvec in rf
generate
  if (CONF != "MIN") begin
    always_ff @(posedge clk_i) begin
      if (~rst_in) begin
        rvfi_csr_mepc_wmask     <= '0;
        rvfi_csr_mtvec_wmask    <= '0;
        rvfi_csr_mscratch_wmask <= '0;
        rvfi_csr_mtval_wmask    <= '0;

        rvfi_csr_mepc_wdata     <= '0;
        rvfi_csr_mtvec_wdata    <= '0;
        rvfi_csr_mscratch_wdata <= '0;
        rvfi_csr_mtval_wdata    <= '0;
      end else begin
        if (rvfi_valid_i) begin
          rvfi_csr_mepc_wmask     <= '0;
          rvfi_csr_mtvec_wmask    <= '0;
          rvfi_csr_mscratch_wmask <= '0;
          rvfi_csr_mtval_wmask    <= '0;
        end
        if (RFTYPE != "LOGIC") begin
          if (ram_wstb_o) begin
            if (rd_o == 6'b100000) begin
              rvfi_csr_mepc_wmask     <= '1;
              rvfi_csr_mepc_wdata     <= fv_rd_r;
            end else if (rd_o == 6'b100001) begin
              rvfi_csr_mtvec_wmask    <= '1;
              rvfi_csr_mtvec_wdata    <= fv_rd_r;
            end else if (rd_o == 6'b100010) begin
              rvfi_csr_mscratch_wmask <= '1;
              rvfi_csr_mscratch_wdata <= fv_rd_r;
            end else if (rd_o == 6'b100011) begin
              rvfi_csr_mtval_wmask    <= '1;
              rvfi_csr_mtval_wdata    <= fv_rd_r;
            end
          end
        end else begin
          if (shft_i) begin
            if (rd_o == 6'b100000) begin
              rvfi_csr_mepc_wmask     <= '1;
              rvfi_csr_mepc_wdata     <= {res_dat_i, rvfi_csr_mepc_wdata[31:CHUNKSIZE]};
            end else if (rd_o == 6'b100001) begin
              rvfi_csr_mtvec_wmask    <= '1;
              rvfi_csr_mtvec_wdata    <= {res_dat_i, rvfi_csr_mtvec_wdata[31:CHUNKSIZE]};
            end else if (rd_o == 6'b100010) begin
              rvfi_csr_mscratch_wmask <= '1;
              rvfi_csr_mscratch_wdata <= {res_dat_i, rvfi_csr_mscratch_wdata[31:CHUNKSIZE]};
            end else if (rd_o == 6'b100011) begin
              rvfi_csr_mtval_wmask    <= '1;
              rvfi_csr_mtval_wdata    <= {res_dat_i, rvfi_csr_mtval_wdata[31:CHUNKSIZE]};
            end
          end
        end
      end
    end

    always_ff @(posedge clk_i) begin
      if (~rst_in) begin
        rvfi_csr_mepc_rmask     <= '0;
        rvfi_csr_mtvec_rmask    <= '0;
        rvfi_csr_mscratch_rmask <= '0;
        rvfi_csr_mtval_rmask    <= '0;

        rvfi_csr_mepc_rdata     <= '0;
        rvfi_csr_mtvec_rdata    <= '0;
        rvfi_csr_mscratch_rdata <= '0;
        rvfi_csr_mtval_rdata    <= '0;
      end else begin
        if (rvfi_valid_i) begin
          rvfi_csr_mepc_rmask     <= '0;
          rvfi_csr_mtvec_rmask    <= '0;
          rvfi_csr_mscratch_rmask <= '0;
          rvfi_csr_mtval_rmask    <= '0;
        end
        if (shft_i & ~cyc_two_i) begin
          if (rs2_o == 6'b100000) begin
            rvfi_csr_mepc_rmask     <= '1;
            rvfi_csr_mepc_rdata     <= {rb_dat_i, rvfi_csr_mepc_rdata[31:CHUNKSIZE]};
          end else if (rs2_o == 6'b100001) begin
            rvfi_csr_mtvec_rmask    <= '1;
            rvfi_csr_mtvec_rdata    <= {rb_dat_i, rvfi_csr_mtvec_rdata[31:CHUNKSIZE]};
          end else if (rs2_o == 6'b100010) begin
            rvfi_csr_mscratch_rmask <= '1;
            rvfi_csr_mscratch_rdata <= {rb_dat_i, rvfi_csr_mscratch_rdata[31:CHUNKSIZE]};
          end else if (rs2_o == 6'b100011) begin
            rvfi_csr_mtval_rmask    <= '1;
            rvfi_csr_mtval_rdata    <= {rb_dat_i, rvfi_csr_mtval_rdata[31:CHUNKSIZE]};
          end
        end
      end
    end
  end
endgenerate

`endif

endmodule

