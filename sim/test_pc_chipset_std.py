#!/usr/bin/env python3
"""Standard IBM PC/AT + Windows 98 Peripheral & Chipset Compatibility Suite.

Verifies standard PC-AT / Win98 hardware contracts end-to-end on `soc/sim/tb_pc_soc`:
  [C1] 8254 PIT (0x40-0x43) counter latch & decrement + Master 8259A PIC IRQ0 (INT 0x08)
  [C2] MC146818 CMOS RTC (0x70-0x71): VRT battery status, 128 MiB ext mem, scratch R/W
  [C3] 8042 PS/2 AUX Mouse (0x60/0x64) + Slave 8259A PIC IRQ12 (INT 0x74) cascade via IRQ2
  [C4] 8237 DMA Ch1 + Sound Blaster 16 (0x220-0x22F) 8-bit PCM DMA + IRQ5 + 48 kHz WAV output
  [C5] S3 Trio64V+ 2D Graphics Accelerator (8514/A Enhanced RectFill) verified in PCI LFB
  [C6] Dual 8259A Master+Slave PIC Simultaneous Priority Collision (PIT IRQ0 + IDE IRQ14)
"""
import os
import re
import struct
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TB_SOC = os.path.join(ROOT, "soc", "sim", "tb_pc_soc")


