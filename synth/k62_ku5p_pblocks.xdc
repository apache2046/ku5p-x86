# ============================================================================
# k62_ku5p_pblocks.xdc — Full 16-CR 7-Pblock Floorplan for xcku5p-ffvb676-2-i
# ============================================================================
# Die layout (ALL 4x4 = 16 Clock Regions active; zero CR > 65% LUT util!):
#   Y3 |  pblock_be (u_be)         |  pblock_be (u_be)           |  pblock_be (u_be)         | pblock_be (u_be)
#   Y2 |  pblock_be (u_be)         |  pblock_be (u_be)           |  pblock_be + muldiv       | pblock_fpu (u_fpu)
#   Y1 |  pblock_fe (u_fe, u_l1i)  |  pblock_fe + pblock_bpu     |  pblock_lsu + pblock_l2   | pblock_fpu (u_fpu)
#   Y0 |  pblock_fe (u_fe, u_l1i)  |  pblock_fe (u_fe, u_l1i)    |  pblock_lsu + pblock_l2   | pblock_lsu (u_l1d)
# ============================================================================

# 1. Branch Predictor (~5.5K LUTs, ~3.2K LUTRAMs) -> X1Y1 (12.96K LUTs)
create_pblock pblock_bpu
resize_pblock pblock_bpu -add {CLOCKREGION_X1Y1:CLOCKREGION_X1Y1}
add_cells_to_pblock pblock_bpu [get_cells -quiet u_bpu]

# 2. Frontend + Uop Cache + L1I (~31K LUTs, 18 RAMB36) -> X0Y0:X1Y1 (53.76K LUTs shared w/ u_bpu)
create_pblock pblock_fe
resize_pblock pblock_fe -add {CLOCKREGION_X0Y0:CLOCKREGION_X1Y1}
add_cells_to_pblock pblock_fe [get_cells -quiet {u_fe u_l1i}]

# 3. 1 MiB URAM L2 Cache (3.0K LUTs, 32 URAM, 16 RAMB36) -> X2Y0:X2Y1 (32 URAM exact)
create_pblock pblock_l2
resize_pblock pblock_l2 -add {CLOCKREGION_X2Y0:CLOCKREGION_X2Y1}
add_cells_to_pblock pblock_l2 [get_cells -quiet u_l2]

# 4. Out-of-Order LSU + L1D (~8K LUTs after x87_expand + split-MSB SQ, 16-32 RAMB36) -> X2Y0:X3Y0 + X2Y1 (L-shape, 43.7K LUTs!)
create_pblock pblock_lsu
resize_pblock pblock_lsu -add {CLOCKREGION_X2Y0:CLOCKREGION_X3Y0 CLOCKREGION_X2Y1:CLOCKREGION_X2Y1}
add_cells_to_pblock pblock_lsu [get_cells -quiet {u_lsu u_l1d}]

# 5. Dual-Issue ext80 x87 FPU (~9K LUTs, ~45 DSP, 2 RAMB36) -> X3Y1:X3Y2 (22.08K LUTs, 192 DSP; abuts u_be & u_lsu!)
create_pblock pblock_fpu
resize_pblock pblock_fpu -add {CLOCKREGION_X3Y1:CLOCKREGION_X3Y2}
add_cells_to_pblock pblock_fpu [get_cells -quiet u_fpu]

# 6. Integer Multiplier / Divider (0.9K LUTs, 4 DSP) -> X2Y2 (spacious 16.3K-LUT column inside u_be!)
create_pblock pblock_muldiv
resize_pblock pblock_muldiv -add {CLOCKREGION_X2Y2:CLOCKREGION_X2Y2}
add_cells_to_pblock pblock_muldiv [get_cells -quiet u_muldiv]

# 7. 3-Wide OoO Backend (~57K LUTs, 0 BRAM) -> X0Y2:X2Y3 + X3Y3 (7 full CRs = 97.4K LUTs -> <59% util!)
create_pblock pblock_be
resize_pblock pblock_be -add {CLOCKREGION_X0Y2:CLOCKREGION_X2Y3 CLOCKREGION_X3Y3:CLOCKREGION_X3Y3}
add_cells_to_pblock pblock_be [get_cells -quiet u_be]

# 8. Tight Nested ALU0 + Branch-Redirect Pblock inside pblock_be (X1Y2, directly abutting u_bpu X1Y1 & u_fe!)
#    Kills 1.15 ns cross-CR wire from u_be/wb0_byp_data_q -> u_alu0 -> redirect_pc_q / do_flush_q!
create_pblock pblock_alu0
resize_pblock pblock_alu0 -add {CLOCKREGION_X1Y2:CLOCKREGION_X1Y2}
add_cells_to_pblock pblock_alu0 [get_cells -quiet {u_be/u_alu0 u_be/ex0_q_reg* u_be/wb0_byp_*_reg* u_be/br_res_q_reg* u_be/do_flush_q_reg* u_be/redirect_valid_q_reg* u_be/redirect_pc_q_reg*}]
