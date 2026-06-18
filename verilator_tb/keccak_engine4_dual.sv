// keccak_engine4_dual -- 4-lane / 2-ALU permute engine (throughput build)
// -----------------------------------------------------------------------------
// Two keccak_engine2_dual instances run in parallel: each is a 2-way interleave
// (2 lanes share 1 ALU) built on ONE shared dual-lane RF (25 RAMB36).  Together:
//   4 independent permutes, 2 ALUs, 2 shared RFs = 50 RAMB36 -> FITS the xc7a35t.
// Throughput: each pair does 2 permutes in 916 cyc -> 4 permutes in 916 cyc =
// 229 cyc/permute = 4.00x vs a single serial permute (1828/4 cyc baseline).
// This is the real-RTL realisation of the previously-modelled "x2 ALU" row, and
// it fits the actual target part only because of the dual-lane RF densification.
//
// Host load/store addresses one of 4 lanes via sel[1:0] = {group, lane}:
//   group = which engine2_dual instance (ALU pair); lane = which lane in it.
// -----------------------------------------------------------------------------

module keccak_engine4_dual (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        start_i,
    output logic        busy_o,
    output logic        done_o,

    // load port (host inits each state while IDLE); sel_ld = {group, lane}
    input  logic        we_ld,
    input  logic [1:0]  sel_ld,
    input  logic [3:0]  waddr_ld,
    input  logic [2:0]  lane_ld,
    input  logic        hi_ld,
    input  logic [31:0] wdata_ld,

    // store-read port (host reads each state while IDLE); sel_st = {group, lane}
    input  logic [1:0]  sel_st,
    input  logic [3:0]  raddr_st,
    input  logic [2:0]  lane_st,
    input  logic        hi_st,
    input  logic        st_sel,
    output logic [31:0] rdata_st
);

  logic busy0, busy1, done0, done1;
  logic [31:0] rdata0, rdata1;

  // start both pairs together; per-group load/store enables from sel[1]
  logic we_ld0, we_ld1, st_sel0, st_sel1;
  assign we_ld0  = we_ld  & (sel_ld[1] == 1'b0);
  assign we_ld1  = we_ld  & (sel_ld[1] == 1'b1);
  assign st_sel0 = st_sel & (sel_st[1] == 1'b0);
  assign st_sel1 = st_sel & (sel_st[1] == 1'b1);

  keccak_engine2_dual g0 (
    .clk(clk), .rst_n(rst_n), .start_i(start_i), .busy_o(busy0), .done_o(done0),
    .we_ld(we_ld0), .eng_ld(sel_ld[0]), .waddr_ld(waddr_ld), .lane_ld(lane_ld),
    .hi_ld(hi_ld), .wdata_ld(wdata_ld),
    .eng_st(sel_st[0]), .raddr_st(raddr_st), .lane_st(lane_st), .hi_st(hi_st),
    .st_sel(st_sel0), .rdata_st(rdata0)
  );

  keccak_engine2_dual g1 (
    .clk(clk), .rst_n(rst_n), .start_i(start_i), .busy_o(busy1), .done_o(done1),
    .we_ld(we_ld1), .eng_ld(sel_ld[0]), .waddr_ld(waddr_ld), .lane_ld(lane_ld),
    .hi_ld(hi_ld), .wdata_ld(wdata_ld),
    .eng_st(sel_st[0]), .raddr_st(raddr_st), .lane_st(lane_st), .hi_st(hi_st),
    .st_sel(st_sel1), .rdata_st(rdata1)
  );

  assign busy_o   = busy0 | busy1;
  // both pairs are lock-step (identical 916-cycle schedule) -> done together
  assign done_o   = done0 & done1;
  assign rdata_st = sel_st[1] ? rdata1 : rdata0;

endmodule