def build_chipset_std_mbr():
    # Boots at 0x7C00, loads 1 extra sector (LBA 1 -> 0x7E00) so we have 1 KiB of clean test code!
    asm_mbr = r"""
BITS 16
ORG 0x7C00
start:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7000
    ; Read 6 sectors (LBA 1..6) into 0x0000:0x7E00 via standard BIOS INT 13h
    mov ax, 0x0206
    mov cx, 0x0002
    mov dx, 0x0080
    mov bx, 0x7E00
    sti
    int 0x13
    jc .fail
    jmp 0x0000:0x7E00
.fail:
    mov al, '!'
    out 0xE9, al
    cli
    hlt
times 510 - ($ - $$) db 0
dw 0xAA55
"""
    asm_stage2 = r"""
BITS 16
ORG 0x7E00

stage2:
    cli
    xor ax, ax
    mov ds, ax
    mov es, ax

    ; =========================================================================
    ; [C1] 8254 PIT (0x40-0x43) + Master 8259A PIC IRQ0 (INT 0x08)
    ; =========================================================================
    ; Install custom IRQ0 (INT 0x08), IRQ5 (INT 0x0D), IRQ12 (INT 0x74) handlers
    mov word [0x08*4 + 0], irq0_isr
    mov word [0x08*4 + 2], 0x0000
    mov word [0x0D*4 + 0], irq5_isr
    mov word [0x0D*4 + 2], 0x0000
    mov word [0x74*4 + 0], irq12_isr
    mov word [0x74*4 + 2], 0x0000

    ; Program PIT Ch0 Mode 2 (Rate Gen), reload = 0x0100 (~4.66 kHz -> fires every ~26k CPU cycles)
    mov al, 0x34
    out 0x43, al
    mov al, 0x00
    out 0x40, al
    mov al, 0x01
    out 0x40, al

    ; Latch Ch0 count twice with >500 CPU cycles in between (1 PIT tick = ~103 CPU cycles!)
    mov al, 0x00
    out 0x43, al
    in  al, 0x40
    mov bl, al
    in  al, 0x40
    mov bh, al
    mov cx, 1000
.pit_wait:
    nop
    loop .pit_wait
    mov al, 0x00
    out 0x43, al
    in  al, 0x40
    mov dl, al
    in  al, 0x40
    mov dh, al
    cmp bx, dx
    je fail_pit

    ; Unmask Master IRQ0, IRQ2 (cascade), IRQ5 (SB16); Slave IRQ12 (bit 4)
    in  al, 0x21
    and al, 0xDA                    ; clear bits 0, 2, 5
    out 0x21, al
    in  al, 0xA1
    and al, 0xEF                    ; clear bit 4 (IRQ12)
    out 0xA1, al

    sti
    ; Wait for >= 3 real hardware IRQ0 ticks (using wakeable HLT!)
    mov cx, 20
.wait_irq0:
    cmp word [irq0_cnt], 3
    jae .pit_ok
    hlt
    loop .wait_irq0
    jmp fail_pit
.pit_ok:
    mov si, msg_pit
    call puts_e9

    ; =========================================================================
    ; [C2] MC146818 CMOS RTC (0x70-0x71)
    ; =========================================================================
    ; Status Reg D (0x0D): bit 7 (VRT = valid RAM & time) MUST be 1
    mov al, 0x0D
    out 0x70, al
    in  al, 0x71
    test al, 0x80
    jz fail_rtc

    ; Verify extended memory above 16 MiB (0x34/0x35 = (128-16)*16 = 1792 = 0x0700 blocks of 64K)
    mov al, 0x34
    out 0x70, al
    in  al, 0x71
    mov bl, al
    mov al, 0x35
    out 0x70, al
    in  al, 0x71
    mov bh, al
    cmp bx, 0x0700
    jne fail_rtc

    ; Scratch CMOS byte write/readback (reg 0x3A)
    mov al, 0x3A
    out 0x70, al
    mov al, 0x5A
    out 0x71, al
    mov al, 0x3A
    out 0x70, al
    in  al, 0x71
    cmp al, 0x5A
    jne fail_rtc

    mov si, msg_rtc
    call puts_e9

    ; =========================================================================
    ; [C3] 8042 PS/2 AUX Mouse + Slave 8259A PIC IRQ12 (INT 0x74)
    ; =========================================================================
    ; Standard i8042prt sequence runs with CLI while configuring 8042 command byte
    cli
    call kbc_wait_in
    mov al, 0xA8
    out 0x64, al

    call kbc_wait_in
    mov al, 0x20                    ; read command byte
    out 0x64, al
    call kbc_wait_out
    in  al, 0x60
    or  al, 0x02                    ; enable AUX IRQ12
    and al, 0xDF                    ; enable AUX clock
    push ax
    call kbc_wait_in
    mov al, 0x60                    ; write command byte
    out 0x64, al
    call kbc_wait_in
    pop ax
    out 0x60, al

    ; Send 0xF4 (Enable Data Reporting) to PS/2 mouse via 0xD4 prefix -> auto-responder ACKs 0xFA
    call kbc_wait_in
    mov al, 0xD4
    out 0x64, al
    call kbc_wait_in
    mov al, 0xF4
    out 0x60, al
    sti

    ; Wait for IRQ12 to collect ACK (0xFA) + 3 injected mouse bytes (0x09, 0x10, 0xF8) = 4 bytes!
    mov cx, 600
.wait_mouse:
    cmp word [mouse_cnt], 4
    jae .mouse_check
    hlt
    loop .wait_mouse
    jmp fail_mouse
.mouse_check:
    cmp byte [mouse_buf + 0], 0xFA
    jne fail_mouse
    cmp byte [mouse_buf + 1], 0x09
    jne fail_mouse
    cmp byte [mouse_buf + 2], 0x10
    jne fail_mouse
    cmp byte [mouse_buf + 3], 0xF8
    jne fail_mouse

    mov si, msg_mouse
    call puts_e9

    ; =========================================================================
    ; [C4] 8237 DMA Ch1 + Sound Blaster 16 8-bit PCM DMA + IRQ5 (INT 0x0D)
    ; =========================================================================
    ; Fill 256-byte square wave at physical 0x00020000 (seg 0x2000:0x0000)
    mov ax, 0x2000
    mov es, ax
    xor di, di
    mov cx, 256
.pcm_b:
    mov al, 0xE0
    test cl, 0x08
    jz .pcm_hi
    mov al, 0x20
.pcm_hi:
    stosb
    loop .pcm_b
    xor ax, ax
    mov es, ax

    ; Reset SB16 DSP (0x226 = 1 -> 0, expect 0xAA on 0x22A)
    mov dx, 0x0226
    mov al, 1
    out dx, al
    mov cx, 64
.sb_d: loop .sb_d
    xor al, al
    out dx, al
    call sb_read
    cmp al, 0xAA
    jne fail_sb

    ; Turn on SB16 speaker (0xD1)
    mov al, 0xD1
    call sb_write
    ; Set time constant for ~22050 Hz (0x40, 211 = 0xD3)
    mov al, 0x40
    call sb_write
    mov al, 0xD3
    call sb_write

    ; Program 8237 DMA Channel 1: addr=0x00020000 (page=0x02, base=0x0000), count=63 (64B)
    mov al, 0x05                    ; mask Ch1
    out 0x0A, al
    xor al, al                      ; clear flip-flop
    out 0x0C, al
    mov al, 0x49                    ; single mode, addr inc, read (mem->dev), Ch1
    out 0x0B, al
    xor al, al                      ; base addr low = 0x00
    out 0x02, al
    out 0x02, al                    ; base addr high = 0x00
    mov al, 0x02                    ; Ch1 page register (0x83) = 0x02 -> 0x00020000
    out 0x83, al
    mov al, 0x3F                    ; count low = 63 (64 bytes)
    out 0x03, al
    xor al, al                      ; count high = 0
    out 0x03, al
    mov al, 0x01                    ; unmask Ch1
    out 0x0A, al

    ; Generate 128 cold `retf` stubs across 32 KiB at 0x3000:0x0000..0x7F00 (> 16 KiB L1I!)
    ; so CPU concurrently drives SQ stores + cold L1I ic_snoop_req while 8237 DMA streams SB16 PCM!
    mov ax, 0x3000
    mov es, ax
    xor di, di
    mov cx, 128
.gen_cold_sb:
    mov byte [es:di], 0xCB          ; retf
    add di, 0x0100
    loop .gen_cold_sb
    xor ax, ax
    mov es, ax

    ; Start SB16 8-bit single-cycle DMA output (cmd 0x14, len_lo=0x3F, len_hi=0x00 -> 64 bytes)
    mov al, 0x14
    call sb_write
    mov al, 0x3F
    call sb_write
    mov al, 0x00
    call sb_write

    ; Actively execute back-to-back SQ stores + cold L1I misses while waiting for SB16 DMA IRQ5!
    ; (Directly guards against the DMA + SQ + L1I-snoop ABBA deadlock!)
    xor bx, bx
    mov cx, 60000
.wait_sb_irq:
    cmp word [irq5_cnt], 1
    jae .sb_ok
    mov word [0x4F00], bx
    mov word [0x4F02], cx
    mov word [0x4F04], bx
    mov word [0x4F06], cx
    mov word [0x4F08], bx
    mov word [0x4F0A], 0x3000
    call far [0x4F08]
    add bx, 0x0100
    and bx, 0x7F00
    loop .wait_sb_irq
    jmp fail_sb
.sb_ok:
    mov si, msg_sb
    call puts_e9

    ; =========================================================================
    ; [C6] Dual 8259A Master+Slave PIC Simultaneous Priority Collision
    ;      High-rate PIT IRQ0 (Master) colliding with Primary IDE IRQ14 (Slave)!
    ;      Directly verifies 0-cycle S_INTA atomicity & clean Master/Slave ISR!
    ; =========================================================================
    cli
    mov word [0x76*4 + 0], irq14_isr
    mov word [0x76*4 + 2], 0x0000
    ; Unmask Slave IRQ14 (bit 6 of 0xA1)
    in  al, 0xA1
    and al, 0xBF
    out 0xA1, al
    ; Crank PIT Ch0 to reload=0x0010 (~74 kHz -> fires every ~1,600 cycles!)
    mov al, 0x34
    out 0x43, al
    mov al, 0x10
    out 0x40, al
    mov al, 0x00
    out 0x40, al
    ; Enable Primary IDE interrupts (nIEN=0 on 0x3F6)
    mov dx, 0x03F6
    xor al, al
    out dx, al
    mov ax, [irq0_cnt]
    mov [irq0_base], ax
    mov word [irq14_cnt], 0
    sti

    ; Execute 16 consecutive ATA PIO Read Sector (0x20) commands (LBA 0..15)
    xor bx, bx                      ; BX = current LBA (0..15)
.ide_storm:
    mov dx, 0x01F6
    mov al, 0xE0                    ; LBA mode, drive 0
    out dx, al
    mov dx, 0x01F2
    mov al, 1                       ; 1 sector
    out dx, al
    mov dx, 0x01F3
    mov al, bl                      ; LBA[7:0]
    out dx, al
    mov dx, 0x01F4
    xor al, al
    out dx, al
    mov dx, 0x01F5
    out dx, al
    mov ax, bx
    inc ax                          ; expected irq14_cnt = bx + 1
    push ax
    mov dx, 0x01F7
    mov al, 0x20                    ; READ SECTORS (triggers IRQ14!)
    out dx, al
    pop ax
    mov cx, 400
.wait_irq14:
    cmp word [irq14_cnt], ax
    jae .got_irq14
    hlt
    loop .wait_irq14
    jmp fail_pic_col
.got_irq14:
    ; Read 256 words from 0x1F0 into 0x5000 via REP INSW while IRQ0 is hammering!
    mov di, 0x5000
    mov cx, 256
    mov dx, 0x01F0
    cld
    rep insw
    test bx, bx
    jnz .not_mbr
    cmp word [0x51FE], 0xAA55       ; LBA 0 MUST have MBR signature 0xAA55!
    jne fail_pic_col
.not_mbr:
    inc bx
    cmp bx, 16
    jb .ide_storm

    ; Disable IDE nIEN & restore slower PIT Ch0 rate (0x0100), then audit BOTH PIC ISRs!
    cli
    mov dx, 0x03F6
    mov al, 0x02
    out dx, al
    mov al, 0x34
    out 0x43, al
    mov al, 0x00
    out 0x40, al
    mov al, 0x01
    out 0x40, al

    ; Both Master ISR (OCW3=0x0B on 0x20) and Slave ISR (OCW3=0x0B on 0xA0) MUST be 0x00!
    mov al, 0x0B
    out 0x20, al
    in  al, 0x20
    test al, al
    jnz fail_pic_col
    mov al, 0x0B
    out 0xA0, al
    in  al, 0xA0
    test al, al
    jnz fail_pic_col

    ; Verify IRQ14 count == 16 and PIT IRQ0 kept firing (>= 8 ticks during storm!)
    cmp word [irq14_cnt], 16
    jne fail_pic_col
    mov ax, [irq0_cnt]
    sub ax, [irq0_base]
    cmp ax, 8
    jb fail_pic_col
    sti

    mov si, msg_pic_col
    call puts_e9

    ; =========================================================================
    ; [C7] Intel 82077AA FDC Reset + IRQ6 + 4x Sense Interrupt Status + Version
    ;      (Exact Win98 HSFLOP.PDR probe sequence!)
    ; =========================================================================
    cli
    mov word [0x0E*4 + 0], irq6_isr
    mov word [0x0E*4 + 2], 0x0000
    mov word [irq6_cnt], 0
    ; Unmask Master IRQ6 (bit 6 of 0x21)
    in  al, 0x21
    and al, 0xBF
    out 0x21, al
    sti

    ; Assert DOR reset (0x08), then release reset with DMA/IRQ enable (0x0C) -> MUST raise IRQ6!
    mov dx, 0x03F2
    mov al, 0x08
    out dx, al
    mov al, 0x0C
    out dx, al

    mov cx, 400
.wait_irq6:
    cmp word [irq6_cnt], 1
    jae .got_irq6
    hlt
    loop .wait_irq6
    jmp fail_fdc
.got_irq6:
    ; Issue 4x Sense Interrupt Status (0x08) -> expect ST0 = 0xC0, 0xC1, 0xC2, 0xC3 and PCN = 0x00
    xor bx, bx
.fdc_sense:
    mov dx, 0x03F4
    in  al, dx
    cmp al, 0x80
    jne fail_fdc
    mov dx, 0x03F5
    mov al, 0x08
    out dx, al
    mov dx, 0x03F4
    in  al, dx
    cmp al, 0xD0
    jne fail_fdc
    mov dx, 0x03F5
    in  al, dx
    mov cl, 0xC0
    or  cl, bl
    cmp al, cl
    jne fail_fdc
    in  al, dx                      ; PCN == 0x00
    test al, al
    jnz fail_fdc
    inc bx
    cmp bx, 4
    jb .fdc_sense

    ; Check VERSION (0x10 -> 0x90) & DIR (0x3F7 -> 0x80 no media)
    mov dx, 0x03F5
    mov al, 0x10
    out dx, al
    in  al, dx
    cmp al, 0x90
    jne fail_fdc
    mov dx, 0x03F7
    in  al, dx
    cmp al, 0x80
    jne fail_fdc

    mov si, msg_fdc
    call puts_e9

    ; =========================================================================
    ; [C5] S3 Trio64V+ 2D Graphics Engine RectFill -> Verify in PCI LFB
    ; =========================================================================
    ; Switch to VBE 1.2 640x480x8bpp (mode 0x8101: bit15=no-clear -> fast)
    mov ax, 0x4F02
    mov bx, 0x8101
    int 0x10
    cmp ax, 0x004F
    jne fail_s3

    ; Unlock S3 extended CRTC regs (CR38/CR39), enable 1 MiB PCI LFB (CR58=0x11),
    ; enable 8514/A Enhanced I/O ports (CR40=0x01), set 2D pitch=640px 8bpp (CR50=0x40),
    ; and enable Enhanced mode (4AE8=0x0001)
    mov dx, 0x03D4
    mov ax, 0x4838                  ; CR38 = 0x48 (unlock S3 regs 1)
    out dx, ax
    mov ax, 0xA539                  ; CR39 = 0xA5 (unlock S3 regs 2)
    out dx, ax
    mov ax, 0x1158                  ; CR58 = 0x11 (enable 1 MiB LFB @ PCI BAR0 0xE0000000)
    out dx, ax
    mov ax, 0x0140                  ; CR40 = 0x01 (enable Enhanced 8514/A I/O ports!)
    out dx, ax
    mov ax, 0x4050                  ; CR50 = 0x40 (640px 8bpp 2D pitch!)
    out dx, ax
    mov dx, 0x4AE8
    mov ax, 0x0001                  ; ADVFUNC_CNTL: Enhanced mode enable
    out dx, ax

    ; Wait FIFO ready, then first clear region (0,0)-(95,63) to 0x11 via 2D RectFill
    call s3_wait_idle
    mov dx, 0xAAE8                  ; WRT_MASK = 0xFFFF
    mov ax, 0xFFFF
    out dx, ax
    mov dx, 0xBAE8                  ; FRGD_MIX = 0x0027 (FRGD_COLOR, SRC_COPY)
    mov ax, 0x0027
    out dx, ax
    mov dx, 0xBEE8                  ; PIX_CNTL (0xA000): FRGD mix
    mov ax, 0xA000
    out dx, ax
    mov dx, 0xBEE8                  ; SCISSORS_T = 0
    mov ax, 0x1000
    out dx, ax
    mov dx, 0xBEE8                  ; SCISSORS_L = 0
    mov ax, 0x2000
    out dx, ax
    mov dx, 0xBEE8                  ; SCISSORS_B = 479
    mov ax, 0x31DF
    out dx, ax
    mov dx, 0xBEE8                  ; SCISSORS_R = 639
    mov ax, 0x427F
    out dx, ax

    ; RectFill #1: (0,0) w=96 h=64 color=0x11
    mov dx, 0xA6E8
    mov ax, 0x0011
    out dx, ax
    mov dx, 0x86E8
    xor ax, ax
    out dx, ax
    mov dx, 0x82E8
    xor ax, ax
    out dx, ax
    mov dx, 0x96E8
    mov ax, 95
    out dx, ax
    mov dx, 0xBEE8
    mov ax, 0x003F
    out dx, ax
    mov dx, 0x9AE8
    mov ax, 0x40F3
    out dx, ax
    call s3_wait_idle

    ; RectFill #2: (16,16) w=64 h=32 color=0x3C
    mov dx, 0xA6E8
    mov ax, 0x003C
    out dx, ax
    mov dx, 0x86E8                  ; CUR_X = 16
    mov ax, 16
    out dx, ax
    mov dx, 0x82E8                  ; CUR_Y = 16
    mov ax, 16
    out dx, ax
    mov dx, 0x96E8                  ; MAJ_AXIS_PCNT = 63 (width = 64)
    mov ax, 63
    out dx, ax
    mov dx, 0xBEE8                  ; MIN_AXIS_PCNT = 31 (height = 32 -> 0x001F)
    mov ax, 0x001F
    out dx, ax
    mov dx, 0x9AE8                  ; CMD = 0x40F3 (RectFill, +X/+Y, draw, pixel write)
    mov ax, 0x40F3
    out dx, ax
    call s3_wait_idle

    ; Switch to 32-bit flat PM to inspect PCI LFB at 0xE0000000!
    cli
    o32 lgdt [gdtr]
    mov eax, cr0
    or  eax, 1
    mov cr0, eax
    jmp dword 0x0008:pm32_verify_s3

BITS 32
pm32_verify_s3:
    mov ax, 0x0010
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x00007000

    ; Check pixels INSIDE Rect #2 (x=16..79, y=16..47) == 0x3C, and OUTSIDE in Rect #1 (x=15, y=16) == 0x11!
    mov edi, 0xE0000000 + 16*640 + 16
    cmp dword [edi], 0x3C3C3C3C
    jne fail_s3_32
    mov edi, 0xE0000000 + 47*640 + 76
    cmp dword [edi], 0x3C3C3C3C
    jne fail_s3_32
    cmp byte [0xE0000000 + 16*640 + 15], 0x11
    jne fail_s3_32

    mov esi, msg_s3
    call puts_e9_32

    ; =========================================================================
    ; [C8] S3 Trio64V+ New MMIO (0xE100_BEE8) + SMC Bloom-Alias & RAM SMC Test
    ;      Reproduces S3MM.DRV @ 0x178E8 (mov [0xBEE8], 0xF006; mov ax, [0xBEE8])
    ;      under BOTH SMC Bloom alias (0x0100_BEE0) and real RAM SMC!
    ; =========================================================================
    in  al, 0x92
    or  al, 0x02                    ; enable A20 so 0x0100_BEE0 is distinct RAM
    out 0x92, al
    mov dx, 0x03D4
    mov ax, 0x0853                  ; CR53 = 0x08 (New MMIO @ BAR0+16MB = 0xE100_0000)
    out dx, ax

    ; Populate SMC Bloom filter with exact alias of 0xE100_BEE8 (0x0100_BEE0)
    mov byte [0x0100BEE0], 0xC3     ; RET
    call 0x0100BEE0

    ; 3x S3MM.DRV READ_SEL=6 (MULT_MISC) write + readback (must return 0xE000, NOT 0x00F3 CMD!)
    mov word [0xE100BEE8], 0xF006
    mov ax, [0xE100BEE8]
    cmp ax, 0xE000
    jne fail_s3_mmio_32

    mov word [0xE100BEE8], 0xF006
    mov ax, [0xE100BEE8]
    cmp ax, 0xE000
    jne fail_s3_mmio_32

    mov word [0xE100BEE8], 0xF006
    mov ax, [0xE100BEE8]
    cmp ax, 0xE000
    jne fail_s3_mmio_32

    ; Real RAM SMC right before reading [0xE100_BEE8] (must NOT double-read during SMC_SNOOP!)
    mov word [0xE100BEE8], 0xF006
    mov byte [c8_smc_nop], 0x90
c8_smc_nop:
    nop
    mov ax, [0xE100BEE8]
    cmp ax, 0xE000
    jne fail_s3_mmio_32

    ; Complete S3MM.DRV MULT_MISC RMW (and 0x0EFF; or 0xE200 -> 0xE200 -> [0xE100_8144])
    and ax, 0x0EFF
    or  ax, 0xE200
    mov [0xE1008144], ax
    ; Read back MULT_MISC -> must be 0xE200 (bit 5 invert-clip = 0!)
    mov word [0xE100BEE8], 0xF006
    mov ax, [0xE100BEE8]
    cmp ax, 0xE200
    jne fail_s3_mmio_32

    ; Execute a New-MMIO RectFill (0,0 w=16 h=16 color=0x5A) and verify in LFB
    mov word [0xE1008124], 0x005A   ; FRGD_COLOR = 0x5A
    mov word [0xE1008100], 0        ; CUR_Y = 0
    mov word [0xE1008102], 0        ; CUR_X = 0
    mov word [0xE100814A], 15       ; MAJ_AXIS = 15
    mov word [0xE1008148], 15       ; MIN_AXIS = 15
    mov word [0xE1008118], 0x40F3   ; CMD = RectFill
.c8_wait:
    mov ax, [0xE1009AE8]
    test ax, 0x0200
    jnz .c8_wait
    cmp dword [0xE0000000], 0x5A5A5A5A
    jne fail_s3_mmio_32

    mov esi, msg_s3_mmio
    call puts_e9_32

    ; =========================================================================
    ; [C9] S3 Trio64V+ v6.3 64-Bit Write-Combining Posted LFB FIFO Coherence:
    ;      (1) 32-row burst exceeding 8-entry FIFO depth (backpressure test)
    ;      (2) Same-qword partial byte/word/odd-dword coalescing & overwrites
    ;      (3) Zero-delay WC FIFO drain barrier before S3 2D Engine BitBlt!
    ; =========================================================================
    ; (1) Write 64 consecutive dwords (32 x 64-bit URAM rows, 4x FIFO depth) @ (0, 100)
    cld
    mov edi, 0xE0000000 + 100*640
    xor ecx, ecx
.c9_burst_wr:
    mov eax, ecx
    imul eax, 0x01030507
    xor eax, 0xA55A1234
    mov [edi + ecx*4], eax
    inc ecx
    cmp ecx, 64
    jb .c9_burst_wr
    ; Immediately read back all 64 dwords (must drain WC combiner + FIFO first!)
    xor ecx, ecx
.c9_burst_rd:
    mov eax, ecx
    imul eax, 0x01030507
    xor eax, 0xA55A1234
    cmp [edi + ecx*4], eax
    jne fail_s3_wc_32
    inc ecx
    cmp ecx, 64
    jb .c9_burst_rd

    ; (2) Same-qword partial byte + word + overwrite coalescing @ (0, 120)
    mov edi, 0xE0000000 + 120*640
    mov dword [edi + 0], 0x11223344
    mov dword [edi + 4], 0x55667788
    ; Now overwrite individual bytes & words inside the same 64-bit row
    mov byte  [edi + 1], 0xAA        ; -> 0x1122AA44
    mov word  [edi + 2], 0xBBCC      ; -> 0xBBCCAA44
    mov byte  [edi + 6], 0xDD        ; -> 0x55DD7788
    mov byte  [edi + 4], 0xEE        ; -> 0x55DD77EE
    ; Immediate readback of coalesced 64-bit qword
    cmp dword [edi + 0], 0xBBCCAA44
    jne fail_s3_wc_32
    cmp dword [edi + 4], 0x55DD77EE
    jne fail_s3_wc_32

    ; (3) Zero-delay WC FIFO barrier before S3 2D Screen-to-Screen BitBlt!
    ; Write 16x4 fresh pixels @ (0, 140) via posted WC writes, then IMMEDIATELY fire BitBlt -> (0, 200)
    mov edi, 0xE0000000 + 140*640
    mov ecx, 4
    mov eax, 0x71727374
.c9_pat_y:
    mov dword [edi +  0], eax
    mov dword [edi +  4], 0x81828384
    mov dword [edi +  8], 0x91929394
    mov dword [edi + 12], 0xA1A2A3A4
    add edi, 640
    add eax, 0x01010101
    dec ecx
    jnz .c9_pat_y
    ; ZERO readback or delay here — go straight to S3 New-MMIO 2D BitBlt!
    mov word [0xE1008136], 0x0067    ; FRGD_MIX = SRC_DISPLAY_MEM + SRC_COPY
    mov word [0xE1008100], 140       ; CUR_Y (src Y = 140)
    mov word [0xE1008102], 0         ; CUR_X (src X = 0)
    mov word [0xE1008108], 200       ; DESTY (dst Y = 200)
    mov word [0xE100810A], 0         ; DESTX (dst X = 0)
    mov word [0xE100814A], 15        ; MAJ_AXIS = 15 (w=16)
    mov word [0xE1008148], 3         ; MIN_AXIS = 3  (h=4)
    mov word [0xE1008118], 0xC0F3    ; CMD = Screen-to-Screen BitBlt (+X/+Y)
.c9_blt_wait:
    mov ax, [0xE1009AE8]
    test ax, 0x0200
    jnz .c9_blt_wait
    ; Verify BitBlt destination (0, 200..203) received EVERY byte written by posted WC FIFO!
    mov edi, 0xE0000000 + 200*640
    cmp dword [edi +  0], 0x71727374
    jne fail_s3_wc_32
    cmp dword [edi +  4], 0x81828384
    jne fail_s3_wc_32
    cmp dword [edi + 12], 0xA1A2A3A4
    jne fail_s3_wc_32
    cmp dword [edi + 3*640 + 0], 0x74757677
    jne fail_s3_wc_32

    ; (4) v6.4 64-bit Unaligned Funnel-Shifted BitBLT (src_x=3 -> dst_x=8, w=37, h=2)
    ;     + Unaligned Leading+Middle+Trailing BitBLT (src_x=5 -> dst_x=3, w=29, h=2)
    ;     + Overlapping Same-Row BitBLT fallback (src_x=0 -> dst_x=4, w=16, h=1)
    mov edi, 0xE0000000 + 220*640
    xor ecx, ecx
.c9_fill_src:
    mov al, cl
    add al, 0x21
    mov [edi + ecx], al
    mov ah, cl
    xor ah, 0xA5
    mov [edi + 640 + ecx], ah
    inc ecx
    cmp ecx, 64
    jb .c9_fill_src
    ; 4a) Funnel-shifted BitBLT: src=(3,220) -> dst=(8,230), w=37, h=2 (tests blt_sh_q=3 + cont_blt rc_hit!)
    mov word [0xE1008136], 0x0067
    mov word [0xE1008100], 220
    mov word [0xE1008102], 3
    mov word [0xE1008108], 230
    mov word [0xE100810A], 8
    mov word [0xE100814A], 36
    mov word [0xE1008148], 1
    mov word [0xE1008118], 0xC0F3
.c9_blt4a:
    mov ax, [0xE1009AE8]
    test ax, 0x0200
    jnz .c9_blt4a
    mov esi, 0xE0000000 + 220*640 + 3
    mov edi, 0xE0000000 + 230*640 + 8
    xor ecx, ecx
.c9_chk4a:
    mov al, [esi + ecx]
    cmp [edi + ecx], al
    jne fail_s3_wc_32
    mov al, [esi + 640 + ecx]
    cmp [edi + 640 + ecx], al
    jne fail_s3_wc_32
    inc ecx
    cmp ecx, 37
    jb .c9_chk4a

    ; 4b) Unaligned leading+middle+trailing BitBLT: src=(5,220) -> dst=(3,240), w=29, h=2
    mov word [0xE1008100], 220
    mov word [0xE1008102], 5
    mov word [0xE1008108], 240
    mov word [0xE100810A], 3
    mov word [0xE100814A], 28
    mov word [0xE1008148], 1
    mov word [0xE1008118], 0xC0F3
.c9_blt4b:
    mov ax, [0xE1009AE8]
    test ax, 0x0200
    jnz .c9_blt4b
    mov esi, 0xE0000000 + 220*640 + 5
    mov edi, 0xE0000000 + 240*640 + 3
    xor ecx, ecx
.c9_chk4b:
    mov al, [esi + ecx]
    cmp [edi + ecx], al
    jne fail_s3_wc_32
    mov al, [esi + 640 + ecx]
    cmp [edi + 640 + ecx], al
    jne fail_s3_wc_32
    inc ecx
    cmp ecx, 29
    jb .c9_chk4b

    ; 4c) Streaming back-to-back Solid RectFill (w=64, h=2 @ (8,250) color=0x9E)
    mov word [0xE1008136], 0x0027    ; FRGD_COLOR + SRC_COPY
    mov word [0xE1008124], 0x009E
    mov word [0xE1008100], 250
    mov word [0xE1008102], 8
    mov word [0xE100814A], 63
    mov word [0xE1008148], 1
    mov word [0xE1008118], 0x40F3
.c9_fill4c:
    mov ax, [0xE1009AE8]
    test ax, 0x0200
    jnz .c9_fill4c
    mov edi, 0xE0000000 + 250*640 + 8
    cmp dword [edi + 0], 0x9E9E9E9E
    jne fail_s3_wc_32
    cmp dword [edi + 60], 0x9E9E9E9E
    jne fail_s3_wc_32
    cmp dword [edi + 640 + 60], 0x9E9E9E9E
    jne fail_s3_wc_32

    mov esi, msg_s3_wc
    call puts_e9_32
    ; COM1: line status (3FDh) before every character. The line is slow (--com) and must not lose any; then until all have left
.com_rest:
    mov dx, 0x3FD
    in  al, dx
    test al, 0x40
    jz .com_rest
    mov al, 10
    mov dx, 0x3F8
    out dx, al
    mov esi, msg_com
.com_next:
    lodsb
    test al, al
    jz .com_end
    mov ah, al
.com_wait:
    mov dx, 0x3FD
    in  al, dx
    test al, 0x20
    jz .com_wait
    mov dx, 0x3F8
    mov al, ah
    out dx, al
    jmp .com_next
.com_end:
    mov dx, 0x3FD
    in  al, dx
    and al, 0x60
    cmp al, 0x60
    jne .com_end
    mov esi, msg_pass
    call puts_e9_32
halt32:
    cli
    hlt
    jmp halt32

fail_s3_wc_32:
    mov esi, msg_fs3_wc
    call puts_e9_32
    jmp halt32

fail_s3_mmio_32:
    mov esi, msg_fs3_mmio
    call puts_e9_32
    jmp halt32

fail_s3_32:
    mov esi, msg_fs3
    call puts_e9_32
    jmp halt32

puts_e9_32:
    lodsb
    test al, al
    jz .d32
    out 0xE9, al
    jmp puts_e9_32
.d32:
    ret

BITS 16
s3_wait_idle:
    mov dx, 0x9AE8
.sw:
    in  ax, dx
    test ax, 0x0200                 ; bit 9 = GE busy
    jnz .sw
    ret

kbc_wait_in:
    in  al, 0x64
    test al, 0x02
    jnz kbc_wait_in
    ret

kbc_wait_out:
    in  al, 0x64
    test al, 0x01
    jz kbc_wait_out
    ret

sb_write:
    push ax
    mov dx, 0x022C
.sw:
    in  al, dx
    test al, 0x80
    jnz .sw
    pop ax
    out dx, al
    ret

sb_read:
    mov dx, 0x022E
.sr:
    in  al, dx
    test al, 0x80
    jz .sr
    mov dx, 0x022A
    in  al, dx
    ret

irq0_isr:
    push ax
    inc word [cs:irq0_cnt]
    mov al, 0x20
    out 0x20, al
    pop ax
    iret

irq5_isr:
    push ax
    push dx
    ; Acknowledge SB16 8-bit DMA IRQ by reading 0x22E
    mov dx, 0x022E
    in  al, dx
    inc word [cs:irq5_cnt]
    mov al, 0x20
    out 0x20, al
    pop dx
    pop ax
    iret

irq6_isr:
    push ax
    inc word [cs:irq6_cnt]
    mov al, 0x20
    out 0x20, al
    pop ax
    iret

irq12_isr:
    push ax
    push bx
    in  al, 0x60
    mov bx, [cs:mouse_cnt]
    cmp bx, 8
    jae .m_skip
    mov [cs:mouse_buf + bx], al
    inc word [cs:mouse_cnt]
.m_skip:
    mov al, 0x20
    out 0xA0, al                    ; EOI Slave PIC
    out 0x20, al                    ; EOI Master PIC
    pop bx
    pop ax
    iret

irq14_isr:
    push ax
    push dx
    ; Read IDE Status (0x1F7) to clear IDE IRQ line
    mov dx, 0x01F7
    in  al, dx
    inc word [cs:irq14_cnt]
    mov al, 0x20
    out 0xA0, al                    ; EOI Slave PIC
    out 0x20, al                    ; EOI Master PIC
    pop dx
    pop ax
    iret

fail_pic_col:
    mov si, msg_fpic_col
    jmp fail16

fail_fdc:
    mov si, msg_ffdc
    jmp fail16

fail_pit:   mov si, msg_fpit
    jmp fail16
fail_rtc:   mov si, msg_frtc
    jmp fail16
fail_mouse:
    mov al, byte [mouse_cnt]
    call put_hex8
    mov al, ':'
    out 0xE9, al
    mov al, [mouse_buf + 0]
    call put_hex8
    mov al, [mouse_buf + 1]
    call put_hex8
    mov al, [mouse_buf + 2]
    call put_hex8
    mov al, [mouse_buf + 3]
    call put_hex8
    mov al, ' '
    out 0xE9, al
    mov si, msg_fmouse
    jmp fail16
put_hex8:
    push ax
    shr al, 4
    call .nib
    pop ax
    and al, 0x0F
.nib:
    add al, '0'
    cmp al, '9'
    jbe .ok
    add al, 7
.ok:
    out 0xE9, al
    ret
fail_sb:
    ; Dump DMA status (0x08), Ch1 cnt (0x03 lo/hi), SB16 mixer 0x82 IRQ status, PIC IRR
    in  al, 0x08
    call put_hex8
    mov al, ':'
    out 0xE9, al
    xor al, al
    out 0x0C, al
    in  al, 0x03
    call put_hex8
    in  al, 0x03
    call put_hex8
    mov al, ':'
    out 0xE9, al
    mov dx, 0x0224
    mov al, 0x82
    out dx, al
    mov dx, 0x0225
    in  al, dx
    call put_hex8
    mov al, ':'
    out 0xE9, al
    mov al, 0x0A
    out 0x20, al
    in  al, 0x20
    call put_hex8
    mov al, ' '
    out 0xE9, al
    mov si, msg_fsb
    jmp fail16
fail_s3:    mov si, msg_fs3
fail16:
    call puts_e9
    cli
    hlt
    jmp fail16

puts_e9:
    lodsb
    test al, al
    jz .pr
    out 0xE9, al
    jmp puts_e9
.pr:
    ret

irq0_cnt:   dw 0
irq0_base:  dw 0
irq5_cnt:   dw 0
irq6_cnt:   dw 0
irq14_cnt:  dw 0
mouse_cnt:  dw 0
mouse_buf:  times 8 db 0

align 8
gdt:
    dq 0x0000000000000000
    dq 0x00CF9A000000FFFF
    dq 0x00CF92000000FFFF
gdtr:
    dw $ - gdt - 1
    dd gdt

msg_pit:    db "PIT_PIC_OK", 10, 0
msg_rtc:    db "CMOS_RTC_OK", 10, 0
msg_mouse:  db "PS2_IRQ12_OK", 10, 0
msg_sb:      db "SB16_DMA_IRQ5_OK", 10, 0
msg_pic_col: db "PIC_COLLISION_OK", 10, 0
msg_fdc:     db "FDC_IRQ6_OK", 10, 0
msg_s3:      db "S3_2D_RECT_OK", 10, 0
msg_s3_mmio: db "S3_MMIO_SMC_OK", 10, 0
msg_s3_wc:   db "S3_WC_FIFO_OK", 10, 0
msg_com:     db "COM1_0123456789abcdefghijklmnopqrstuvwxyz_OK", 10, 0
msg_pass:    db "PC_CHIPSET_STD_PASS", 10, 0
msg_fpit:    db "FAIL_PIT_PIC", 10, 0
msg_frtc:    db "FAIL_RTC", 10, 0
msg_fmouse:  db "FAIL_MOUSE", 10, 0
msg_fsb:     db "FAIL_SB16_DMA", 10, 0
msg_fpic_col: db "FAIL_PIC_COLLISION", 10, 0
msg_ffdc:    db "FAIL_FDC", 10, 0
msg_fs3:     db "FAIL_S3_2D", 10, 0
msg_fs3_mmio: db "FAIL_S3_MMIO_SMC", 10, 0
msg_fs3_wc:   db "FAIL_S3_WC_FIFO", 10, 0

times 3072 - ($ - $$) db 0
"""
    with tempfile.TemporaryDirectory() as td:
        p1, b1 = os.path.join(td, "m.asm"), os.path.join(td, "m.bin")
        p2, b2 = os.path.join(td, "s.asm"), os.path.join(td, "s.bin")
        open(p1, "w").write(asm_mbr)
        open(p2, "w").write(asm_stage2)
        for src, dst in [(p1, b1), (p2, b2)]:
            r = subprocess.run(["nasm", "-f", "bin", src, "-o", dst], capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError(f"nasm failed: {r.stderr}")
        mbr = open(b1, "rb").read()
        st2 = open(b2, "rb").read()
        assert len(mbr) == 512 and mbr[510:512] == b"\x55\xAA"
        assert len(st2) == 3072
        return mbr + st2


def main():
    print("\n>>> [STD-PC] Standard IBM PC/AT + Win98 Chipset & Peripheral Suite", flush=True)
    # Rebuild tb_pc_soc if tb_pc_soc.cpp is newer
    r_b = subprocess.run(["make", "soc-build"], cwd=ROOT, capture_output=True, text=True)
    if r_b.returncode != 0:
        print(r_b.stdout, r_b.stderr)
        sys.exit(1)

    img_data = build_chipset_std_mbr()
    with tempfile.TemporaryDirectory() as td:
        img = os.path.join(td, "chipset.img")
        wav = os.path.join(td, "sb16.wav")
        with open(img, "wb") as f:
            f.write(img_data)
            f.write(b"\x00" * (512 * 2044))

        t0 = time.time()
        # Inject 3-byte PS/2 mouse packet (0x09, 0x10, 0xF8) during .wait_mouse window (~13M..19M cyc)
        r = subprocess.run([
            TB_SOC, "--disk", img, "--dump-wav", wav,
            "--mouse", "15500000:09", "--mouse", "15520000:10", "--mouse", "15540000:f8",
            "--com", "3000", "--max-cycles", "25000000", "--report-every", "10000000", "--no-post",
        ], cwd=ROOT, capture_output=True, text=True)
        dt = time.time() - t0
        for line in (r.stdout + "\n" + r.stderr).splitlines():
            if any(k in line for k in ["[CON]", "[AUDIO]", "[VIDEO]", "[DONE]", "[STALL]", "[COM] COM1"]):
                print(" ", line)

        ok = True
        for tag in ["PIT_PIC_OK", "CMOS_RTC_OK", "PS2_IRQ12_OK", "SB16_DMA_IRQ5_OK",
                    "PIC_COLLISION_OK", "FDC_IRQ6_OK", "S3_2D_RECT_OK", "S3_MMIO_SMC_OK",
                    "S3_WC_FIFO_OK", "[COM] COM1_0123456789abcdefghijklmnopqrstuvwxyz_OK", "PC_CHIPSET_STD_PASS"]:
            if tag not in r.stdout:
                print(f"!!! MISSING console marker: {tag}")
                ok = False

        # Verify WAV captured real non-zero SB16 DMA audio samples!
        m_aud = re.search(r"\[AUDIO\] Saved WAV: \d+ stereo frames \([^,]+, nonzero=(\d+)\)", r.stderr)
        if not m_aud or int(m_aud.group(1)) < 100:
            print("!!! SB16 DMA audio WAV check failed (expected nonzero >= 100)!")
            ok = False

        if not ok:
            sys.exit(1)
        print(f"+++ PASSED [STD-PC] 10/10 Standard PC-AT/Win98 Chipset Tests ({dt:.1f}s)")


if __name__ == "__main__":
    main()
