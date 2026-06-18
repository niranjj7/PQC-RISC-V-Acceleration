// keccak_engine2_dual -- 2-way INTERLEAVED permute, ONE shared dual-lane RF
// -----------------------------------------------------------------------------
// Same throughput as keccak_engine2 (two independent permutes share one ALU,
// offset by one cycle -> ALU busy every cycle -> ~458 cyc/permute) but built on
// a SINGLE cv32e40p_simd_rf_dual instead of two production RFs.
//
// Why it works: the two lanes already never read the RF in the same cycle (A's
// operands are fetched while B computes and vice versa).  So one set of 5 read
// banks is time-multiplexed by phase; the two lanes' 16-register windows are
// depth-packed (lane 0 -> rows 0..15, lane 1 -> rows 16..31) into the same banks.
// BRAM cost drops 50 -> 25 RAMB36 tiles (fits the xc7a35t with headroom).
//
// SCHEDULE (registered read = 1-cycle latency):
//   present the NEXT-computing lane's read addresses each cycle, so the data
//   that arrives next cycle belongs to the lane that computes then.
//     S_FILL          : present A op0   (A computes first, on the 1st RUN cycle)
//     S_RUN phase==0  : A computes (uses A operands fetched last cycle);
//                       present B's addresses for B's compute next cycle
//     S_RUN phase==1  : B computes; present A's addresses for next cycle
//   write region = computing lane (phase); read region = next lane -- they
//   differ, which is fine (independent addresses on the bank's two ports).
//
// Top-level interface is identical to keccak_engine2 (eng_ld/eng_st now select
// the lane window 0/1), so tb_engine2_dual reuses the same vectors.
// -----------------------------------------------------------------------------

