// RVSLH SIMD Register File  -- BRAM-backed, replicated multi-port
// -----------------------------------------------------------------------------
// 16 SIMD registers, each a full Keccak row = 5 lanes x 64 bits = 320 bits.
//
// Area/timing rework (2026-06-05): the previous version stored the file in
// 5*16*64 = 5120 fabric flops and built FIVE combinational 320-bit 16:1 read
// muxes (~11k LUT total, the dominant area/congestion source).  This version
// maps the storage to block RAM: one (* ram_style="block" *) bank PER read
// port (banks a..e, all written identically), each with a SYNCHRONOUS
// registered read.  The address-decode (16:1 mux) now lives inside the BRAM,
// removing the LUT muxes and the storage flops.
//
// READ TIMING: reads are now synchronous -- rdata_*_o reflect the address that
// was present at the PREVIOUS clock edge.  The id_stage holds a SIMD read-op in
// ID for one extra cycle (simd_wait) so the data is valid before it is used;
// the address (from the held ID instruction) is stable across those cycles, so
// no read-enable gating is required.  The store port reuses bank a (an s2g op
// performs no compute read, so port a is free).
//
// WRITES (one per cycle; compute and load are mutually exclusive instructions):
//   * compute write : full 320 bits to waddr_c.
//   * load write    : 32 bits into one half of one lane of waddr_ld.
// Implemented as a single byte-write-enabled port replicated across all banks.
// -----------------------------------------------------------------------------

module cv32e40p_simd_rf (
    input  logic        clk_i,
    input  logic        rst_ni,

    // ---- 5 x 320-bit synchronous read ports (data valid next cycle) ----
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
    input  logic [3:0]   waddr_c_i,
    input  logic [319:0] wdata_c_i,

    // ---- 32-bit memory-load write port (one half of one lane) ----
    input  logic         we_ld_i,
    input  logic [3:0]   waddr_ld_i,
    input  logic [2:0]   lane_ld_i,   // 0..4
    input  logic         hi_ld_i,     // 1 = high 32 bits of the lane
    input  logic [31:0]  wdata_ld_i,

    // ---- 32-bit memory-store read port (synchronous, reuses bank a) ----
    input  logic [3:0]   raddr_st_i,
    input  logic [2:0]   lane_st_i,
    input  logic         hi_st_i,
    input  logic         st_sel_i,    // 1 = drive bank a with the store address
    output logic [31:0]  rdata_st_o
);

  // ---- unified single write port (compute and load are mutually exclusive) ----
  // Build a 320-bit write-data word and a per-byte (40 bytes) write-enable mask.
  logic [3:0]   waddr;
  logic [319:0] wdata;
  logic [39:0]  wbyte;           // one enable per byte of the 320-bit word

  // bit offset of the 32-bit load field within the 320-bit word
  // (lane*64 == lane<<6; keep it a shift so no DSP is inferred)
  logic [8:0]   ld_off;
  assign ld_off = {lane_ld_i, 6'd0} | (hi_ld_i ? 9'd32 : 9'd0);

  always_comb begin
    waddr = we_c_i ? waddr_c_i : waddr_ld_i;
    wdata = wdata_c_i;                       // default: compute data
    wbyte = '0;
    if (we_c_i) begin
      wbyte = {40{1'b1}};                    // full-row write: all 40 bytes
    end else if (we_ld_i) begin
      // place the 32-bit load datum at its lane/half offset
      wdata[ld_off +: 32] = wdata_ld_i;
      wbyte[(ld_off >> 3) +: 4] = 4'hF;      // 4 bytes enabled
    end
  end

  // ---- per-read-port BRAM bank (replicated; identical writes) ----
  // The store port multiplexes its address onto bank a.
  logic [3:0] raddr_a_mux;
  assign raddr_a_mux = st_sel_i ? raddr_st_i : raddr_a_i;

  // banks declared as block RAM
  (* ram_style = "block" *) logic [319:0] mem_a [16];
  (* ram_style = "block" *) logic [319:0] mem_b [16];
  (* ram_style = "block" *) logic [319:0] mem_c [16];
  (* ram_style = "block" *) logic [319:0] mem_d [16];
  (* ram_style = "block" *) logic [319:0] mem_e [16];

  // synchronous write (byte-enabled) + synchronous read, per bank
  // (a generate-free explicit unroll keeps the BRAM inference straightforward)
  integer b;
  always_ff @(posedge clk_i) begin
    for (b = 0; b < 40; b++) if (wbyte[b]) begin
      mem_a[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_b[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_c[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_d[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
      mem_e[waddr][b*8 +: 8] <= wdata[b*8 +: 8];
    end
    rdata_a_o <= mem_a[raddr_a_mux];
    rdata_b_o <= mem_b[raddr_b_i];
    rdata_c_o <= mem_c[raddr_c_i];
    rdata_d_o <= mem_d[raddr_d_i];
    rdata_e_o <= mem_e[raddr_e_i];
  end

  // ---- 32-bit store read: extract the addressed lane/half from bank a out ----
  logic [8:0] st_off_q;
  always_ff @(posedge clk_i)
    st_off_q <= {lane_st_i, 6'd0} | (hi_st_i ? 9'd32 : 9'd0);

  assign rdata_st_o = rdata_a_o[st_off_q +: 32];

endmodule
