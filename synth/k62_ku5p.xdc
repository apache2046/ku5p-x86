# Timing constraints for x86_k62_top on xcku5p-ffvb676-2-i (OOC implementation)
# Target: 219.8 MHz (4.550 ns period) progressive over-constraint for >=210-220 MHz closure.
create_clock -name clk -period 4.550 [get_ports clk]
set_input_delay  -clock clk 0.500 [get_ports -filter {DIRECTION == IN && NAME != clk}]
set_output_delay -clock clk 0.500 [all_outputs]
