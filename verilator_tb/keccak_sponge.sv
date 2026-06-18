// keccak_sponge -- synthesizable whole-SHAKE-in-HW orchestrator (RVSLH option 4)
// -----------------------------------------------------------------------------
// Wraps the existing BRAM-backed SIMD register file + SIMD ALU and adds a small
// hardwired sequencer that runs the Keccak-f[1600] permutation (and, later,
// absorb/pad/squeeze) WITHOUT the CPU issuing one instruction per round-op.
// This is the "whole-SHAKE-in-HW" lever the pareto model assumes: it lets us
// MEASURE the permute cost and the absorb/squeeze orchestration cost instead of
// estimating them.
//
// MICRO-SEQUENCING vs the BRAM RF (synchronous, 1-cycle read latency):
//   each ALU round-op is driven in 2 phases:
//     READ  : present operand row addresses; at the clock edge the RF latches
//             rdata_*_o (= operand rows).
//     WRITE : the ALU computes combinationally from rdata_*_o; we_c writes the
//             320-bit result row back at the clock edge.
//   The operand-row addresses are held stable across both phases, so the
//   registered rdata_*_o stay valid through the WRITE edge. Result of op N is
//   visible to op N+1's READ (next edge) -- no extra bubble needed.
//
// One Keccak round = 19 ALU ops (the schedule proven in tb_simd_engine.cpp):
//   XOR3 t1<-{0,1,2}->5 ; XOR3 C<-{5,3,4}->6 ; THETAD D<-{6}->7 ;
//   5x XOR2 row_y<-{y,7}->y ; 5x RHOPI gather<-{0..4}->8+Y ;
//   5x CHI row_y<-{8+y}->y ; IOTA row0<-{0}+RC->0
//   -> 19 ops/round * 24 rounds * 2 cyc/op = 912 cyc + fill.
//
// State lives in SREG0..4 (rows), scratch in SREG5..12. The host loads the
// initial state through the passthrough load port while IDLE, pulses start_i,
// waits for done_o, then reads the state back through the passthrough store port.
// -----------------------------------------------------------------------------

