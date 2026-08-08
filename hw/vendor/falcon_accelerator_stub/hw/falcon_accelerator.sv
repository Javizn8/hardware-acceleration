// SPDX-License-Identifier: Apache-2.0
//
// Falcon accelerator STUB for fast FPGA bitstream bring-up.
// Drop-in replacement exposing the exact same module name and interface as
// the full falcon_accelerator (see hw/vendor/falcon_accelerator).
//
// This version removes the two Vitis HLS NTT/iNTT IP wrappers and the large
// local memories (the dominant synthesis cost), leaving a tiny register +
// OBI data-window interface that completes every operation in a few cycles.
//
// Use it by pointing gr-heep.core at tfm:crypto:falcon_accelerator_stub.

module falcon_accelerator #(
  parameter int unsigned W = 32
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

  // Keep W used. Dummy path remains 32-bit.
  localparam logic [31:0] DATA_MASK = (W >= 32) ? 32'hFFFF_FFFF : ((32'h1 << W) - 1);

  // Keep OBI window entry storage small (single word) for fast synthesis.
  logic [31:0] obi_word_q;

  // Register map
  localparam logic [7:0] CONTROL_OFFSET = 8'h00;
  localparam logic [7:0] STATUS_OFFSET  = 8'h04;
  localparam logic [7:0] INPUT_OFFSET   = 8'h18;
  localparam logic [7:0] OUTPUT_OFFSET  = 8'h1C;

  // CONTROL/STATUS bits
  localparam int unsigned CONTROL_START_BIT = 0;
  localparam int unsigned CONTROL_CLEAR_BIT = 1;
  localparam int unsigned STATUS_DONE_BIT   = 0;
  localparam int unsigned STATUS_BUSY_BIT   = 1;

  logic [31:0] input_q;
  logic [31:0] output_q;
  logic        done_q;
  logic        busy_q;
  logic [3:0]  cycle_cnt_q;

  logic start_pulse;
  logic clear_pulse;

  assign reg_rsp_o.ready = 1'b1;

  assign start_pulse = reg_req_i.valid && reg_req_i.write &&
                       reg_req_i.addr[7:0] == CONTROL_OFFSET &&
                       reg_req_i.wdata[CONTROL_START_BIT];
  assign clear_pulse = reg_req_i.valid && reg_req_i.write &&
                       reg_req_i.addr[7:0] == CONTROL_OFFSET &&
                       reg_req_i.wdata[CONTROL_CLEAR_BIT];

  // --------------------------------------------------------------------------
  // Main FSM: registers + fixed-latency dummy completion
  // --------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      input_q     <= 32'h0;
      output_q    <= 32'h0;
      done_q      <= 1'b0;
      busy_q      <= 1'b0;
      cycle_cnt_q <= 4'h0;
    end else begin
      if (clear_pulse) begin
        done_q      <= 1'b0;
        busy_q      <= 1'b0;
        cycle_cnt_q <= 4'h0;
        output_q    <= 32'h0;
      end

      if (reg_req_i.valid && reg_req_i.write) begin
        if (reg_req_i.addr[7:0] == INPUT_OFFSET) begin
          input_q <= reg_req_i.wdata;
        end
      end

      if (start_pulse && !busy_q) begin
        busy_q      <= 1'b1;
        done_q      <= 1'b0;
        cycle_cnt_q <= 4'h0;
      end

      if (busy_q) begin
        cycle_cnt_q <= cycle_cnt_q + 4'h1;
        if (cycle_cnt_q == 4'd15) begin
          busy_q   <= 1'b0;
          done_q   <= 1'b1;
          output_q <= (input_q ^ 32'h5A5A_5A5A) & DATA_MASK;
        end
      end
    end
  end

  // --------------------------------------------------------------------------
  // Register read path
  // --------------------------------------------------------------------------
  always_comb begin
    reg_rsp_o.rdata = 32'h0;
    reg_rsp_o.error = 1'b0;

    if (reg_req_i.valid) begin
      unique case (reg_req_i.addr[7:0])
        STATUS_OFFSET: begin
          reg_rsp_o.rdata = (32'(done_q) << STATUS_DONE_BIT) |
                            (32'(busy_q) << STATUS_BUSY_BIT);
        end

        INPUT_OFFSET: begin
          reg_rsp_o.rdata = input_q;
        end

        OUTPUT_OFFSET: begin
          reg_rsp_o.rdata = output_q;
        end

        default: begin
          reg_rsp_o.rdata = 32'h0;
        end
      endcase
    end
  end

  // --------------------------------------------------------------------------
  // Debug-only OBI window (single word)
  // --------------------------------------------------------------------------
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      obi_word_q <= 32'h0;
    end else if (obi_req_i.req && obi_req_i.we) begin
      obi_word_q <= obi_req_i.wdata;
    end
  end

  assign obi_rsp_o = '{
    gnt:    obi_req_i.req,
    rvalid: obi_req_i.req,
    rdata:  obi_req_i.we ? 32'h0 : obi_word_q
  };

  assign done_int_o = done_q;

endmodule