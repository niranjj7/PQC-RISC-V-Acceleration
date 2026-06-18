package fpnew_pkg;
  typedef logic [2:0] roundmode_e;
  typedef logic [2:0] operation_e;
  typedef logic [2:0] fp_format_e;
  typedef logic [2:0] int_format_e;
  typedef logic [2:0] opgroup_e;
  typedef struct packed { logic [31:0] placeholder; } fp_enc_t;
  typedef struct packed { logic AnyExc; } status_t;
endpackage
