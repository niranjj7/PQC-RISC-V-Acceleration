// RVSLH SIMD ALU  (corrected, true 320-bit / 5-lane datapath)
// -----------------------------------------------------------------------------
// Operates on full Keccak rows: a row is 5 lanes x 64 bits = 320 bits.
// Lane index j == Keccak column x; the SIMD register holding the row == row y,
// so lane j of operand "row y" is the state element s[x=j][y].
//
// Verified bit-exactly against the C reference model (simd_model.c): the
// sequence XOR3/XOR2/THETA_D/RHOPI/CHI/IOTA reproduces Keccak-f[1600].
//
//   SIMD_XOR3   r[j] = a[j] ^ b[j] ^ c[j]
//   SIMD_XOR2   r[j] = a[j] ^ b[j]
//   SIMD_THETAD r[j] = a[(j+4)%5] ^ rot64(a[(j+1)%5], 1)      (a = C vector)
//   SIMD_CHI    r[j] = a[j] ^ ((~a[(j+1)%5]) & a[(j+2)%5])
//   SIMD_IOTA   r[0] = a[0] ^ round_const,  r[j>0] = a[j]
//   SIMD_RHOPI  r[X] = rot64( src_row[X].lane[(X+3Y)%5], R[(X+3Y)%5][X] )
//               where the five source rows are {a,b,c,d,e} = rows 0..4 and Y is
//               the destination-row index (rhopi_y_i).
// -----------------------------------------------------------------------------

module cv32e40p_simd_alu
  import cv32e40p_pkg::*;
(
    input  logic [2:0]   op_i,         // SIMD operation (funct3)
    input  logic [2:0]   rhopi_y_i,    // destination row index for RHOPI (0..4)

    // Five 320-bit row operands.  Most ops use a/b/c; RHOPI uses all five as
    // source rows 0..4.
    input  logic [319:0] a_i,
    input  logic [319:0] b_i,
    input  logic [319:0] c_i,
    input  logic [319:0] d_i,
    input  logic [319:0] e_i,

    input  logic [63:0]  round_const_i, // iota round constant

    output logic [319:0] r_o            // 320-bit result row
);

  // rho offset table R[col x][row y] (constant)
  // index [x][y]
  localparam logic [5:0] ROFF [5][5] = '{
    '{6'd0 ,6'd36,6'd3 ,6'd41,6'd18},
    '{6'd1 ,6'd44,6'd10,6'd45,6'd2 },
    '{6'd62,6'd6 ,6'd43,6'd15,6'd61},
    '{6'd28,6'd55,6'd25,6'd21,6'd56},
    '{6'd27,6'd20,6'd39,6'd8 ,6'd14}
  };

  function automatic logic [63:0] rot64(input logic [63:0] x, input logic [5:0] n);
    rot64 = (n == 6'd0) ? x : ((x << n) | (x >> (7'd64 - n)));
  endfunction

  // unpack operands into per-lane arrays
  logic [63:0] a [5], b [5], c [5];
  logic [63:0] src [5][5];   // src[row][col] for RHOPI
  logic [63:0] r   [5];
  integer j;

  always_comb begin
    for (j = 0; j < 5; j++) begin
      a[j] = a_i[j*64 +: 64];
      b[j] = b_i[j*64 +: 64];
      c[j] = c_i[j*64 +: 64];
      src[0][j] = a_i[j*64 +: 64];
      src[1][j] = b_i[j*64 +: 64];
      src[2][j] = c_i[j*64 +: 64];
      src[3][j] = d_i[j*64 +: 64];
      src[4][j] = e_i[j*64 +: 64];
    end

    // default
    for (j = 0; j < 5; j++) r[j] = a[j];

    unique case (op_i)
      SIMD_XOR3: for (j = 0; j < 5; j++) r[j] = a[j] ^ b[j] ^ c[j];

      SIMD_XOR2: for (j = 0; j < 5; j++) r[j] = a[j] ^ b[j];

      SIMD_THETAD:
        for (j = 0; j < 5; j++)
          r[j] = a[(j+4)%5] ^ rot64(a[(j+1)%5], 6'd1);

      SIMD_CHI:
        for (j = 0; j < 5; j++)
          r[j] = a[j] ^ ((~a[(j+1)%5]) & a[(j+2)%5]);

      SIMD_IOTA: begin
        for (j = 0; j < 5; j++) r[j] = a[j];
        r[0] = a[0] ^ round_const_i;
      end

      SIMD_RHOPI:
        // For each destination column X(=j), take lane (X+3Y)%5 of source row X
        // and rotate by R[(X+3Y)%5][X].
        for (j = 0; j < 5; j++)
          r[j] = rot64(src[j][(j + 3*rhopi_y_i) % 5],
                       ROFF[(j + 3*rhopi_y_i) % 5][j]);

      default: for (j = 0; j < 5; j++) r[j] = a[j];
    endcase
  end

  // pack result
  always_comb
    for (int k = 0; k < 5; k++) r_o[k*64 +: 64] = r[k];

endmodule