module keccak_engine2_dual (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        start_i,     // 1-cycle pulse: run both permutes
    output logic        busy_o,
    output logic        done_o,      // 1-cycle pulse when BOTH permutes complete

    // load port (host inits each state while IDLE); eng_ld selects lane 0/1
    input  logic        we_ld,
    input  logic        eng_ld,
    input  logic [3:0]  waddr_ld,
    input  logic [2:0]  lane_ld,
    input  logic        hi_ld,
    input  logic [31:0] wdata_ld,

    // store-read port (host reads each state while IDLE); eng_st selects lane 0/1
    input  logic        eng_st,
    input  logic [3:0]  raddr_st,
    input  logic [2:0]  lane_st,
    input  logic        hi_st,
    input  logic        st_sel,
    output logic [31:0] rdata_st
);

  localparam logic [63:0] RC [24] = '{
    64'h0000000000000001, 64'h0000000000008082, 64'h800000000000808A, 64'h8000000080008000,
    64'h000000000000808B, 64'h0000000080000001, 64'h8000000080008081, 64'h8000000000008009,
    64'h000000000000008A, 64'h0000000000000088, 64'h0000000080008009, 64'h000000008000000A,
    64'h000000008000808B, 64'h800000000000008B, 64'h8000000000008089, 64'h8000000000008003,
    64'h8000000000008002, 64'h8000000000000080, 64'h000000000000800A, 64'h800000008000000A,
    64'h8000000080008081, 64'h8000000000008080, 64'h0000000080000001, 64'h8000000080008008
  };
  localparam logic [2:0] OP_XOR3=3'd0, OP_XOR2=3'd1, OP_THETAD=3'd2,
                         OP_CHI=3'd3,  OP_IOTA=3'd4, OP_RHOPI=3'd5;

  // ---- round microcode decode (shared by both lanes) ----
  typedef struct packed {
    logic [2:0] op, y;
    logic [3:0] ra, rb, rc, rd, re, w;
    logic       iota;
  } mc_t;

  function automatic mc_t decode(input logic [4:0] opi);
    mc_t m;
    m.op=OP_XOR3; m.y=3'd0; m.ra=4'd0; m.rb=4'd0; m.rc=4'd0; m.rd=4'd0; m.re=4'd0; m.w=4'd0; m.iota=1'b0;
    unique case (opi)
      5'd0:  begin m.op=OP_XOR3;   m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.w=4'd5; end
      5'd1:  begin m.op=OP_XOR3;   m.ra=4'd5; m.rb=4'd3; m.rc=4'd4; m.w=4'd6; end
      5'd2:  begin m.op=OP_THETAD; m.ra=4'd6;            m.w=4'd7; end
      5'd3:  begin m.op=OP_XOR2;   m.ra=4'd0; m.rb=4'd7; m.w=4'd0; end
      5'd4:  begin m.op=OP_XOR2;   m.ra=4'd1; m.rb=4'd7; m.w=4'd1; end
      5'd5:  begin m.op=OP_XOR2;   m.ra=4'd2; m.rb=4'd7; m.w=4'd2; end
      5'd6:  begin m.op=OP_XOR2;   m.ra=4'd3; m.rb=4'd7; m.w=4'd3; end
      5'd7:  begin m.op=OP_XOR2;   m.ra=4'd4; m.rb=4'd7; m.w=4'd4; end
      5'd8:  begin m.op=OP_RHOPI; m.y=3'd0; m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.rd=4'd3; m.re=4'd4; m.w=4'd8;  end
      5'd9:  begin m.op=OP_RHOPI; m.y=3'd1; m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.rd=4'd3; m.re=4'd4; m.w=4'd9;  end
      5'd10: begin m.op=OP_RHOPI; m.y=3'd2; m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.rd=4'd3; m.re=4'd4; m.w=4'd10; end
      5'd11: begin m.op=OP_RHOPI; m.y=3'd3; m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.rd=4'd3; m.re=4'd4; m.w=4'd11; end
      5'd12: begin m.op=OP_RHOPI; m.y=3'd4; m.ra=4'd0; m.rb=4'd1; m.rc=4'd2; m.rd=4'd3; m.re=4'd4; m.w=4'd12; end
      5'd13: begin m.op=OP_CHI;    m.ra=4'd8;  m.w=4'd0; end
      5'd14: begin m.op=OP_CHI;    m.ra=4'd9;  m.w=4'd1; end
      5'd15: begin m.op=OP_CHI;    m.ra=4'd10; m.w=4'd2; end
      5'd16: begin m.op=OP_CHI;    m.ra=4'd11; m.w=4'd3; end
      5'd17: begin m.op=OP_CHI;    m.ra=4'd12; m.w=4'd4; end
      5'd18: begin m.op=OP_IOTA;   m.ra=4'd0;  m.w=4'd0; m.iota=1'b1; end
      default: ;
    endcase
    return m;
  endfunction

  // ---- FSM (identical evolution to keccak_engine2) ----
  typedef enum logic [1:0] { S_IDLE, S_FILL, S_RUN, S_DONE } state_e;
  state_e st;
  logic       phase;            // 0 = lane A computes this cycle, 1 = lane B
  logic [4:0] opiA, opiB;
  logic [4:0] rndA, rndB;
  logic       doneA, doneB;

  mc_t mcA, mcB;
  assign mcA = decode(opiA);
  assign mcB = decode(opiB);

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE; phase <= 1'b0; done_o <= 1'b0;
      opiA <= 5'd0; opiB <= 5'd0; rndA <= 5'd0; rndB <= 5'd0; doneA <= 1'b0; doneB <= 1'b0;
    end else begin
      done_o <= 1'b0;
      unique case (st)
        S_IDLE: if (start_i) begin
          st <= S_FILL; phase <= 1'b0;
          opiA <= 5'd0; opiB <= 5'd0; rndA <= 5'd0; rndB <= 5'd0; doneA <= 1'b0; doneB <= 1'b0;
        end
        S_FILL: begin            // present A.op0; A computes on the first RUN cycle
          st <= S_RUN; phase <= 1'b0;
        end
        S_RUN: begin
          if (phase == 1'b0) begin                 // A computes now; advance A
            if (!doneA) begin
              if (opiA == 5'd18) begin
                opiA <= 5'd0;
                if (rndA == 5'd23) doneA <= 1'b1; else rndA <= rndA + 5'd1;
              end else opiA <= opiA + 5'd1;
            end
          end else begin                           // B computes now; advance B
            if (!doneB) begin
              if (opiB == 5'd18) begin
                opiB <= 5'd0;
                if (rndB == 5'd23) doneB <= 1'b1; else rndB <= rndB + 5'd1;
              end else opiB <= opiB + 5'd1;
            end
          end
          phase <= ~phase;
          if (doneA && doneB) st <= S_DONE;
        end
        S_DONE: begin done_o <= 1'b1; st <= S_IDLE; end
        default: st <= S_IDLE;
      endcase
    end
  end

  assign busy_o = (st != S_IDLE);
  logic running; assign running = (st == S_RUN);

  // ---- computing-lane microcode (drives ALU + the compute write this cycle) ----
  mc_t mc_cmp;
  assign mc_cmp = (phase == 1'b0) ? mcA : mcB;

  // ---- next-lane read presentation (registered read -> ready next cycle) ----
  //   FILL: present A op0;  RUN phase0: present B;  RUN phase1: present A.
  logic rd_lane;
  mc_t  mc_rd;
  always_comb begin
    if (st == S_FILL) begin rd_lane = 1'b0; mc_rd = mcA; end
    else if (phase == 1'b0) begin rd_lane = 1'b1; mc_rd = mcB; end
    else begin rd_lane = 1'b0; mc_rd = mcA; end
  end

  // ---- ALU (operands = the registered read latched last cycle) ----
  logic [319:0] qa,qb,qc,qd,qe, res;
  logic [2:0]   alu_op, alu_y;
  logic [63:0]  alu_rc;
  always_comb begin
    alu_op = mc_cmp.op;
    alu_y  = mc_cmp.y;
    alu_rc = mc_cmp.iota ? (phase == 1'b0 ? RC[rndA] : RC[rndB]) : 64'd0;
  end

  cv32e40p_simd_alu alu (
    .op_i(alu_op), .rhopi_y_i(alu_y),
    .a_i(qa), .b_i(qb), .c_i(qc), .d_i(qd), .e_i(qe),
    .round_const_i(alu_rc), .r_o(res)
  );

  // ---- compute write (computing lane = phase) ----
  logic we_c;
  assign we_c = running && ((phase == 1'b0) ? !doneA : !doneB);

  // ---- host load/store (owns the RF while IDLE) ----
  logic ld_we;  assign ld_we = we_ld & ~busy_o;
  logic st_en;  assign st_en = st_sel & ~busy_o;

  // read addresses presented this cycle = next-computing lane's microcode
  logic [3:0] raa; assign raa = busy_o ? mc_rd.ra : raddr_st;

  cv32e40p_simd_rf_dual rf (
    .clk_i(clk), .rst_ni(rst_n),
    .rd_lane_i(rd_lane),
    .raddr_a_i(raa), .raddr_b_i(mc_rd.rb), .raddr_c_i(mc_rd.rc),
    .raddr_d_i(mc_rd.rd), .raddr_e_i(mc_rd.re),
    .rdata_a_o(qa), .rdata_b_o(qb), .rdata_c_o(qc), .rdata_d_o(qd), .rdata_e_o(qe),
    .we_c_i(we_c), .wr_lane_i(phase), .waddr_c_i(mc_cmp.w), .wdata_c_i(res),
    .we_ld_i(ld_we), .ld_lane_i(eng_ld), .waddr_ld_i(waddr_ld),
    .lane_ld_i(lane_ld), .hi_ld_i(hi_ld), .wdata_ld_i(wdata_ld),
    .st_sel_i(st_en), .st_lane_i(eng_st), .raddr_st_i(raddr_st),
    .lane_st_i(lane_st), .hi_st_i(hi_st), .rdata_st_o(rdata_st)
  );

endmodule
