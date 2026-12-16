/* ============================================================================
 * entry.S — Bare-metal x86-32 benchmark crt0 for x86_k62_ku5p & Unicorn 2.1.4
 *
 * Protocol (exact match with sim/tb_k62.cpp):
 *   0x00010000 : call _bench_kernel   (5 bytes -> triggers kernel start timer)
 *   0x00010005 : ret                  (1 byte  -> triggers kernel stop timer)
 *   0x00010010 : _start               (entry point)
 *                1) sets ESP = 0x00400000, CLD, FNINIT
 *                2) calls _bench_setup()  (untimed initialization)
 *                3) calls 0x00010000      (timed kernel!)
 *                4) calls _bench_verify() (untimed FNV-1a verification -> EAX)
 *                5) moves EAX -> EBX, executes HLT
 * ============================================================================ */

    .section .entry, "ax"
    .global _kernel_trampoline
    .global _start

_kernel_trampoline:
    call _bench_kernel          /* 0x00010000: E8 rel32 (5 bytes) */
    ret                         /* 0x00010005: C3       (1 byte)  */
    .balign 16, 0x90            /* pad 0x10006..0x1000F with NOP  */

_start:                         /* 0x00010010 */
    movl $0x00400000, %esp
    cld
    fninit
    call _bench_setup
    call _kernel_trampoline
    call _bench_verify
    movl %eax, %ebx
    hlt
1:
    jmp 1b
