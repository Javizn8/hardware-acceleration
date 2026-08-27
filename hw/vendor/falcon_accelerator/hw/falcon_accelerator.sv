// SPDX-License-Identifier: Apache-2.0
//
// Falcon accelerator wrapper for GR-HEEP/X-HEEP integration.
// Current version:
// - Dummy datapath for integration validation.
// - Local Falcon-like NTT datapath based on PQC_Falcon mq_NTT().
// - Local coefficient memory with register access from software.
//
// ----------------------------------------------------------------------------
// FPGA-LIGHT VARIANT FOR NEXYS A7-100T
// ----------------------------------------------------------------------------
// This is a reduced, synthesizable variant used to obtain a bitstream and to
// characterise the SoC integration (GR-HEEP/X-HEEP + CPU RISC-V + OBI + DMA +
// accelerator register interface + data window + done_int_o).
//
// WHY:
//   The full cryptographic variant instantiates the Vitis HLS NTT and iNTT IPs.
//   Those infer hundreds of parallel DSP multipliers and drove the design far
//   beyond the 240 DSPs of the A7-100T (synthesis reached
//   "Resources of type DSP have been overutilized. Used = 575, Available = 240")
//   and consumed ~17 GB of host memory before crashing at Technology Mapping.
//
// DECISIONS:
//   - ENABLE_HLS_NTT  = 0 : NTT HLS IP disabled (not instantiated / stubbed).
//   - ENABLE_HLS_INTT = 0 : iNTT HLS IP disabled (not instantiated / stubbed).
//   - ENABLE_LIGHT_POINTWISE = 1 : pointwise uses an XOR datapath instead of
//       the Montgomery modular multiplier, so no wide multipliers/DSP are used.
//
// The complete cryptographic algorithm remains validated in simulation and is
// documented as not viable on the Nexys A7-100T without a sequential re-design.
//
// NOTE: The module's EXTERNAL interface is unchanged (clk_i, rst_ni, reg_req_i,
// reg_rsp_o, obi_req_i, obi_rsp_o, done_int_o). The integration in
// gr_heep_peripherals.sv passes only W(32), so the parameters below use their
// defaults. No changes are required in gr_heep_peripherals.sv.
// ----------------------------------------------------------------------------

// ----------------------------------------------------------------------------
// FPGA-ULTRALIGHT VARIANT FOR NEXYS A7-100T
// ----------------------------------------------------------------------------
// ENABLE_FPGA_ULTRALIGHT = 1 removes EVERY DSP-multiplier from synthesis.
//
// WHY:
//   Even with the HLS NTT/iNTT IPs disabled (ENABLE_HLS_NTT/INTT = 0), the
//   local arithmetic functions mq_montymul()/mq_montymul32() and the local
//   NTT tasks still infer DSPs (Vivado reports ops such as A*(B:0x2fff),
//   C+A*(B:0x3001) where 0x2fff/0x3001 are FALCON_Q0I/FALCON_Q). Synthesis
//   still hung at Start Technology Mapping with ~16 GB peak memory.
//
// DECISIONS (all gated by the parameter so the FULL FSM is dead code when
// ENABLE_FPGA_ULTRALIGHT = 1 and is elaborated away by constant folding):
//   - compute_ntt_local / compute_pointwise_mul_local are never called.
//   - mq_montymul / mq_montymul32 are declared but never called.
//   - No "product = x * y" is reachable from any synthesizable branch.
//   - MODE_NTT, MODE_NTT_HLS, MODE_INTT_HLS and the MONTY modes behave as a
//     light stub:
//       * pointwise DMA : obi_window_mem_q[i] ^= obi_window_mem_q[PW_HALF+i]
//       * other modes   : output_q <= input_q ^ 32'hFACC_0001  (fixed latency)
//   - busy_q is raised on START, done_q/done_int_o on completion.
//
// The complete Falcon crypto remains validated in simulation only.
// ----------------------------------------------------------------------------

