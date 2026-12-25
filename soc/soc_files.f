// Ordered RTL file list for standalone ku5p-x86 PC SoC (pc_soc_top)
// Core packages & RTL
rtl/x86_k62_pkg.sv
rtl/int_alu.sv
rtl/int_muldiv.sv
rtl/bpu.sv
rtl/l1i_cache.sv
rtl/l1d_cache.sv
rtl/l2_uram_cache.sv
rtl/x87_expand.sv
rtl/x87_divsqrt_rom.sv
rtl/x87_trans_rom.sv
rtl/x87_trans.sv
rtl/mmx_unit.sv
rtl/x87_fpu.sv
rtl/lfb_rbuf.sv
rtl/lsu.sv
rtl/x86_len_dec.sv
rtl/x86_uop_dec.sv
rtl/ucode_seq.sv
rtl/uop_cache.sv
rtl/fetch_decode.sv
rtl/sys_unit.sv
rtl/mmu_tlb.sv
rtl/free_ring.sv
rtl/ooo_backend.sv
rtl/x86_k62_top.sv

// Vendor PC chipset common + core peripherals
soc/vendor/pc_chipset/common/dpram.v
soc/vendor/pc_chipset/common/simple_fifo.v
soc/vendor/pc_chipset/common/simple_ram.v
soc/vendor/pc_chipset/common/synchronizer.sv
soc/vendor/pc_chipset/common/cdc_vector_handshake_continuous.sv
soc/vendor/pc_chipset/pic.v
soc/vendor/pc_chipset/pit_counter.v
soc/vendor/pc_chipset/pit.v
soc/vendor/pc_chipset/rtc.v
soc/vendor/pc_chipset/dma.v
soc/vendor/pc_chipset/ps2.v

// Vendor Sound Blaster 16 + OPL3 FM synth
soc/vendor/pc_chipset/sound/opl3/opl3_pkg.sv
soc/vendor/pc_chipset/sound/opl3/afifo.v
soc/vendor/pc_chipset/sound/opl3/reset_sync.sv
soc/vendor/pc_chipset/sound/opl3/clk_div.sv
soc/vendor/pc_chipset/sound/opl3/edge_detector.sv
soc/vendor/pc_chipset/sound/opl3/pipeline_sr.sv
soc/vendor/pc_chipset/sound/opl3/mem_simple_dual_port.sv
soc/vendor/pc_chipset/sound/opl3/mem_simple_dual_port_async_read.sv
soc/vendor/pc_chipset/sound/opl3/mem_multi_bank.sv
soc/vendor/pc_chipset/sound/opl3/mem_multi_bank_reset.sv
soc/vendor/pc_chipset/sound/opl3/timer.sv
soc/vendor/pc_chipset/sound/opl3/timers.sv
soc/vendor/pc_chipset/sound/opl3/host_if.sv
soc/vendor/pc_chipset/sound/opl3/ksl_add_rom.sv
soc/vendor/pc_chipset/sound/opl3/opl3_log_sine_lut.sv
soc/vendor/pc_chipset/sound/opl3/opl3_exp_lut.sv
soc/vendor/pc_chipset/sound/opl3/tremolo.sv
soc/vendor/pc_chipset/sound/opl3/vibrato.sv
soc/vendor/pc_chipset/sound/opl3/calc_envelope_shift.sv
soc/vendor/pc_chipset/sound/opl3/calc_phase_inc.sv
soc/vendor/pc_chipset/sound/opl3/calc_rhythm_phase.sv
soc/vendor/pc_chipset/sound/opl3/envelope_generator.sv
soc/vendor/pc_chipset/sound/opl3/phase_generator.sv
soc/vendor/pc_chipset/sound/opl3/operator.sv
soc/vendor/pc_chipset/sound/opl3/control_operators.sv
soc/vendor/pc_chipset/sound/opl3/dac_prep.sv
soc/vendor/pc_chipset/sound/opl3/leds.sv
soc/vendor/pc_chipset/sound/opl3/trick_sw_detection.sv
soc/vendor/pc_chipset/sound/opl3/channels.sv
soc/vendor/pc_chipset/sound/opl3/opl3.sv
soc/vendor/pc_chipset/sound/sound_dsp.v
soc/vendor/pc_chipset/sound/sound.v

// Vendor S3 Trio64V+ GPU (1 MiB URAM288 VRAM + 2D Accelerator)
soc/konst.sv
soc/vendor/s3/ega.sv
soc/vendor/s3/s3_accel.sv
soc/vendor/s3/s3_overlay.sv
soc/vendor/s3/s3_trio64.sv

// ku5p-x86 Standalone PC SoC modules
soc/pc_atapi_cd.sv
soc/pc_ata_ide.sv
soc/pc_floppy.sv
soc/pc_piix_ide.sv
soc/pc_s3_pci_bridge.sv
soc/pc_audio_mixer.sv
soc/pc_video_scaler_720p.sv
soc/ku5_vhid.sv
soc/pc_soc_top.sv
