// Test-only wrapper: wires the SIMD register file to the SIMD ALU so the whole
// SIMD engine (load -> compute rounds -> store) can be unit-tested.
module simd_engine_top (
    input  logic        clk,
    input  logic        rst_n,
    input  logic [2:0]  op,
    input  logic [2:0]  yidx,
    input  logic [3:0]  ra, rb, rc, rd, re,
    input  logic [63:0] rconst,
    input  logic        we_c,
    input  logic [3:0]  waddr_c,
    // load port
    input  logic        we_ld,
    input  logic [3:0]  waddr_ld,
    input  logic [2:0]  lane_ld,
    input  logic        hi_ld,
    input  logic [31:0] wdata_ld,
    // store read port
    input  logic [3:0]  raddr_st,
    input  logic [2:0]  lane_st,
    input  logic        hi_st,
    input  logic        st_sel,    // 1 = drive bank a with store addr (BRAM RF)
    output logic [31:0] rdata_st
);
  logic [319:0] da, db, dc, dd, de, res;

  cv32e40p_simd_rf rf (
    .clk_i(clk), .rst_ni(rst_n),
    .raddr_a_i(ra), .raddr_b_i(rb), .raddr_c_i(rc), .raddr_d_i(rd), .raddr_e_i(re),
    .rdata_a_o(da), .rdata_b_o(db), .rdata_c_o(dc), .rdata_d_o(dd), .rdata_e_o(de),
    .we_c_i(we_c), .waddr_c_i(waddr_c), .wdata_c_i(res),
    .we_ld_i(we_ld), .waddr_ld_i(waddr_ld), .lane_ld_i(lane_ld), .hi_ld_i(hi_ld), .wdata_ld_i(wdata_ld),
    .raddr_st_i(raddr_st), .lane_st_i(lane_st), .hi_st_i(hi_st), .st_sel_i(st_sel), .rdata_st_o(rdata_st)
  );

  cv32e40p_simd_alu alu (
    .op_i(op), .rhopi_y_i(yidx),
    .a_i(da), .b_i(db), .c_i(dc), .d_i(dd), .e_i(de),
    .round_const_i(rconst), .r_o(res)
  );
endmodule