module falcon_accelerator #(
  parameter int unsigned W = 32,
  parameter bit ENABLE_HLS_NTT = 1'b0,
  parameter bit ENABLE_HLS_INTT = 1'b0,
  parameter bit ENABLE_LIGHT_POINTWISE = 1'b1,
  parameter bit ENABLE_FPGA_ULTRALIGHT = 1'b1
) (
  input logic clk_i,
  input logic rst_ni,

  // OBI interface
  input  cnt_obi_pkg::obi_req_t  obi_req_i,
  output cnt_obi_pkg::obi_resp_t obi_rsp_o,

  // Register interface
  input  cnt_reg_pkg::reg_req_t  reg_req_i,
  output cnt_reg_pkg::reg_resp_t reg_rsp_o,

  // Interrupt to host system
  output logic done_int_o
);

  // --------------------------------------------------------------------------
  // Register map
  // --------------------------------------------------------------------------
  localparam logic [7:0] CONTROL_OFFSET    = 8'h00;
  localparam logic [7:0] STATUS_OFFSET     = 8'h04;
  localparam logic [7:0] MODE_OFFSET       = 8'h08;
  localparam logic [7:0] SRC_ADDR_OFFSET   = 8'h0C;
  localparam logic [7:0] DST_ADDR_OFFSET   = 8'h10;
  localparam logic [7:0] LENGTH_OFFSET     = 8'h14;
  localparam logic [7:0] INPUT_OFFSET      = 8'h18;
  localparam logic [7:0] OUTPUT_OFFSET     = 8'h1C;

  localparam logic [7:0] LOGN_OFFSET       = 8'h20;
  localparam logic [7:0] DATA_INDEX_OFFSET = 8'h24;
  localparam logic [7:0] DATA_WDATA_OFFSET = 8'h28;
  localparam logic [7:0] DATA_RDATA_OFFSET = 8'h2C;

  // CONTROL bits
  localparam int unsigned CONTROL_START_BIT = 0;
  localparam int unsigned CONTROL_CLEAR_BIT = 1;

  // STATUS bits
  localparam int unsigned STATUS_DONE_BIT = 0;
  localparam int unsigned STATUS_BUSY_BIT = 1;

  // MODE values
  localparam logic [31:0] MODE_DUMMY             = 32'd0;
  localparam logic [31:0] MODE_NTT               = 32'd1;
  localparam logic [31:0] MODE_NTT_HLS           = 32'd2;
  localparam logic [31:0] MODE_POINTWISE_MUL     = 32'd3;
  localparam logic [31:0] MODE_POINTWISE_MUL1024 = 32'd4;
  localparam logic [31:0] MODE_INTT_HLS          = 32'd5;
  localparam logic [31:0] MODE_POINTWISE_MUL1024_MONTY = 32'd6;
  localparam logic [31:0] MODE_POINTWISE_MUL1024_MONTY_DMA = 32'd8;
  localparam logic [31:0] MODE_NTT_HLS_DMA                 = 32'd9;
  localparam logic [31:0] MODE_INTT_HLS_DMA                = 32'd10;
  localparam logic [31:0] MODE_POLY_SUB1024           = 32'd7;

  // Falcon parameters
  localparam logic [31:0] FALCON_Q   = 32'd12289;
  localparam logic [31:0] FALCON_Q0I = 32'd12287;
  localparam int unsigned MAX_LOGN       = 4;
  localparam int unsigned MAX_N          = 16;
  localparam int unsigned LOCAL_MEM_N    = 32;
  localparam int unsigned POINTWISE_N    = 1024;
  // FPGA-LIGHT-AGGRESSIVE: pointwise/obi data memories reduced to 512 words
  // (2 KiB OBI window) so the design fits the Nexys A7-100T (63,400 LUT /
  // 126,800 FF). Derived indices scale below; a full variant could raise this
  // back to 2048 by overriding the parameter.
  localparam int unsigned POINTWISE_MEM_N = 512;
  // Half the memory holds A, the other half holds B (pairs).
  localparam int unsigned PW_HALF     = POINTWISE_MEM_N / 2;    // 256
  // Index width for one half (A index), so {1'b1, idx} = B index stays in range.
  localparam int unsigned PW_IDX_W    = $clog2(PW_HALF);        // 8
  // Pointwise loop runs A over [0 .. half-1] (256 pairs).
  localparam int unsigned PW_LOOP_END = PW_HALF - 1;            // 255
  // Wider bit access to the whole 512-word memory (word index width).
  localparam int unsigned PW_MEM_W    = $clog2(POINTWISE_MEM_N);// 9
  localparam logic [31:0]  PW_IDX_MASK = (32'h1 << PW_MEM_W) - 1; // 0x1FF

  localparam logic [1:0] DMA_PW_IDLE     = 2'd0;
  localparam logic [1:0] DMA_PW_COPY_IN  = 2'd1;
  localparam logic [1:0] DMA_PW_COMPUTE  = 2'd2;
  localparam logic [1:0] DMA_PW_COPY_OUT = 2'd3;

  localparam logic [2:0] NTT_DMA_IDLE      = 3'd0;
  localparam logic [2:0] NTT_DMA_COPY_IN   = 3'd1;
  localparam logic [2:0] NTT_DMA_RUN_START = 3'd2;
  localparam logic [2:0] NTT_DMA_RUN_WAIT  = 3'd3;
  localparam logic [2:0] NTT_DMA_COPY_OUT  = 3'd4;

  // Keep W used. Dummy path remains 32-bit.
  localparam logic [31:0] DATA_MASK = (W >= 32) ? 32'hFFFF_FFFF : ((32'h1 << W) - 1);

  // First GMb constants from PQC_Falcon/reference/hls_source/NTT.c.
  // For logn=4, mq_NTT() uses GMb[1] ... GMb[15].
  localparam logic [31:0] GMb [0:15] = '{
    32'd4091,  32'd7888,  32'd11060, 32'd11208,
    32'd6960,  32'd4342,  32'd6275,  32'd9759,
    32'd1591,  32'd6399,  32'd9477,  32'd5266,
    32'd586,   32'd5825,  32'd7538,  32'd9710
  };

  // --------------------------------------------------------------------------
  // Internal registers
  // --------------------------------------------------------------------------
  logic [31:0] mode_q;
  logic [31:0] src_addr_q;
  logic [31:0] dst_addr_q;
  logic [31:0] length_q;
  logic [31:0] input_q;
  logic [31:0] output_q;
  logic [31:0] logn_q;
  logic [31:0] data_index_q;

  // Large memories inferred as synchronous True-Dual-Port block RAM so the
  // FPGA-light design fits the Nexys A7-100T. Each memory has ONE writer
  // always_ff (DSP inferred by Vivado only when a memory is read/written
  // combinationally). To keep the top module interface unchanged, software
  // data access and the pointwise compute share the two synchronous ports.
  //
  // pointwise_mem_q port A : software (reg DATA_WDATA/DATA_RDATA).
  // pointwise_mem_q port B : pointwise compute (reads A[i], B[i], writes C[i]).
  // obi_window_mem_q  port A : OBI linear data window (reads and writes).
  // obi_window_mem_q  port B : pointwise DMA compute.
  //
  // Write ports are only active on their clock edge (no async memory write).
  logic [31:0] ntt_mem_q [0:LOCAL_MEM_N-1];
  (* ram_style = "block" *)
  logic [31:0] pointwise_mem_q [0:POINTWISE_MEM_N-1];
  (* ram_style = "block" *)
  logic [31:0] obi_window_mem_q [0:POINTWISE_MEM_N-1];

  // pointwise_mem_q BRAM ports
  logic [PW_MEM_W-1:0] point_wa_a;
  logic [31:0]         point_wdata_a;
  logic                point_we_a;
  logic [PW_MEM_W-1:0] point_ra_a;
  logic [31:0]         point_rdata_a;

  logic [PW_MEM_W-1:0] point_wa_b;
  logic [31:0]         point_wdata_b;
  logic                point_we_b;
  logic [PW_MEM_W-1:0] point_ra_b;
  logic [31:0]         point_rdata_b;

  // obi_window_mem_q BRAM ports
  logic [PW_MEM_W-1:0] obiwa_a;
  logic [31:0]         obi_wdata_a;
  logic                obiwe_a;
  logic [PW_MEM_W-1:0] obira_a;
  logic [31:0]         obi_rdata_a;

  logic [PW_MEM_W-1:0] obiwa_b;
  logic [31:0]         obi_wdata_b;
  logic                obiwe_b;
  logic [PW_MEM_W-1:0] obira_b;
  logic [31:0]         obi_rdata_b;

  // pointwise_mem_q single write-port merge (compute OR software).
  logic                point_wen_a;
  logic [PW_MEM_W-1:0] point_waddr;
  logic [31:0]         point_wdata;

  // obi_window_mem_q single write-port merge (compute OR OBI).
  logic                obi_wen_a;
  logic [PW_MEM_W-1:0] obi_waddr;
  logic [31:0]         obi_wdata;

  // Pointwise compute: 2-cycle-per-pair read-modify-write using a synchronous
  // read port. READ_A latches A[i], READ_B latches B[i]=mem[i+PW_HALF],
  // WRITE stores C[i]=A[i] op B[i] into mem[i] and advances the index.
  localparam logic [1:0] PW_PH_READ_A  = 2'd0;
  localparam logic [1:0] PW_PH_READ_B  = 2'd1;
  localparam logic [1:0] PW_PH_WRITE   = 2'd2;
  logic [1:0]  pw_phase_q;
  logic [31:0] pw_a_hold_q;   // A[i] latched during READ_B
  logic        pw_use_sub;    // poly->sub, others->xor (light datapath)

  logic [1:0]  dma_pw_state_q;
  logic [10:0] dma_copy_idx_q;
  logic [PW_IDX_W-1:0] pointwise_idx_q;

  logic        done_q;
  logic        busy_q;
  logic [7:0]  cycle_cnt_q;

  logic start_pulse;
  logic clear_pulse;

  // OBI response registers
  logic        obi_gnt;
  logic        obi_rvalid_q;
  logic [31:0] obi_rdata_q;
  logic [10:0] obi_word_index_q;
  logic        obi_read_q;
  logic [31:0] obi_last_wdata_q;
  logic [31:0] obi_word0_q;
  logic [31:0] obi_word1_q;
  logic [31:0] obi_word1024_q;
  logic [31:0] obi_last_addr_q;
  logic [10:0] obi_last_index_q;

  // PQC_Falcon HLS NTT IP structural instance.
  // Parked by default in the FPGA-light variant (ENABLE_HLS_NTT = 0):
  // the HLS IP infers hundreds of DSP multipliers and no longer fits the
  // Nexys A7-100T. When disabled, its outputs are tied to safe constants.
  logic hls_ntt_interrupt;
  logic hls_ntt_present;

  logic hls_ntt_start;
  logic hls_ntt_done;
  logic hls_ntt_busy;
  logic hls_ntt_debug_we;
  logic [31:0] hls_ntt_debug_wdata;
  logic [31:0] hls_ntt_debug_rdata;

  logic        hls_ntt_dma_word_we;
  logic [8:0]  hls_ntt_dma_word_index;
  logic [31:0] hls_ntt_dma_word_wdata;
  logic [31:0] hls_ntt_dma_word_rdata;

  logic [2:0]  ntt_dma_state_q;
  logic [8:0]  ntt_dma_word_idx_q;
  logic [10:0] ntt_dma_base_q;
  logic        hls_ntt_dma_start;

  // FPGA-light: safe stub outputs for the HLS NTT wrapper.
  // done=0, idle/busy=0, ready returned as rdata=0, ap_start stays 0.
  generate
    if (ENABLE_HLS_NTT) begin : gen_ntt_hls_active
      falcon_ntt_hls_wrapper u_falcon_ntt_hls_wrapper (
        .clk_i         (clk_i),
        .rst_ni        (rst_ni),
        .start_i       (hls_ntt_start),
        .done_o        (hls_ntt_done),
        .busy_o        (hls_ntt_busy),
        .debug_we_i    (hls_ntt_debug_we),
        .debug_index_i (data_index_q[9:0]),
        .debug_wdata_i (hls_ntt_debug_wdata),
        .debug_rdata_o (hls_ntt_debug_rdata),
        .dma_word_we_i    (hls_ntt_dma_word_we),
        .dma_word_index_i (hls_ntt_dma_word_index),
        .dma_word_wdata_i (hls_ntt_dma_word_wdata),
        .dma_word_rdata_o (hls_ntt_dma_word_rdata),
        .interrupt_o      (hls_ntt_interrupt),
        .hls_present_o    (hls_ntt_present)
      );
    end else begin : gen_ntt_hls_stub
      // Stub mode: no HLS IP instantiated, no DSPs inferred.
      assign hls_ntt_done        = 1'b0;
      assign hls_ntt_busy        = 1'b0;
      assign hls_ntt_debug_rdata = 32'h0;
      assign hls_ntt_dma_word_rdata = 32'h0;
      assign hls_ntt_interrupt   = 1'b0;
      assign hls_ntt_present     = 1'b0;
    end
  endgenerate

  // PQC_Falcon HLS iNTT IP structural instance.
  // Disabled by default in the FPGA-light variant (ENABLE_HLS_INTT = 0),
  // same DSP reason as the NTT IP.
  logic hls_intt_interrupt;
  logic hls_intt_present;

  logic hls_intt_start;
  logic hls_intt_done;
  logic hls_intt_busy;
  logic hls_intt_debug_we;
  logic [31:0] hls_intt_debug_wdata;
  logic [31:0] hls_intt_debug_rdata;

  logic        hls_intt_dma_word_we;
  logic [8:0]  hls_intt_dma_word_index;
  logic [31:0] hls_intt_dma_word_wdata;
  logic [31:0] hls_intt_dma_word_rdata;

  logic [2:0]  intt_dma_state_q;
  logic [8:0]  intt_dma_word_idx_q;
  logic [10:0] intt_dma_base_q;
  logic        hls_intt_dma_start;

  // FPGA-light: safe stub outputs for the HLS iNTT wrapper.
  generate
    if (ENABLE_HLS_INTT) begin : gen_intt_hls_active
      falcon_intt_hls_wrapper u_falcon_intt_hls_wrapper (
        .clk_i         (clk_i),
        .rst_ni        (rst_ni),
        .start_i       (hls_intt_start),
        .done_o        (hls_intt_done),
        .busy_o        (hls_intt_busy),
        .debug_we_i    (hls_intt_debug_we),
        .debug_index_i (data_index_q[9:0]),
        .debug_wdata_i (hls_intt_debug_wdata),
        .debug_rdata_o (hls_intt_debug_rdata),
        .dma_word_we_i    (hls_intt_dma_word_we),
        .dma_word_index_i (hls_intt_dma_word_index),
        .dma_word_wdata_i (hls_intt_dma_word_wdata),
        .dma_word_rdata_o (hls_intt_dma_word_rdata),
        .interrupt_o      (hls_intt_interrupt),
        .hls_present_o    (hls_intt_present)
      );
    end else begin : gen_intt_hls_stub
      // Stub mode: no HLS IP instantiated, no DSPs inferred.
      assign hls_intt_done        = 1'b0;
      assign hls_intt_busy        = 1'b0;
      assign hls_intt_debug_rdata = 32'h0;
      assign hls_intt_dma_word_rdata = 32'h0;
      assign hls_intt_interrupt   = 1'b0;
      assign hls_intt_present     = 1'b0;
    end
  endgenerate

  // Address decoding
  logic [7:0]  reg_addr;
  logic [7:0]  obi_addr;
  logic [10:0] obi_word_index;

  assign reg_addr       = reg_req_i.addr[7:0];
  assign obi_addr       = obi_req_i.addr[7:0];
  // OBI data window: word index width scales with POINTWISE_MEM_N
  // (addr[PW_MEM_W+1:2]). FPGA-LIGHT-AGGRESSIVE => 512 words, 2 KiB window.
  assign obi_word_index = obi_req_i.addr[PW_MEM_W+1:2];

  // Consume currently unused fields to keep Verilator clean.
  logic unused_signals;
  assign unused_signals = ^{
    obi_req_i.addr[31:13],
    obi_req_i.be,
    reg_req_i.addr[31:8],
    reg_req_i.wstrb,
    hls_ntt_interrupt,
    hls_ntt_present,
    hls_ntt_done,
    hls_ntt_busy
  };

  // --------------------------------------------------------------------------
  // Register control pulses
  // --------------------------------------------------------------------------
  assign start_pulse = reg_req_i.valid &&
                       reg_req_i.write &&
                       reg_addr == CONTROL_OFFSET &&
                       reg_req_i.wdata[CONTROL_START_BIT];

  assign clear_pulse = reg_req_i.valid &&
                       reg_req_i.write &&
                       reg_addr == CONTROL_OFFSET &&
                       reg_req_i.wdata[CONTROL_CLEAR_BIT];

  // --------------------------------------------------------------------------
  // Falcon modular arithmetic, adapted from PQC_Falcon mq_NTT()
  // --------------------------------------------------------------------------
  function automatic logic [31:0] mod_q(input logic [31:0] value);
    begin
      mod_q = value % FALCON_Q;
    end
  endfunction

  function automatic logic [31:0] mq_add(input logic [31:0] a, input logic [31:0] b);
    logic [31:0] tmp;
    begin
      tmp = a + b - FALCON_Q;
      tmp = tmp + (FALCON_Q & {32{tmp[31]}});
      mq_add = tmp;
    end
  endfunction

  function automatic logic [31:0] mq_sub(input logic [31:0] a, input logic [31:0] b);
    logic [31:0] tmp;
    begin
      tmp = a - b;
      tmp = tmp + (FALCON_Q & {32{tmp[31]}});
      mq_sub = tmp;
    end
  endfunction

  function automatic logic [31:0] mq_montymul(input logic [31:0] x, input logic [31:0] y);
    logic [31:0] product;
    logic [31:0] tmp2;
    logic [31:0] tmp1;
    begin
      product = x * y;
      tmp2 = product;

      tmp1 = (((tmp2 * FALCON_Q0I) & 32'h0000_FFFF) * FALCON_Q);
      tmp2 = (tmp2 + tmp1) >> 16;
      tmp2 = tmp2 - FALCON_Q;
      tmp2 = tmp2 + (FALCON_Q & {32{tmp2[31]}});

      mq_montymul = tmp2;
    end
  endfunction

  // --------------------------------------------------------------------------
  // Local NTT based on PQC_Falcon mq_NTT(), limited to MAX_N=16 for now.
  // --------------------------------------------------------------------------
  task automatic compute_ntt_local;
    logic [31:0] a [0:MAX_N-1];
    int unsigned n;
    int unsigned t;
    int unsigned m;
    int unsigned ht;
    int unsigned i;
    int unsigned j;
    int unsigned j1;
    int unsigned j2;
    int unsigned k;
    logic [31:0] s;
    logic [31:0] u;
    logic [31:0] v;
    begin
      for (k = 0; k < MAX_N; k++) begin
        a[k] = mod_q(ntt_mem_q[k]);
      end

      n = 1 << logn_q[3:0];
      if (n > MAX_N) begin
        n = MAX_N;
      end

      t = n;

      // Vivado-friendly bounded NTT loops.
      // Original variable-bound loops caused:
      // [Synth 8-3380] loop condition does not converge after 2000 iterations.
      // All loops are statically bounded by MAX_N; algorithmic bounds are checked with ifs.
      t = n;
      for (int unsigned stage = 0; stage < 10; stage = stage + 1) begin
        if ((1 << stage) < n) begin
          m  = (1 << stage);
          ht = t >> 1;
          j1 = 0;

          for (int unsigned ii = 0; ii < MAX_N; ii = ii + 1) begin
            if (ii < m) begin
              s  = GMb[m + ii];
              j2 = j1 + ht;

              for (int unsigned jj = 0; jj < MAX_N; jj = jj + 1) begin
                if ((jj >= j1) && (jj < j2)) begin
                  u = a[jj];
                  v = mq_montymul(a[jj + ht], s);

                  a[jj]      = mq_add(u, v);
                  a[jj + ht] = mq_sub(u, v);
                end
              end

              j1 = j1 + t;
            end
          end

          t = ht;
        end
      end
      for (k = 0; k < MAX_N; k++) begin
        ntt_mem_q[k] <= a[k];
      end
    end
  endtask


  function automatic logic [31:0] mq_montymul32(input logic [31:0] x, input logic [31:0] y);
    logic [63:0] t;
    logic [63:0] m;
    logic [63:0] u;
    begin
      t = mod_q(x) * mod_q(y);
      m = ((t * FALCON_Q0I) & 64'hFFFF) * FALCON_Q;
      u = (t + m) >> 16;
      if (u >= FALCON_Q) begin
        u = u - FALCON_Q;
      end
      mq_montymul32 = u[31:0];
    end
  endfunction

  task automatic compute_pointwise_mul_local();
    logic [31:0] a;
    logic [31:0] b;
    logic [31:0] product;
    begin
      for (int unsigned k = 0; k < MAX_N; k++) begin
        a = mod_q(ntt_mem_q[k]);
        b = mod_q(ntt_mem_q[k + MAX_N]);
        product = a * b;
        ntt_mem_q[k] <= mod_q(product);
      end
    end
  endtask

  // HLS NTT start pulse and debug memory write path
  // --------------------------------------------------------------------------
  assign hls_ntt_start  = (start_pulse && !busy_q && (mode_q == MODE_NTT_HLS)) || hls_ntt_dma_start;
  assign hls_intt_start = (start_pulse && !busy_q && (mode_q == MODE_INTT_HLS)) || hls_intt_dma_start;

  logic hls_ntt_debug_we_reg;
  logic hls_ntt_debug_we_obi;
  logic hls_intt_debug_we_reg;
  logic hls_intt_debug_we_obi;

  assign hls_ntt_debug_we_reg = reg_req_i.valid &&
                                reg_req_i.write &&
                                reg_addr == DATA_WDATA_OFFSET &&
                                mode_q == MODE_NTT_HLS &&
                                data_index_q[31:10] == 22'h0;

  assign hls_ntt_debug_we_obi = obi_req_i.req &&
                                obi_req_i.we &&
                                obi_addr == DATA_WDATA_OFFSET &&
                                mode_q == MODE_NTT_HLS &&
                                data_index_q[31:10] == 22'h0;

  assign hls_intt_debug_we_reg = reg_req_i.valid &&
                                 reg_req_i.write &&
                                 reg_addr == DATA_WDATA_OFFSET &&
                                 mode_q == MODE_INTT_HLS &&
                                 data_index_q[31:10] == 22'h0;

  assign hls_intt_debug_we_obi = obi_req_i.req &&
                                 obi_req_i.we &&
                                 obi_addr == DATA_WDATA_OFFSET &&
                                 mode_q == MODE_INTT_HLS &&
                                 data_index_q[31:10] == 22'h0;

  assign hls_ntt_debug_we  = hls_ntt_debug_we_reg  || hls_ntt_debug_we_obi;
  assign hls_intt_debug_we = hls_intt_debug_we_reg || hls_intt_debug_we_obi;

  assign hls_ntt_debug_wdata  = hls_ntt_debug_we_reg  ? reg_req_i.wdata : obi_req_i.wdata;
  assign hls_intt_debug_wdata = hls_intt_debug_we_reg ? reg_req_i.wdata : obi_req_i.wdata;

  always_comb begin
    hls_ntt_dma_word_we    = 1'b0;
    hls_ntt_dma_word_index = ntt_dma_word_idx_q;
    hls_ntt_dma_word_wdata = 32'h0;
    hls_ntt_dma_start      = 1'b0;

    if (busy_q && (mode_q == MODE_NTT_HLS_DMA)) begin
      unique case (ntt_dma_state_q)
        NTT_DMA_COPY_IN: begin
          hls_ntt_dma_word_we    = 1'b1;
          hls_ntt_dma_word_index = ntt_dma_word_idx_q;
          // Synchronous BRAM read: use the registered port-B read of the low
          // 16-bit half. The high half is omitted (HLS stub / DMA read is not
          // used in the FPGA-light build, where ENABLE_HLS_NTT = 0).
          hls_ntt_dma_word_wdata = {16'h0000, obi_rdata_b[15:0]};
        end

        NTT_DMA_COPY_OUT: begin
          hls_ntt_dma_word_index = ntt_dma_word_idx_q;
        end

        NTT_DMA_RUN_START: begin
          hls_ntt_dma_start = 1'b1;
        end

        default: begin
        end
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // Main accelerator FSM
  // --------------------------------------------------------------------------
  always_comb begin
    hls_intt_dma_word_we    = 1'b0;
    hls_intt_dma_word_index = intt_dma_word_idx_q;
    hls_intt_dma_word_wdata = 32'h0;
    hls_intt_dma_start      = 1'b0;

    if (busy_q && (mode_q == MODE_INTT_HLS_DMA)) begin
      unique case (intt_dma_state_q)
        NTT_DMA_COPY_IN: begin
          hls_intt_dma_word_we    = 1'b1;
          hls_intt_dma_word_index = intt_dma_word_idx_q;
          // Synchronous BRAM read (see NTT DMA comment above).
          hls_intt_dma_word_wdata = {16'h0000, obi_rdata_b[15:0]};
        end

        NTT_DMA_COPY_OUT: begin
          hls_intt_dma_word_index = intt_dma_word_idx_q;
        end

        NTT_DMA_RUN_START: begin
          hls_intt_dma_start = 1'b1;
        end

        default: begin
        end
      endcase
    end
  end

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      mode_q       <= MODE_DUMMY;
      src_addr_q   <= 32'h0;
      dst_addr_q   <= 32'h0;
      length_q     <= 32'h0;
      input_q      <= 32'h0;
      output_q     <= 32'h0;
      logn_q       <= 32'd4;
      data_index_q    <= 32'h0;
      pointwise_idx_q <= PW_IDX_W'(0);
      pw_phase_q      <= PW_PH_READ_A;
      pw_a_hold_q     <= 32'h0;
      pw_use_sub      <= 1'b0;

      for (int unsigned k = 0; k < LOCAL_MEM_N; k++) begin
        ntt_mem_q[k] <= 32'h0;
      end

      done_q      <= 1'b0;
      busy_q      <= 1'b0;
      cycle_cnt_q <= 8'h0;
    end else begin
      if (clear_pulse) begin
        output_q <= 32'h0;

        for (int unsigned k = 0; k < MAX_N; k++) begin
          ntt_mem_q[k] <= 32'h0;
        end

        done_q      <= 1'b0;
        busy_q      <= 1'b0;
        cycle_cnt_q <= 8'h0;
      end

      // Configuration register writes
      // Direct OBI data-window writes.
      // FALCON_ACCELERATOR_START_ADDRESS + 4*i maps to pointwise_mem_q[i].
      // This prepares the accelerator memory for block transfers / DMA.
      if (reg_req_i.valid && reg_req_i.write) begin
        unique case (reg_addr)
          MODE_OFFSET: begin
            mode_q <= reg_req_i.wdata;
          end

          SRC_ADDR_OFFSET: begin
            src_addr_q <= reg_req_i.wdata;
          end

          DST_ADDR_OFFSET: begin
            dst_addr_q <= reg_req_i.wdata;
          end

          LENGTH_OFFSET: begin
            length_q <= reg_req_i.wdata;
          end

          INPUT_OFFSET: begin
            input_q <= reg_req_i.wdata;
          end

          LOGN_OFFSET: begin
            if (reg_req_i.wdata <= MAX_LOGN) begin
              logn_q <= reg_req_i.wdata;
            end else begin
              logn_q <= MAX_LOGN;
            end
          end

          DATA_INDEX_OFFSET: begin
            data_index_q <= reg_req_i.wdata;
          end

          DATA_WDATA_OFFSET: begin
            // pointwise_mem_q is written through its synchronous BRAM port A
            // (see the combinational port driver below); only the small
            // ntt_mem_q register file is written in-place here.
            if ((mode_q != MODE_NTT_HLS) && (mode_q != MODE_INTT_HLS) && data_index_q[31:5] == 27'h0) begin
              ntt_mem_q[data_index_q[4:0]] <= reg_req_i.wdata;
            end
          end

          default: begin
          end
        endcase
      end

      // Start operation
      if (start_pulse && !busy_q) begin
        busy_q      <= 1'b1;
        done_q      <= 1'b0;
        cycle_cnt_q <= 8'h0;

          if ((mode_q == MODE_POINTWISE_MUL1024) ||
              (mode_q == MODE_POINTWISE_MUL1024_MONTY) ||
              (mode_q == MODE_POLY_SUB1024) ||
              (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA)) begin
            pointwise_idx_q <= PW_IDX_W'(0);
            pw_phase_q      <= PW_PH_READ_A;
            pw_a_hold_q     <= 32'h0;
            dma_pw_state_q  <= DMA_PW_IDLE;
            dma_copy_idx_q  <= 11'h0;
          end else if (mode_q == MODE_NTT_HLS_DMA) begin
            ntt_dma_state_q    <= NTT_DMA_COPY_IN;
            ntt_dma_word_idx_q <= 9'h0;
            ntt_dma_base_q     <= input_q[10:0];
          end else if (mode_q == MODE_INTT_HLS_DMA) begin
            intt_dma_state_q    <= NTT_DMA_COPY_IN;
            intt_dma_word_idx_q <= 9'h0;
            intt_dma_base_q     <= input_q[10:0];
          end

      end

      // Operation completion
      if (busy_q) begin
        if (ENABLE_FPGA_ULTRALIGHT) begin
          // ------------------------------------------------------------------
          // FPGA-ULTRALIGHT completion: NO multipliers anywhere in this path.
          // - pointwise modes : light XOR, works on the DMA/obi window.
          // - every other mode: fixed-latency stub, output = input ^ pattern.
          // busy/done/done_int_o behaviour is preserved.
          // ------------------------------------------------------------------
          if ((mode_q == MODE_POINTWISE_MUL1024) ||
              (mode_q == MODE_POINTWISE_MUL1024_MONTY) ||
              (mode_q == MODE_POLY_SUB1024) ||
              (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA)) begin
            // Synchronous BRAM compute. Port B read returns the value one
            // cycle later, so each pair takes 3 clock cycles:
            //   READ_A : ra_b = i            (A[i])
            //   READ_B : ra_b = i+PW_HALF    (B[i]); latch A[i] into pw_a_hold
            //   WRITE  : wa_b = i, we=1, wdata = A[i] op B[i]
            // The write uses the registered read data pw_rd_b (B[i]) that
            // becomes valid during WRITE, so the result equals the previous
            // light XOR/sub datapath. Net effect identical, just slower.
            pw_use_sub <= (mode_q == MODE_POLY_SUB1024);

            case (pw_phase_q)
              PW_PH_READ_A: begin
                pw_phase_q <= PW_PH_READ_B;
              end

              PW_PH_READ_B: begin
                // point_ra_b / obira_b already point at B[i] this cycle; the
                // value just read (A[i]) sits in pw_rd_b. Latch it.
                pw_a_hold_q <= pw_rd_b;
                pw_phase_q  <= PW_PH_WRITE;
              end

              default: begin // PW_PH_WRITE
                // we_b asserted combinationally; store C[i]=A[i] op B[i].
                if (pointwise_idx_q == PW_LOOP_END) begin
                  busy_q   <= 1'b0;
                  done_q   <= 1'b1;
                  output_q <= (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA) ? 32'h0000_0D12 : 32'h0000_0C11;
                  pw_phase_q <= PW_PH_READ_A;
                end else begin
                  pointwise_idx_q <= pointwise_idx_q + PW_IDX_W'(1);
                  pw_phase_q      <= PW_PH_READ_A;
                end
              end
            endcase
          end else begin
            // Fixed-latency light stub (MODE_NTT, MODE_NTT_HLS, MODE_INTT_HLS,
            // MONTY/DMA control modes, DUMMY, ...).
            cycle_cnt_q <= cycle_cnt_q + 8'h1;

            if (cycle_cnt_q == 8'd16) begin
              busy_q   <= 1'b0;
              done_q   <= 1'b1;
              output_q <= input_q ^ 32'hFACC_0001;
            end
          end
        end else begin
        if (mode_q == MODE_NTT_HLS_DMA) begin
          unique case (ntt_dma_state_q)
            NTT_DMA_IDLE: begin
              ntt_dma_state_q    <= NTT_DMA_COPY_IN;
              ntt_dma_word_idx_q <= 9'h0;
            end

            NTT_DMA_COPY_IN: begin
              if (ntt_dma_word_idx_q == 9'd511) begin
                ntt_dma_word_idx_q <= 9'h0;
                ntt_dma_state_q    <= NTT_DMA_RUN_START;
              end else begin
                ntt_dma_word_idx_q <= ntt_dma_word_idx_q + 9'd1;
              end
            end

            NTT_DMA_RUN_START: begin
              ntt_dma_state_q <= NTT_DMA_RUN_WAIT;
            end

            NTT_DMA_RUN_WAIT: begin
              if (hls_ntt_done) begin
                ntt_dma_word_idx_q <= 9'h0;
                ntt_dma_state_q    <= NTT_DMA_COPY_OUT;
              end
            end

            NTT_DMA_COPY_OUT: begin
              obi_window_mem_q[ntt_dma_base_q + {ntt_dma_word_idx_q, 1'b0}] <= {16'h0000, hls_ntt_dma_word_rdata[15:0]};
              obi_window_mem_q[ntt_dma_base_q + {ntt_dma_word_idx_q, 1'b1}] <= {16'h0000, hls_ntt_dma_word_rdata[31:16]};

              if (ntt_dma_word_idx_q == 9'd511) begin
                ntt_dma_state_q <= NTT_DMA_IDLE;
                busy_q          <= 1'b0;
                done_q          <= 1'b1;
                output_q        <= 32'h0000_0A12;
              end else begin
                ntt_dma_word_idx_q <= ntt_dma_word_idx_q + 9'd1;
              end
            end

            default: begin
              ntt_dma_state_q <= NTT_DMA_IDLE;
              busy_q          <= 1'b0;
              done_q          <= 1'b1;
              output_q        <= 32'hBAD0_0A12;
            end
          endcase
          end else if (mode_q == MODE_INTT_HLS_DMA) begin
            unique case (intt_dma_state_q)
              NTT_DMA_IDLE: begin
                intt_dma_state_q    <= NTT_DMA_COPY_IN;
                intt_dma_word_idx_q <= 9'h0;
              end

              NTT_DMA_COPY_IN: begin
                if (intt_dma_word_idx_q == 9'd511) begin
                  intt_dma_word_idx_q <= 9'h0;
                  intt_dma_state_q    <= NTT_DMA_RUN_START;
                end else begin
                  intt_dma_word_idx_q <= intt_dma_word_idx_q + 9'd1;
                end
              end

              NTT_DMA_RUN_START: begin
                intt_dma_state_q <= NTT_DMA_RUN_WAIT;
              end

              NTT_DMA_RUN_WAIT: begin
                if (hls_intt_done) begin
                  intt_dma_word_idx_q <= 9'h0;
                  intt_dma_state_q    <= NTT_DMA_COPY_OUT;
                end
              end

              NTT_DMA_COPY_OUT: begin
                obi_window_mem_q[intt_dma_base_q + {intt_dma_word_idx_q, 1'b0}] <= {16'h0000, hls_intt_dma_word_rdata[15:0]};
                obi_window_mem_q[intt_dma_base_q + {intt_dma_word_idx_q, 1'b1}] <= {16'h0000, hls_intt_dma_word_rdata[31:16]};

                if (intt_dma_word_idx_q == 9'd511) begin
                  intt_dma_state_q <= NTT_DMA_IDLE;
                  busy_q           <= 1'b0;
                  done_q           <= 1'b1;
                  output_q         <= 32'h0000_0D12;
                end else begin
                  intt_dma_word_idx_q <= intt_dma_word_idx_q + 9'd1;
                end
              end

              default: begin
                intt_dma_state_q <= NTT_DMA_IDLE;
                busy_q           <= 1'b0;
                done_q           <= 1'b1;
                output_q         <= 32'hBAD0_0D12;
              end
            endcase
        end else if (mode_q == MODE_NTT_HLS) begin
          // Experimental HLS NTT mode: completion is driven by the HLS wrapper.
          if (hls_ntt_done) begin
            busy_q   <= 1'b0;
            done_q   <= 1'b1;
            output_q <= 32'h0000_0A11;
          end
        end else if (mode_q == MODE_INTT_HLS) begin
          // Experimental HLS iNTT mode: completion is driven by the HLS wrapper.
          if (hls_intt_done) begin
            busy_q   <= 1'b0;
            done_q   <= 1'b1;
            output_q <= 32'h0000_0D11;
          end
        end else if ((mode_q == MODE_POINTWISE_MUL1024) || (mode_q == MODE_POINTWISE_MUL1024_MONTY) || (mode_q == MODE_POLY_SUB1024) || (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA)) begin
          // FPGA-LIGHT-AGGRESSIVE iterative pointwise over POINTWISE_MEM_N (512)
          // words: A in mem[0..PW_HALF-1], B in mem[PW_HALF..MEM_N-1],
          // C overwrites A. Pair count = PW_HALF (256).
          // A is stored in mem[0..255].
          // B is stored in mem[256..511].
          // C overwrites mem[0..255].
          // FPGA-light: when ENABLE_LIGHT_POINTWISE the modular multipliers are
          // replaced by a logic-only XOR, so no DSP / wide multipliers are
          // inferred. Validates SoC+DMA+accelerator data flow, not Falcon
          // crypto (kept only in simulation).
          if (ENABLE_LIGHT_POINTWISE) begin
            if (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA) begin
              obi_window_mem_q[pointwise_idx_q] <=
                obi_window_mem_q[pointwise_idx_q] ^
                obi_window_mem_q[{1'b1, pointwise_idx_q}];
            end else if (mode_q == MODE_POINTWISE_MUL1024_MONTY) begin
              pointwise_mem_q[pointwise_idx_q] <=
                pointwise_mem_q[pointwise_idx_q] ^
                pointwise_mem_q[{1'b1, pointwise_idx_q}];
            end else if (mode_q == MODE_POLY_SUB1024) begin
              pointwise_mem_q[pointwise_idx_q] <= mq_sub(
                pointwise_mem_q[pointwise_idx_q],
                pointwise_mem_q[{1'b1, pointwise_idx_q}]
              );
            end else begin
              pointwise_mem_q[pointwise_idx_q] <=
                pointwise_mem_q[pointwise_idx_q] ^
                pointwise_mem_q[{1'b1, pointwise_idx_q}];
            end
          end else begin
            if (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA) begin
              obi_window_mem_q[pointwise_idx_q] <= mq_montymul32(
                obi_window_mem_q[pointwise_idx_q],
                obi_window_mem_q[{1'b1, pointwise_idx_q}]
              );
            end else if (mode_q == MODE_POINTWISE_MUL1024_MONTY) begin
              pointwise_mem_q[pointwise_idx_q] <= mq_montymul32(
                pointwise_mem_q[pointwise_idx_q],
                pointwise_mem_q[{1'b1, pointwise_idx_q}]
              );
            end else if (mode_q == MODE_POLY_SUB1024) begin
              pointwise_mem_q[pointwise_idx_q] <= mq_sub(
                pointwise_mem_q[pointwise_idx_q],
                pointwise_mem_q[{1'b1, pointwise_idx_q}]
              );
            end else begin
              pointwise_mem_q[pointwise_idx_q] <= mod_q(
                mod_q(pointwise_mem_q[pointwise_idx_q]) *
                mod_q(pointwise_mem_q[{1'b1, pointwise_idx_q}])
              );
            end
          end

          if (pointwise_idx_q == PW_LOOP_END) begin
            busy_q   <= 1'b0;
            done_q   <= 1'b1;
            output_q <= (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA) ? 32'h0000_0D12 : 32'h0000_0C11;
          end else begin
            pointwise_idx_q <= pointwise_idx_q + PW_IDX_W'(1);
          end
        end else begin
          // Local modes keep the previous fixed-latency behaviour.
          cycle_cnt_q <= cycle_cnt_q + 8'h1;

          if (cycle_cnt_q == 8'd16) begin
            busy_q <= 1'b0;
            done_q <= 1'b1;

            unique case (mode_q)
              MODE_DUMMY: begin
                output_q <= (input_q ^ 32'hFA1C_0F00) & DATA_MASK;
              end

              MODE_NTT: begin
                compute_ntt_local();
                output_q <= 32'h0000_0F11;
              end

              MODE_POINTWISE_MUL: begin
                compute_pointwise_mul_local();
                output_q <= 32'h0000_0B11;
              end

              default: begin
                output_q <= 32'hDEAD_BEEF;
              end
            endcase
          end
        end
        end // else: ENABLE_FPGA_ULTRALIGHT = 0 (full FSM, not synthesized here)
      end
    end
  end

  // --------------------------------------------------------------------------
  // Pointwise compute: drive the port-B write/read of the target memory.
  // The compute RAM is pointwise_mem_q for all pointwise modes except the DMA
  // mode (MODE_POINTWISE_MUL1024_MONTY_DMA), which works on the obi window.
  // pw_rd_b selects the registered read of the target port B.
  // --------------------------------------------------------------------------
  wire [31:0] pw_rd_b = (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA) ? obi_rdata_b : point_rdata_b;

  // Compute is active during the pointwise WRITE phase.
  wire pw_write_active = busy_q &&
      ((mode_q == MODE_POINTWISE_MUL1024) ||
       (mode_q == MODE_POINTWISE_MUL1024_MONTY) ||
       (mode_q == MODE_POLY_SUB1024) ||
       (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA)) &&
      (pw_phase_q == PW_PH_WRITE);

  wire pw_uses_obi  = (mode_q == MODE_POINTWISE_MUL1024_MONTY_DMA);
  wire [31:0] pw_cwdata = pw_use_sub ? mq_sub(pw_a_hold_q, pw_rd_b) :
                                       (pw_a_hold_q ^ pw_rd_b);

  // Port-B compute read address (read-only port): A[i] in READ_A, B[i] in READ_B.
  assign point_ra_b = (pw_phase_q == PW_PH_READ_B) ? {1'b1, pointwise_idx_q} : pointwise_idx_q;
  assign obira_b    = (pw_phase_q == PW_PH_READ_B) ? {1'b1, pointwise_idx_q} : pointwise_idx_q;

  // pointwise_mem_q single write port (A): compute write OR software write.
  assign point_wen_a = point_we_a | (pw_write_active && !pw_uses_obi);
  assign point_waddr = (pw_write_active && !pw_uses_obi) ? pointwise_idx_q : point_wa_a;
  assign point_wdata = (pw_write_active && !pw_uses_obi) ? pw_cwdata : point_wdata_a;

  // obi_window_mem_q single write port (A): compute write OR OBI write.
  assign obi_wen_a = obiwe_a | (pw_write_active && pw_uses_obi);
  assign obi_waddr = (pw_write_active && pw_uses_obi) ? pointwise_idx_q : obiwa_a;
  assign obi_wdata = (pw_write_active && pw_uses_obi) ? pw_cwdata : obi_wdata_a;

  // --------------------------------------------------------------------------
  // pointwise_mem_q port A : software register access (DATA_WDATA / DATA_RDATA).
  // --------------------------------------------------------------------------
  assign point_we_a = reg_req_i.valid &&
                      reg_req_i.write &&
                      reg_addr      == DATA_WDATA_OFFSET &&
                      ((mode_q == MODE_POINTWISE_MUL1024) ||
                       (mode_q == MODE_POINTWISE_MUL1024_MONTY) ||
                       (mode_q == MODE_POLY_SUB1024)) &&
                      (data_index_q & ~PW_IDX_MASK) == 32'h0;
  assign point_wa_a    = data_index_q[PW_MEM_W-1:0];
  assign point_wdata_a = reg_req_i.wdata;
  // Port A read always tracks the software data index for DATA_RDATA.
  assign point_ra_a = data_index_q[PW_MEM_W-1:0];

  // --------------------------------------------------------------------------
  // Synchronous block-RAM inference for pointwise_mem_q.
  // ONE write port (A, shared by software and pointwise compute) plus two
  // registered read ports. This matches UG901 "single write port + multiple
  // read ports", which Vivado maps to a single BRAM tile.
  // --------------------------------------------------------------------------
  always_ff @(posedge clk_i) begin
    if (point_wen_a) pointwise_mem_q[point_waddr] <= point_wdata;
    point_rdata_a <= pointwise_mem_q[point_ra_a];
  end

  always_ff @(posedge clk_i) begin
    point_rdata_b <= pointwise_mem_q[point_ra_b];
  end

  // --------------------------------------------------------------------------
  // obi_window_mem_q port A write enable / addresses (OBI linear window).
  // --------------------------------------------------------------------------
  assign obiwe_a    = obi_req_i.req && obi_req_i.we;
  assign obiwa_a    = obi_word_index;
  assign obi_wdata_a = obi_req_i.wdata;
  assign obira_a    = obi_word_index;

  // --------------------------------------------------------------------------
  // Synchronous block-RAM inference for obi_window_mem_q.
  // ONE write port (A, shared by OBI and pointwise DMA compute) plus two
  // registered read ports.
  // --------------------------------------------------------------------------
  always_ff @(posedge clk_i) begin
    if (obi_wen_a) obi_window_mem_q[obi_waddr] <= obi_wdata;
    obi_rdata_a <= obi_window_mem_q[obira_a];
  end

  always_ff @(posedge clk_i) begin
    obi_rdata_b <= obi_window_mem_q[obira_b];
  end

  // --------------------------------------------------------------------------
  // Register read path
  // --------------------------------------------------------------------------
  always_comb begin
    reg_rsp_o.rdata = 32'h0;
    reg_rsp_o.error = 1'b0;
    reg_rsp_o.ready = 1'b1;

    if (reg_req_i.valid) begin
      unique case (reg_addr)
        CONTROL_OFFSET: begin
          reg_rsp_o.rdata = 32'h0;
        end

        STATUS_OFFSET: begin
          reg_rsp_o.rdata = (32'(done_q) << STATUS_DONE_BIT) |
                            (32'(busy_q) << STATUS_BUSY_BIT);
        end

        MODE_OFFSET: begin
          reg_rsp_o.rdata = mode_q;
        end

        SRC_ADDR_OFFSET: begin
          reg_rsp_o.rdata = src_addr_q;
        end

        DST_ADDR_OFFSET: begin
          reg_rsp_o.rdata = dst_addr_q;
        end

        LENGTH_OFFSET: begin
          reg_rsp_o.rdata = length_q;
        end

        INPUT_OFFSET: begin
          reg_rsp_o.rdata = input_q;
        end

        OUTPUT_OFFSET: begin
          reg_rsp_o.rdata = output_q;
        end

        LOGN_OFFSET: begin
          reg_rsp_o.rdata = logn_q;
        end

        DATA_INDEX_OFFSET: begin
          reg_rsp_o.rdata = data_index_q;
        end

        DATA_RDATA_OFFSET: begin
          if (mode_q == MODE_NTT_HLS) begin
            reg_rsp_o.rdata = hls_ntt_debug_rdata;
          end else if (mode_q == MODE_INTT_HLS) begin
            reg_rsp_o.rdata = hls_intt_debug_rdata;
          end else if (((mode_q == MODE_POINTWISE_MUL1024) || (mode_q == MODE_POINTWISE_MUL1024_MONTY) || (mode_q == MODE_POLY_SUB1024)) && (data_index_q & ~PW_IDX_MASK) == 32'h0) begin
            // Synchronous BRAM read (port A); data is one cycle older than the
            // current data_index_q, mirroring the 1-cycle read latency accepted
            // for the BRAM migration.
            reg_rsp_o.rdata = point_rdata_a;
          end else if (data_index_q[31:5] == 27'h0) begin
            reg_rsp_o.rdata = ntt_mem_q[data_index_q[4:0]];
          end else begin
            reg_rsp_o.rdata = 32'h0;
          end
        end

        default: begin
          reg_rsp_o.rdata = 32'h0;
        end
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // OBI data-window write path
  // --------------------------------------------------------------------------
  // Linear OBI data window:
  //   FALCON_START + 4*i -> obi_window_mem_q[i]
  //
  // The RAM is intentionally not reset entry-by-entry, because large memory
  // resets are not synthesis-friendly and caused Verilator issues. Software must
  // write locations before reading them.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      obi_last_wdata_q <= 32'h0;
      obi_word0_q      <= 32'h0;
      obi_word1_q      <= 32'h0;
      obi_word1024_q   <= 32'h0;
    end else begin
      if (obi_req_i.req && obi_req_i.we) begin
        // Memory write performed via the synchronous BRAM port A (obiwe_a),
        // so obi_window_mem_q has a single registered writer.
        obi_last_wdata_q <= obi_req_i.wdata;

        // Debug mirrors.
        if (obi_word_index == 11'd0) begin
          obi_word0_q <= obi_req_i.wdata;
        end else if (obi_word_index == 11'd1) begin
          obi_word1_q <= obi_req_i.wdata;
        end else if (obi_word_index == POINTWISE_MEM_N - 1) begin
          obi_word1024_q <= obi_req_i.wdata;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // OBI data-window access
  // --------------------------------------------------------------------------
  assign obi_gnt = obi_req_i.req;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      obi_rvalid_q <= 1'b0;
      obi_rdata_q  <= 32'h0;
    end else begin
      // OBI response phase:
      // respond to both reads and writes. Some masters wait for rvalid also
      // after stores, so write-only accesses must complete too.
      obi_rvalid_q <= obi_req_i.req;

      if (obi_req_i.req && !obi_req_i.we) begin
        // Registered BRAM port A read (obi_rdata_a) for the current address.
        obi_rdata_q <= obi_rdata_a;
      end
    end
  end

  assign obi_rsp_o = '{
    gnt: obi_gnt,
    rvalid: obi_rvalid_q,
    rdata: obi_rdata_q
  };

  assign done_int_o = done_q;

endmodule
