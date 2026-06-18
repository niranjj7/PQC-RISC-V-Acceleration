// keccak_engine2 -- 2-way INTERLEAVED Keccak permute engine (RVSLH option 3)
// -----------------------------------------------------------------------------
// Breaks the serial-permute floor exposed by keccak_sponge.sv: with a single RF
// each dependent ALU op costs ~2 cycles (the BRAM RF's 1-cycle read latency
// leaves the ALU idle every other cycle).  Here TWO independent permutes (A in
// rf0, B in rf1) share ONE ALU, offset by one cycle: while A is in its read
// bubble, B's compute uses the ALU, and vice-versa.  The ALU is busy EVERY
// cycle -> ~1 cyc/op -> two 456-op permutes finish in ~914 cyc instead of
// 2*914 = 1828, i.e. ~2x permute throughput (effective ~457 cyc/permute).
//
// Composes with whole-SHAKE-in-HW (orthogonal lever): that one removes the
// sponge glue from the CPU; this one raises permute THROUGHPUT.  SLH-DSA has
// abundant independent hash calls (WOTS chains, FORS trees) to feed both lanes.
//
// Uses two instances of the UNMODIFIED production RF + the production ALU; no
// core RTL is touched.  Each permute working set is 13 regs (5 state + 8
// scratch), well within one 16-deep RF.
// -----------------------------------------------------------------------------

module keccak_engine2 (
    input  logic        clk,
    input  logic        rst_n,

    input  logic        start_i,     // 1-cycle pulse: run both permutes
    output logic        busy_o,
    output logic        done_o,      // 1-cycle pulse when BOTH permutes complete

    // load port (host inits each state while IDLE); eng_ld selects rf0/rf1
    input  logic        we_ld,
    input  logic        eng_ld,
    input  logic [3:0]  waddr_ld,
    input  logic [2:0]  lane_ld,
    input  logic        hi_ld,
    input  logic [31:0] wdata_ld,

    // store-read port (host reads each state while IDLE); eng_st selects rf0/rf1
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

  // ---- FSM ----
  // phase=0 : this cycle the ALU computes lane A (writes rf0) and presents B.
  // phase=1 : this cycle the ALU computes lane B (writes rf1) and presents A.
  typedef enum logic [1:0] { S_IDLE, S_FILL, S_RUN, S_DONE } state_e;
  state_e st;
  logic       phase;            // 0=A computes, 1=B computes
  logic [4:0] opiA, opiB;
  logic [4:0] rndA, rndB;
  logic       doneA, doneB;

  mc_t mcA, mcB;
  assign mcA = decode(opiA);
  assign mcB = decode(opiB);

  // advance helper applied at a lane's compute edge
  // (combinational "next" values, registered below)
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
        S_FILL: begin            // c1: only present A.op0 (rf0 read latched this edge)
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

  // ---- ALU operand / op mux (A on phase 0, B on phase 1) ----
  logic [319:0] a0,b0,c0,d0,e0, a1,b1,c1,d1,e1, res;
  logic [2:0]   alu_op, alu_y;
  logic [63:0]  alu_rc;
  always_comb begin
    if (phase == 1'b0) begin
      alu_op = mcA.op; alu_y = mcA.y; alu_rc = mcA.iota ? RC[rndA] : 64'd0;
    end else begin
      alu_op = mcB.op; alu_y = mcB.y; alu_rc = mcB.iota ? RC[rndB] : 64'd0;
    end
  end

  cv32e40p_simd_alu alu (
    .op_i(alu_op), .rhopi_y_i(alu_y),
    .a_i(phase ? a1 : a0), .b_i(phase ? b1 : b0), .c_i(phase ? c1 : c0),
    .d_i(phase ? d1 : d0), .e_i(phase ? e1 : e0),
    .round_const_i(alu_rc), .r_o(res)
  );

  // ---- write enables: lane A writes rf0 on phase 0, lane B writes rf1 on phase 1 ----
  logic weA, weB;
  assign weA = running && (phase == 1'b0) && !doneA;
  assign weB = running && (phase == 1'b1) && !doneB;

  // ---- load/store mux (host owns while IDLE) ----
  logic ld0, ld1;
  assign ld0 = we_ld & ~busy_o & (eng_ld == 1'b0);
  assign ld1 = we_ld & ~busy_o & (eng_ld == 1'b1);
  logic [31:0] st0, st1;
  assign rdata_st = eng_st ? st1 : st0;

  // rf0 read addresses: continuously driven by lane A's current microcode; the
  // host's store address overrides bank a while IDLE.
  logic [3:0] ra0; assign ra0 = busy_o ? mcA.ra : raddr_st;
  logic [3:0] ra1; assign ra1 = busy_o ? mcB.ra : raddr_st;

  cv32e40p_simd_rf rf0 (
    .clk_i(clk), .rst_ni(rst_n),
    .raddr_a_i(ra0), .raddr_b_i(mcA.rb), .raddr_c_i(mcA.rc), .raddr_d_i(mcA.rd), .raddr_e_i(mcA.re),
    .rdata_a_o(a0), .rdata_b_o(b0), .rdata_c_o(c0), .rdata_d_o(d0), .rdata_e_o(e0),
    .we_c_i(weA), .waddr_c_i(mcA.w), .wdata_c_i(res),
    .we_ld_i(ld0), .waddr_ld_i(waddr_ld), .lane_ld_i(lane_ld), .hi_ld_i(hi_ld), .wdata_ld_i(wdata_ld),
    .raddr_st_i(raddr_st), .lane_st_i(lane_st), .hi_st_i(hi_st),
    .st_sel_i(st_sel & ~busy_o & (eng_st == 1'b0)), .rdata_st_o(st0)
  );

  cv32e40p_simd_rf rf1 (
    .clk_i(clk), .rst_ni(rst_n),
    .raddr_a_i(ra1), .raddr_b_i(mcB.rb), .raddr_c_i(mcB.rc), .raddr_d_i(mcB.rd), .raddr_e_i(mcB.re),
    .rdata_a_o(a1), .rdata_b_o(b1), .rdata_c_o(c1), .rdata_d_o(d1), .rdata_e_o(e1),
    .we_c_i(weB), .waddr_c_i(mcB.w), .wdata_c_i(res),
    .we_ld_i(ld1), .waddr_ld_i(waddr_ld), .lane_ld_i(lane_ld), .hi_ld_i(hi_ld), .wdata_ld_i(wdata_ld),
    .raddr_st_i(raddr_st), .lane_st_i(lane_st), .hi_st_i(hi_st),
    .st_sel_i(st_sel & ~busy_o & (eng_st == 1'b1)), .rdata_st_o(st1)
  );

endmodule
