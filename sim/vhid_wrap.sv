// vhid_wrap.sv — unit test top: the virtual keyboard and mouse (ku5_vhid) at the keyboard controller (ps2), wired as in section 7 of pc_soc_top.sv; the pins of
// the serial devices are idle (tb_vhid.cpp). The defaults are the fast version: 2 clocks a microsecond; the times of the board: -GCLK_HZ=164000000 -GGAP_US=300 -GREPORT_US=5000
module vhid_wrap #(parameter int CLK_HZ = 2_000_000, parameter int GAP_US = 60, parameter int REPORT_US = 400) (
  input  logic clk, rst_n,
  // the program: ports 60h, 64h (io_cs), 92h (ctl_cs); io_read / io_write for one clock, the data in the next one
  input  logic [3:0] io_address, input logic io_read, io_write, io_cs, ctl_cs, input logic [7:0] io_writedata, output logic [7:0] io_readdata,
  output logic irq_keyb, irq_mouse, output_reset_n, a20_enable,
  // the host
  input  logic in_req, input logic [191:0] in_d, output logic in_ack,
  output logic [2:0] leds, output logic kb_on, ms_on, output logic [7:0] ms_id, output logic [6:0] kq_n,
  // the wires between the two and the two flags of the output buffer: they tell the model when something happened; the flag of the input buffer (checked in every clock)
  output logic vk_v, vk_a, vk_take, vk_cmd, vm_v, vm_a, vm_take, vm_cmd, ob_empty, output logic [7:0] vk_d, vm_d, v_cmd_d, output logic obf, mbf, ibf,
  output logic [31:0] p_us, p_gap, p_report                             // clocks: a microsecond, the gap, the time between two reports
);
  ku5_vhid #(.CLK_HZ(CLK_HZ), .GAP_US(GAP_US), .REPORT_US(REPORT_US)) u_vhid (.*, .rst(!rst_n));
  ps2 u_ps2 (.*, .output_a20_enable(), .vk_on(1'b1), .vm_on(1'b1),
             .ps2_kbclk(1'b1), .ps2_kbdat(1'b1), .ps2_kbclk_out(), .ps2_kbdat_out(), .ps2_mouseclk(1'b1), .ps2_mousedat(1'b1), .ps2_mouseclk_out(), .ps2_mousedat_out());
  assign obf      = u_ps2.status_outputbufferfull;
  assign mbf      = u_ps2.status_mousebufferfull;
  assign ibf      = u_ps2.status_inputbufferfull;
  assign p_us     = CLK_HZ / 1_000_000;
  assign p_gap    = p_us * GAP_US;
  assign p_report = p_us * REPORT_US;
endmodule
