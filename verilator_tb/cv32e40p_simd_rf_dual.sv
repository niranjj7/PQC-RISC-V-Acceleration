// RVSLH dual-lane SIMD Register File -- BRAM-backed, two lanes in ONE bank set
// -----------------------------------------------------------------------------
// Densification of cv32e40p_simd_rf for the interleaved permute engine.
//
// The production RF stores 16 x 320-bit registers in FIVE replicated BRAM banks
// (one per read port a..e), each 320 bits wide -> 5 ports x 5 RAMB36 tiles (320
// / 72) = 25 tiles, but the depth (16 of 512 rows) is ~3% utilised.  The 2-way
// engine (keccak_engine2) used TWO whole RFs (50 tiles = the entire xc7a35t).
//
// KEY OBSERVATION: under the 2-way interleave the two lanes never read in the
// SAME cycle -- lane A's operands are fetched while lane B computes and vice
// versa.  So ONE set of 5 read banks can serve BOTH lanes if we time-multiplex
// the read address by phase and depth-pack the two register windows:
//     physical address = { lane, reg[3:0] }   (depth 32, addr 5 bits)
//     lane 0 -> rows  0..15      lane 1 -> rows 16..31
// Each bank stays a simple-dual-port (one write + one independent-address read),
// exactly like the production RF, so BRAM inference is unchanged: still 25
// RAMB36 tiles -- now serving TWO lanes instead of one.  ~2x denser; the 2-way
// engine drops from 50 to 25 tiles and fits the xc7a35t with headroom.
//
// READ TIMING is identical to the production RF: synchronous, data valid the
// cycle AFTER the address is presented.  The engine presents the NEXT-computing
// lane's read addresses each cycle (rd_lane_i), so the registered output that
// arrives next cycle belongs to the lane that computes then.
//
// WRITES (one per cycle): compute write (full 320-bit row to {wr_lane,waddr_c})
// or host load write (32 bits into one lane/half of {ld_lane,waddr_ld}).  The
// write region (wr_lane) and the read region (rd_lane) differ every compute
// cycle, which is fine -- they are independent addresses on the bank's two
// ports (no read-during-write to the same address).
// -----------------------------------------------------------------------------

module cv32e40p_simd_rf_dual (
    input  logic        clk_i,
    input  logic        rst_ni,

    // ---- read port: one lane's 5 x 320-bit operands (valid next cycle) ----
    input  logic         rd_lane_i,    // which lane window to read this cycle
    input  logic [3:0]   raddr_a_i,
    input  logic [3:0]   raddr_b_i,
    input  logic [3:0]   raddr_c_i,
    input  logic [3:0]   raddr_d_i,
    input  logic [3:0]   raddr_e_i,
    output logic [319:0] rdata_a_o,
    output logic [319:0] rdata_b_o,
    output logic [319:0] rdata_c_o,
    output logic [319:0] rdata_d_o,
    output logic [319:0] rdata_e_o,

    // ---- 320-bit compute write port ----
    input  logic         we_c_i,
    input  logic         wr_lane_i,    // which lane window to write
    input  logic [3:0]   waddr_c_i,
    input  logic [319:0] wdata_c_i,

    // ---- 32-bit host load write port (one half of one lane of one reg) ----
    input  logic         we_ld_i,
    input  logic         ld_lane_i,    // which lane window the host loads
    input  logic [3:0]   waddr_ld_i,
    input  logic [2:0]   lane_ld_i,    // Keccak lane 0..4 (within the 320-bit row)
    input  logic         hi_ld_i,      // 1 = high 32 bits of the 64-bit Keccak lane
    input  logic [31:0]  wdata_ld_i,

    // ---- 32-bit host store read port (synchronous, reuses bank a) ----
    input  logic         st_sel_i,     // 1 = drive bank a with the store address
    input  logic         st_lane_i,    // which lane window the host reads
    input  logic [3:0]   raddr_st_i,
    input  logic [2:0]   lane_st_i,
    input  logic         hi_st_i,
    output logic [31:0]  rdata_st_o
);

  // ---- unified single write port (compute and load are mutually exclusive) ----
  logic        w_lane;
  logic [3:0]  w_reg;
  logic [319:0] wdata;
  logic [39:0]  wbyte;               // one enable per byte of the 320-bit word

  // bit offset of the 32-bit load field within the 320-bit word (lane*64)
  logic [8:0]  ld_off;
  assign ld_off = {lane_ld_i, 6'd0} | (hi_ld_i ? 9'd32 : 9'd0);

  always_comb begin
    w_lane = we_c_i ? wr_lane_i : ld_lane_i;
    w_reg  = we_c_i ? waddr_c_i : waddr_ld_i;
    wdata  = wdata_c_i;                      // default: compute data
    wbyte  = '0;
    if (we_c_i) begin
      wbyte = {40{1'b1}};                    // full-row write: all 40 bytes
    end else if (we_ld_i) begin
      wdata[ld_off +: 32] = wdata_ld_i;
      wbyte[(ld_off >> 3) +: 4] = 4'hF;      // 4 bytes enabled
    end
  end

  logic [4:0] waddr_phys;
  assign waddr_phys = {w_lane, w_reg};       // depth-32 physical write address

  // ---- per-read-port BRAM bank (replicated; identical writes), depth 32 ----
  // bank a multiplexes the host store address while st_sel_i is asserted.
  logic [4:0] ra_a, ra_b, ra_c, ra_d, ra_e;
  assign ra_a = st_sel_i ? {st_lane_i, raddr_st_i} : {rd_lane_i, raddr_a_i};
  assign ra_b = {rd_lane_i, raddr_b_i};
  assign ra_c = {rd_lane_i, raddr_c_i};
  assign ra_d = {rd_lane_i, raddr_d_i};
  assign ra_e = {rd_lane_i, raddr_e_i};

  (* ram_style = "block" *) logic [319:0] mem_a [32];
  (* ram_style = "block" *) logic [319:0] mem_b [32];
  (* ram_style = "block" *) logic [319:0] mem_c [32];
  (* ram_style = "block" *) logic [319:0] mem_d [32];
  (* ram_style = "block" *) logic [319:0] mem_e [32];

  integer b;
  always_ff @(posedge clk_i) begin
    for (b = 0; b < 40; b++) if (wbyte[b]) begin
      mem_a[waddr_phys][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_b[waddr_phys][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_c[waddr_phys][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_d[waddr_phys][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_e[waddr_phys][b*8 +: 8] <= wdata[b*8 +: 8];
    end
    rdata_a_o <= mem_a[ra_a];
    rdata_b_o <= mem_b[ra_b];
    rdata_c_o <= mem_c[ra_c];
    rdata_d_o <= mem_d[ra_d];
    rdata_e_o <= mem_e[ra_e];
  end

  // ---- 32-bit store read: extract addressed lane/half from bank a output ----
  logic [8:0] st_off_q;
  always_ff @(posedge clk_i)
    st_off_q <= {lane_st_i, 6'd0} | (hi_st_i ? 9'd32 : 9'd0);

  assign rdata_st_o = rdata_a_o[st_off_q +: 32];

endmodule