module keccak_sponge (
    input  logic        clk,
    input  logic        rst_n,

    // control
    input  logic        start_i,     // 1-cycle pulse: run absorb(nrows)+permute
    input  logic [2:0]  nrows_i,     // # leading state rows to XOR with msg rows
                                     // SREG5+i (absorb); 0 = permute only
    output logic        busy_o,
    output logic        done_o,      // 1-cycle pulse when run completes

    // passthrough load port (host inits state while IDLE)
    input  logic        we_ld,
    input  logic [3:0]  waddr_ld,
    input  logic [2:0]  lane_ld,
    input  logic        hi_ld,
    input  logic [31:0] wdata_ld,

    // passthrough store-read port (host reads state while IDLE)
    input  logic [3:0]  raddr_st,
    input  logic [2:0]  lane_st,
    input  logic        hi_st,
    input  logic        st_sel,
    output logic [31:0] rdata_st
);

  // ---- Keccak round constants ----
  localparam logic [63:0] RC [24] = '{
    64'h0000000000000001, 64'h0000000000008082, 64'h800000000000808A, 64'h8000000080008000,
    64'h000000000000808B, 64'h0000000080000001, 64'h8000000080008081, 64'h8000000000008009,
    64'h000000000000008A, 64'h0000000000000088, 64'h0000000080008009, 64'h000000008000000A,
    64'h000000008000808B, 64'h800000000000008B, 64'h8000000000008089, 64'h8000000000008003,
    64'h8000000000008002, 64'h8000000000000080, 64'h000000000000800A, 64'h800000008000000A,
    64'h8000000080008081, 64'h8000000000008080, 64'h0000000080000001, 64'h8000000080008008
  };

  // ---- SIMD ALU op encodings (match cv32e40p_simd_alu / tb) ----
  localparam logic [2:0] OP_XOR3=3'd0, OP_XOR2=3'd1, OP_THETAD=3'd2,
                         OP_CHI=3'd3,  OP_IOTA=3'd4, OP_RHOPI=3'd5;

  // ---- round microcode: 19 ops. Fields decoded combinationally from opi. ----
  // We describe each op by (op, y, ra, rb, rc, rd, re, waddr, use_iota).
  logic [2:0] mc_op, mc_y;
  logic [3:0] mc_ra, mc_rb, mc_rc, mc_rd, mc_re, mc_w;
  logic       mc_iota;
  logic [4:0] opi;

  always_comb begin
    // defaults
    mc_op = OP_XOR3; mc_y = 3'd0;
    mc_ra = 4'd0; mc_rb = 4'd0; mc_rc = 4'd0; mc_rd = 4'd0; mc_re = 4'd0;
    mc_w = 4'd0; mc_iota = 1'b0;
    unique case (opi)
      5'd0:  begin mc_op=OP_XOR3;   mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2;                       mc_w=4'd5; end // t1=row0^row1^row2 ->5
      5'd1:  begin mc_op=OP_XOR3;   mc_ra=4'd5; mc_rb=4'd3; mc_rc=4'd4;                       mc_w=4'd6; end // C=t1^row3^row4  ->6
      5'd2:  begin mc_op=OP_THETAD; mc_ra=4'd6;                                               mc_w=4'd7; end // D=theta(C)      ->7
      5'd3:  begin mc_op=OP_XOR2;   mc_ra=4'd0; mc_rb=4'd7;                                   mc_w=4'd0; end // row0^=D
      5'd4:  begin mc_op=OP_XOR2;   mc_ra=4'd1; mc_rb=4'd7;                                   mc_w=4'd1; end
      5'd5:  begin mc_op=OP_XOR2;   mc_ra=4'd2; mc_rb=4'd7;                                   mc_w=4'd2; end
      5'd6:  begin mc_op=OP_XOR2;   mc_ra=4'd3; mc_rb=4'd7;                                   mc_w=4'd3; end
      5'd7:  begin mc_op=OP_XOR2;   mc_ra=4'd4; mc_rb=4'd7;                                   mc_w=4'd4; end
      5'd8:  begin mc_op=OP_RHOPI;  mc_y=3'd0; mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2; mc_rd=4'd3; mc_re=4'd4; mc_w=4'd8;  end
      5'd9:  begin mc_op=OP_RHOPI;  mc_y=3'd1; mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2; mc_rd=4'd3; mc_re=4'd4; mc_w=4'd9;  end
      5'd10: begin mc_op=OP_RHOPI;  mc_y=3'd2; mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2; mc_rd=4'd3; mc_re=4'd4; mc_w=4'd10; end
      5'd11: begin mc_op=OP_RHOPI;  mc_y=3'd3; mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2; mc_rd=4'd3; mc_re=4'd4; mc_w=4'd11; end
      5'd12: begin mc_op=OP_RHOPI;  mc_y=3'd4; mc_ra=4'd0; mc_rb=4'd1; mc_rc=4'd2; mc_rd=4'd3; mc_re=4'd4; mc_w=4'd12; end
      5'd13: begin mc_op=OP_CHI;    mc_ra=4'd8;                                                mc_w=4'd0; end // chi(gather0)->row0
      5'd14: begin mc_op=OP_CHI;    mc_ra=4'd9;                                                mc_w=4'd1; end
      5'd15: begin mc_op=OP_CHI;    mc_ra=4'd10;                                               mc_w=4'd2; end
      5'd16: begin mc_op=OP_CHI;    mc_ra=4'd11;                                               mc_w=4'd3; end
      5'd17: begin mc_op=OP_CHI;    mc_ra=4'd12;                                               mc_w=4'd4; end
      5'd18: begin mc_op=OP_IOTA;   mc_ra=4'd0;                                                mc_w=4'd0; mc_iota=1'b1; end
      default: ;
    endcase
  end

  // ---- FSM ----
  // S_ABS_* run the absorb XOR2 ops; S_READ/S_WRITE run the permute round-ops.
  typedef enum logic [2:0] { S_IDLE, S_ABS_READ, S_ABS_WRITE, S_READ, S_WRITE, S_DONE } state_e;
  state_e st;
  logic [4:0] round;        // 0..23
  logic [2:0] ai, nrows_q;  // absorb row index / count

  logic       fsm_we_c;
  logic [3:0] fsm_waddr_c;
  logic [3:0] r_a, r_b, r_c, r_d, r_e;
  logic [2:0] alu_op, alu_y;
  logic [63:0] alu_rconst;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st <= S_IDLE; opi <= 5'd0; round <= 5'd0; done_o <= 1'b0; ai <= 3'd0; nrows_q <= 3'd0;
    end else begin
      done_o <= 1'b0;
      unique case (st)
        S_IDLE:  if (start_i) begin
                   opi <= 5'd0; round <= 5'd0; ai <= 3'd0; nrows_q <= nrows_i;
                   st <= (nrows_i != 3'd0) ? S_ABS_READ : S_READ;
                 end
        S_ABS_READ:  st <= S_ABS_WRITE;               // absorb operands latched
        S_ABS_WRITE: begin                            // state_row ^= msg_row written
          if (ai == nrows_q - 3'd1) st <= S_READ;     // absorb done -> permute
          else begin ai <= ai + 3'd1; st <= S_ABS_READ; end
        end
        S_READ:  st <= S_WRITE;                       // operands latched this edge
        S_WRITE: begin                                // result written this edge
          if (opi == 5'd18) begin
            opi <= 5'd0;
            if (round == 5'd23) begin st <= S_DONE; end
            else begin round <= round + 5'd1; st <= S_READ; end
          end else begin
            opi <= opi + 5'd1; st <= S_READ;
          end
        end
        S_DONE:  begin done_o <= 1'b1; st <= S_IDLE; end
        default: st <= S_IDLE;
      endcase
    end
  end

  assign busy_o = (st != S_IDLE);

  // drive RF/ALU control: the FSM owns the compute ports while busy; the host
  // owns load/store while IDLE.
  always_comb begin
    if (st == S_ABS_READ || st == S_ABS_WRITE) begin
      // absorb: state_row[ai] ^= msg_row at SREG(5+ai)
      alu_op = OP_XOR2; alu_y = 3'd0;
      r_a = {1'b0, ai};            // state row ai (0..4)
      r_b = 4'd5 + {1'b0, ai};     // message row 5..8
      r_c = 4'd0; r_d = 4'd0; r_e = 4'd0;
      alu_rconst = 64'd0;
      fsm_waddr_c = {1'b0, ai};
      fsm_we_c = (st == S_ABS_WRITE);
    end else begin
      // permute: operand addresses + ALU op from the current microcode line;
      // stable through both READ and WRITE phases of an op.
      r_a = mc_ra; r_b = mc_rb; r_c = mc_rc; r_d = mc_rd; r_e = mc_re;
      alu_op = mc_op; alu_y = mc_y;
      alu_rconst = mc_iota ? RC[round] : 64'd0;
      fsm_waddr_c = mc_w;
      fsm_we_c = (st == S_WRITE);
    end
  end

  // ---- RF read-address mux: FSM operands while busy, store addr while IDLE ----
  logic [3:0] rf_ra;
  assign rf_ra = busy_o ? r_a : raddr_st;   // bank a doubles as store-read bank

  logic [319:0] da, db, dc, dd, de, res;

  cv32e40p_simd_rf rf (
    .clk_i(clk), .rst_ni(rst_n),
    .raddr_a_i(rf_ra), .raddr_b_i(r_b), .raddr_c_i(r_c), .raddr_d_i(r_d), .raddr_e_i(r_e),
    .rdata_a_o(da), .rdata_b_o(db), .rdata_c_o(dc), .rdata_d_o(dd), .rdata_e_o(de),
    .we_c_i(fsm_we_c), .waddr_c_i(fsm_waddr_c), .wdata_c_i(res),
    .we_ld_i(we_ld & ~busy_o), .waddr_ld_i(waddr_ld), .lane_ld_i(lane_ld), .hi_ld_i(hi_ld), .wdata_ld_i(wdata_ld),
    .raddr_st_i(raddr_st), .lane_st_i(lane_st), .hi_st_i(hi_st), .st_sel_i(st_sel & ~busy_o),
    .rdata_st_o(rdata_st)
  );

  cv32e40p_simd_alu alu (
    .op_i(alu_op), .rhopi_y_i(alu_y),
    .a_i(da), .b_i(db), .c_i(dc), .d_i(dd), .e_i(de),
    .round_const_i(alu_rconst), .r_o(res)
  );

endmodule
