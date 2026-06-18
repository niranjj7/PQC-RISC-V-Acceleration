module cv32e40p_fp_wrapper #(
    parameter FPU_ADDMUL_LAT = 0,
    parameter FPU_OTHERS_LAT = 0
)(
    input  logic        clk_i,
    input  logic        rst_ni,
    input  logic        apu_req_i,
    output logic        apu_gnt_o,
    input  logic [31:0] apu_operands_i [2:0],
    input  logic [5:0]  apu_op_i,
    input  logic [14:0] apu_flags_i,
    output logic        apu_rvalid_o,
    output logic [31:0] apu_rdata_o,
    output logic [4:0]  apu_rflags_o
);
  assign apu_gnt_o    = 1'b0;
  assign apu_rvalid_o = 1'b0;
  assign apu_rdata_o  = 32'h0;
  assign apu_rflags_o = 5'h0;
endmodule
