module single_channel_dma_test (
    input logic clk_i,
    input logic rst_ni,
    
    output fifo_req_done,
    input dma_fifo_pkg::fifo_req_t fifo_req_i,
    output dma_fifo_pkg::fifo_resp_t fifo_resp_o
);

  localparam RW_FIFO_DEPTH_W = 16;

  logic in_fifo_full;
  logic in_fifo_empty;
  logic in_fifo_pop;

  logic [31:0] in_fifo_data_out;
  fifo_v3 #(
      .DEPTH(RW_FIFO_DEPTH_W),
      .FALL_THROUGH(1'b1),
      .DATA_WIDTH(32)
  ) in_fifo_i (
      .clk_i(clk_i),
      .rst_ni,
      .flush_i(1'b0),
      .testmode_i(1'b0),
      .full_o(in_fifo_full),
      .empty_o(in_fifo_empty),
      .usage_o(),
      .data_i(fifo_req_i.data),
      .push_i(fifo_req_i.push),
      .data_o(in_fifo_data_out),
      .pop_i(in_fifo_pop)
  );

  assign fifo_resp_o.full = in_fifo_full;
  assign fifo_resp_o.alm_full = in_fifo_full;

  // FIFOs control
  always_ff @( clk_i ) begin : ping_pong_buffer
    if (!rst_ni) begin
      in_fifo_pop <= 1'b0;
    end else begin
        if (!in_fifo_empty && !out_fifo_full) begin
          in_fifo_pop <= 1'b1;
          out_fifo_push <= 1'b1;
        end else begin
          in_fifo_pop <= 1'b0;
          out_fifo_push <= 1'b0;
        end        
    end    
  end

  logic out_fifo_full;
  logic out_fifo_push;

  fifo_v3 #(
      .DEPTH(RW_FIFO_DEPTH_W),
      .FALL_THROUGH(1'b0),
      .DATA_WIDTH(32)
  ) out_fifo_i (
      .clk_i(clk_i),
      .rst_ni,
      .flush_i(1'b0),
      .testmode_i(1'b0),
      .full_o(out_fifo_full),
      .empty_o(fifo_resp_o.empty),
      .usage_o(),
      .data_i(in_fifo_data_out),
      .push_i(out_fifo_push),
      .data_o(fifo_resp_o.data),
      .pop_i(fifo_req_i.pop)
  );

    //assign hw_fifo_req_done = done;
    assign fifo_req_done = ~fifo_resp_o.empty;


endmodule
