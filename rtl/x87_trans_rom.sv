// ============================================================================
// x87_trans_rom.sv — Exact Q0.80 CORDIC atan(2^-i) & BKM log2(1+2^-(i+1)) ROM
// Auto-generated from 130-digit Decimal arithmetic (<= 0.31 ULP64 accuracy!).
// ============================================================================
module x87_trans_rom (
  input  logic        clk,
  input  logic [6:0]  addr,
  output logic [79:0] atan_q,
  output logic [79:0] log2p_q
);
  logic [79:0] atan_c, log2p_c;
  always_comb begin
    case (addr)
      7'd 0: begin atan_c = 80'hc90fdaa22168c234c4c6; log2p_c = 80'h95c01a39fbd6879fa00b; end
      7'd 1: begin atan_c = 80'h76b19c1586ed3da2b7f2; log2p_c = 80'h5269e12f346e2bf924b0; end
      7'd 2: begin atan_c = 80'h3eb6ebf25901bac55b72; log2p_c = 80'h2b803473f7ad0f3f4016; end
      7'd 3: begin atan_c = 80'h1fd5ba9aac2f6dc65913; log2p_c = 80'h1663f6fac913167ccc54; end
      7'd 4: begin atan_c = 80'h0ffaaddb967ef4e36cb2; log2p_c = 80'h0b5d69bac77ec3989b03; end
      7'd 5: begin atan_c = 80'h07ff556eea5d892a13bd; log2p_c = 80'h05b9e5a170b48a629b8a; end
      7'd 6: begin atan_c = 80'h03ffeaab776e5356ef9e; log2p_c = 80'h02dfca16dde10a2ff1c7; end
      7'd 7: begin atan_c = 80'h01fffd555bbba972d00c; log2p_c = 80'h01709c46d7aac774ad9c; end
      7'd 8: begin atan_c = 80'h00ffffaaaaddddb94bb1; log2p_c = 80'h00b87c1ff853ab2631d4; end
      7'd 9: begin atan_c = 80'h007ffff55556eeeea5ca; log2p_c = 80'h005c4994dd0fd1507ea8; end
      7'd10: begin atan_c = 80'h003ffffeaaaab77776e5; log2p_c = 80'h002e27ac5ef2af8615ea; end
      7'd11: begin atan_c = 80'h001fffffd55555bbbbbb; log2p_c = 80'h0017148ec2a1bfc88e11; end
      7'd12: begin atan_c = 80'h000ffffffaaaaaadddde; log2p_c = 80'h000b8a7588fd29b1baa4; end
      7'd13: begin atan_c = 80'h0007ffffff5555556eef; log2p_c = 80'h0005c5464ec5f4d74ca3; end
      7'd14: begin atan_c = 80'h0003ffffffeaaaaaab77; log2p_c = 80'h0002e2a60a005c95c8ce; end
      7'd15: begin atan_c = 80'h0001fffffffd5555555c; log2p_c = 80'h00017153bda8f822507c; end
      7'd16: begin atan_c = 80'h0000ffffffffaaaaaaab; log2p_c = 80'h0000b8aa0cfedcb118df; end
      7'd17: begin atan_c = 80'h00007ffffffff5555555; log2p_c = 80'h00005c55120a0c45d2de; end
      7'd18: begin atan_c = 80'h00003ffffffffeaaaaab; log2p_c = 80'h00002e2a8be7ae56e4cd; end
      7'd19: begin atan_c = 80'h00001fffffffffd55555; log2p_c = 80'h0000171546ac814f867d; end
      7'd20: begin atan_c = 80'h00000ffffffffffaaaab; log2p_c = 80'h00000b8aa3846b33aaed; end
      7'd21: begin atan_c = 80'h000007ffffffffff5555; log2p_c = 80'h000005c551cdc03d2bb7; end
      7'd22: begin atan_c = 80'h000003ffffffffffeaab; log2p_c = 80'h000002e2a8e9c2c776f6; end
      7'd23: begin atan_c = 80'h000001fffffffffffd55; log2p_c = 80'h0000017154759a0df533; end
      7'd24: begin atan_c = 80'h000000ffffffffffffab; log2p_c = 80'h000000b8aa3afb318936; end
      7'd25: begin atan_c = 80'h0000007ffffffffffff5; log2p_c = 80'h0000005c551d89236848; end
      7'd26: begin atan_c = 80'h0000003fffffffffffff; log2p_c = 80'h0000002e2a8ec7745d10; end
      7'd27: begin atan_c = 80'h00000020000000000000; log2p_c = 80'h0000001715476472d8c3; end
      7'd28: begin atan_c = 80'h00000010000000000000; log2p_c = 80'h0000000b8aa3b26796f0; end
      7'd29: begin atan_c = 80'h00000008000000000000; log2p_c = 80'h00000005c551d93f561c; end
      7'd30: begin atan_c = 80'h00000004000000000000; log2p_c = 80'h00000002e2a8eca28db7; end
      7'd31: begin atan_c = 80'h00000002000000000000; log2p_c = 80'h0000000171547651ff86; end
      7'd32: begin atan_c = 80'h00000001000000000000; log2p_c = 80'h00000000b8aa3b292ded; end
      7'd33: begin atan_c = 80'h00000000800000000000; log2p_c = 80'h000000005c551d94a281; end
      7'd34: begin atan_c = 80'h00000000400000000000; log2p_c = 80'h000000002e2a8eca5423; end
      7'd35: begin atan_c = 80'h00000000200000000000; log2p_c = 80'h00000000171547652aca; end
      7'd36: begin atan_c = 80'h00000000100000000000; log2p_c = 80'h000000000b8aa3b29593; end
      7'd37: begin atan_c = 80'h00000000080000000000; log2p_c = 80'h0000000005c551d94ad5; end
      7'd38: begin atan_c = 80'h00000000040000000000; log2p_c = 80'h0000000002e2a8eca56d; end
      7'd39: begin atan_c = 80'h00000000020000000000; log2p_c = 80'h000000000171547652b7; end
      7'd40: begin atan_c = 80'h00000000010000000000; log2p_c = 80'h0000000000b8aa3b295c; end
      7'd41: begin atan_c = 80'h00000000008000000000; log2p_c = 80'h00000000005c551d94ae; end
      7'd42: begin atan_c = 80'h00000000004000000000; log2p_c = 80'h00000000002e2a8eca57; end
      7'd43: begin atan_c = 80'h00000000002000000000; log2p_c = 80'h0000000000171547652c; end
      7'd44: begin atan_c = 80'h00000000001000000000; log2p_c = 80'h00000000000b8aa3b296; end
      7'd45: begin atan_c = 80'h00000000000800000000; log2p_c = 80'h000000000005c551d94b; end
      7'd46: begin atan_c = 80'h00000000000400000000; log2p_c = 80'h000000000002e2a8eca5; end
      7'd47: begin atan_c = 80'h00000000000200000000; log2p_c = 80'h00000000000171547653; end
      7'd48: begin atan_c = 80'h00000000000100000000; log2p_c = 80'h000000000000b8aa3b29; end
      7'd49: begin atan_c = 80'h00000000000080000000; log2p_c = 80'h0000000000005c551d95; end
      7'd50: begin atan_c = 80'h00000000000040000000; log2p_c = 80'h0000000000002e2a8eca; end
      7'd51: begin atan_c = 80'h00000000000020000000; log2p_c = 80'h00000000000017154765; end
      7'd52: begin atan_c = 80'h00000000000010000000; log2p_c = 80'h0000000000000b8aa3b3; end
      7'd53: begin atan_c = 80'h00000000000008000000; log2p_c = 80'h00000000000005c551d9; end
      7'd54: begin atan_c = 80'h00000000000004000000; log2p_c = 80'h00000000000002e2a8ed; end
      7'd55: begin atan_c = 80'h00000000000002000000; log2p_c = 80'h00000000000001715476; end
      7'd56: begin atan_c = 80'h00000000000001000000; log2p_c = 80'h00000000000000b8aa3b; end
      7'd57: begin atan_c = 80'h00000000000000800000; log2p_c = 80'h000000000000005c551e; end
      7'd58: begin atan_c = 80'h00000000000000400000; log2p_c = 80'h000000000000002e2a8f; end
      7'd59: begin atan_c = 80'h00000000000000200000; log2p_c = 80'h00000000000000171547; end
      7'd60: begin atan_c = 80'h00000000000000100000; log2p_c = 80'h000000000000000b8aa4; end
      7'd61: begin atan_c = 80'h00000000000000080000; log2p_c = 80'h0000000000000005c552; end
      7'd62: begin atan_c = 80'h00000000000000040000; log2p_c = 80'h0000000000000002e2a9; end
      7'd63: begin atan_c = 80'h00000000000000020000; log2p_c = 80'h00000000000000017154; end
      7'd64: begin atan_c = 80'h00000000000000010000; log2p_c = 80'h0000000000000000b8aa; end
      7'd65: begin atan_c = 80'h00000000000000008000; log2p_c = 80'h00000000000000005c55; end
      7'd66: begin atan_c = 80'h00000000000000004000; log2p_c = 80'h00000000000000002e2b; end
      7'd67: begin atan_c = 80'h00000000000000002000; log2p_c = 80'h00000000000000001715; end
      7'd68: begin atan_c = 80'h00000000000000001000; log2p_c = 80'h00000000000000000b8b; end
      7'd69: begin atan_c = 80'h00000000000000000800; log2p_c = 80'h000000000000000005c5; end
      7'd70: begin atan_c = 80'h00000000000000000400; log2p_c = 80'h000000000000000002e3; end
      7'd71: begin atan_c = 80'h00000000000000000200; log2p_c = 80'h00000000000000000171; end
      7'd72: begin atan_c = 80'h00000000000000000100; log2p_c = 80'h000000000000000000b9; end
      7'd73: begin atan_c = 80'h00000000000000000080; log2p_c = 80'h0000000000000000005c; end
      7'd74: begin atan_c = 80'h00000000000000000040; log2p_c = 80'h0000000000000000002e; end
      7'd75: begin atan_c = 80'h00000000000000000020; log2p_c = 80'h00000000000000000017; end
      7'd76: begin atan_c = 80'h00000000000000000010; log2p_c = 80'h0000000000000000000c; end
      7'd77: begin atan_c = 80'h00000000000000000008; log2p_c = 80'h00000000000000000006; end
      7'd78: begin atan_c = 80'h00000000000000000004; log2p_c = 80'h00000000000000000003; end
      7'd79: begin atan_c = 80'h00000000000000000002; log2p_c = 80'h00000000000000000001; end
      default: begin atan_c = 80'd0; log2p_c = 80'd0; end
    endcase
  end
  always_ff @(posedge clk) begin
    atan_q  <= atan_c;
    log2p_q <= log2p_c;
  end
endmodule
