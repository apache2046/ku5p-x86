/* SNAP [/t=<seconds>] [/n=<number>] [/every=<seconds>] [/eip=<from>-<to>] [/any] [/key=<virtual key>] [/wait=<seconds>] [/quit]: stops the machine at an instruction of the running
   program and holds it while the host reads the memory (tools/lab/board/snap.py); then everything goes on. The state is a starting point for the RTL simulator (sim/snap_ckpt.py, sim/tb_ckpt.cpp).

   Stays resident: "start /m snap /t=40", then the program. A snapshot is taken <t> seconds after the start and when the hot key (Scroll Lock) is pressed; the machine then stops in the next timer
   interrupt that meets an instruction of a program (ring 3, address in the range <eip>, 400000-7fffffff unless given) while no other interrupt is in service and the disk is idle. /any: also V86 mode
   and any address in ring 3, for DOS programs. That takes 16-bit parts of Windows, too: for a program with a DOS extender put its range behind /any (DOS/4GW: /any /eip=80000000-bfffffff), and start it
   when SNAP is resident already, or its interrupt table does not lead here. /n: ends after so many snapshots, /quit: after the timed ones.

   How: the gate of the timer interrupt leads to the code below. (Windows 98 lets a program write the interrupt table. Every kind of virtual machine has its own copy: those that are there are all changed,
   a DOS extender gets a copy of a changed one.) Code and data are in 160 KB of memory from the VMM that never move, so the code can use page tables of its own, in which the first 128 MB of linear
   addresses are the physical memory. It
     - saves the registers, x87, control and debug registers, tables, PIC, PIT, CMOS and the display card's address in the block S (offsets: FIELDS);
     - adds up all memory, MB by MB, as the processor sees it: the host adds up what it has read from the DDR4 and can tell whether both are the same;
     - reads 8 MB of other memory: that drives every modified line out of the caches (128 KB, 1 MB) into the DDR4. The reads have to be real misses, one after the other: what the L2 fetches in advance
       only takes the place of unmodified lines (rtl/l2_uram_cache.sv, cln_way), and reading in turn is nearly all fetched in advance. Two pieces of 4 MB, because the first may hold modified lines itself.
       Only then a note at physical address 4F0h says "ready, S is at ...";
     - waits, without writing to memory, until Esc has come from the keyboard (or the time given with /wait is over; F5: runs the test below, then says "ready" again);
     - restores everything and goes to Windows' own timer code, or (MODE bit 0, for the simulator) ends the interrupt itself and returns to the program.
   A simulator starts at the label snap_resume with S in EBX: the same instructions run there as on the board, so nothing hidden (descriptor caches, x87) has to be known.
   Test (MODE bit 1): 40,000 rounds of integer, string, x87 and MMX instructions on two pages of the block with interrupts off. Afterwards the memory of the machine and that of a simulator that started
   from the first snapshot have to be equal in every byte outside the block, and RESULT, too.                                                                  (own code; Windows 98 only) */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>

/* ---- the block: page 0 S, page 1 stack, page 2 code, page 3 page directory, 4..35 page tables of the first 128 MB, 36 and 37 page tables of the block itself, 38 and 39 for the test ---- */
#define NPAGES 40
/* Offsets in S; the assembler part and sim/snap_ckpt.py use the same list */
#define FIELDS \
    F(MAGIC, 0x000)   /* "KU5P-SNAPSHOT-1" */ \
    F(SELF, 0x010)    /* linear address of S */ \
    F(PHYS, 0x014)    /* physical address of S */ \
    F(PAGES, 0x018)   /* size of the block in pages */ \
    F(MEM, 0x01c)     /* memory in MB */ \
    F(SEQ, 0x020)     /* number of the snapshot, from 1 */ \
    F(ARM, 0x024)     /* 1: at the next interrupt that fits */ \
    F(MODE, 0x028)    /* what resume does: bit 0 back to the program without Windows' timer code, bit 1 the test first */ \
    F(STATE, 0x02c)   /* 0 waiting for a trigger, 1 saving, 2 ready, 3 gone on */ \
    F(LO, 0x030)      /* range of addresses that fit */ \
    F(HI, 0x034) \
    F(ANY, 0x038)     /* 1: V86 mode and 16-bit code are fine, too */ \
    F(NOTFS, 0x03c)   /* FS of the thread of this program */ \
    F(TICKS, 0x040)   /* timer interrupts seen */ \
    F(TRIES, 0x044)   /* of them while armed */ \
    F(LAST, 0x048)    /* address of the last one that did not fit */ \
    F(WASH, 0x04c)    /* MB read to empty the caches */ \
    F(SUMS, 0x050)    /* 1: add up the memory */ \
    F(WAIT, 0x054)    /* seconds until it goes on without the host */ \
    F(RESUME, 0x058)  /* linear address of resume */ \
    F(ESP0, 0x05c)    /* stack pointer at resume */ \
    F(CR0, 0x060) \
    F(CR2, 0x064) \
    F(CR3, 0x068) \
    F(CR4, 0x06c) \
    F(DR, 0x070)      /* 0 1 2 3 6 7 */ \
    F(TSC, 0x088) \
    F(GDTR, 0x090)    /* limit (16), base */ \
    F(IDTR, 0x098) \
    F(LDTR, 0x0a0) \
    F(TR, 0x0a2) \
    F(CS0, 0x0a4)     /* ring 0 selectors */ \
    F(SS0, 0x0a6) \
    F(PIC, 0x0a8)     /* IRR ISR IMR of the first, IRR ISR IMR of the second, vector of IRQ0 */ \
    F(PIT, 0x0b0)     /* status (8), count (16 at +2), period (32 at +4) of counter 0 */ \
    F(VGAID, 0x0b8)   /* PCI display card: device and vendor, address of the frame buffer */ \
    F(VGABAR, 0x0bc) \
    F(FRAME, 0x0c0)   /* GS FS ES DS EDI ESI EBP - EBX EDX ECX EAX, EIP CS EFLAGS ESP SS, in V86 mode ES DS FS GS */ \
    F(OLDNOTE, 0x120) /* what was at 4F0h */ \
    F(RESULT, 0x130)  /* of the test: hash, x87, MMX, rounds */ \
    F(FPU, 0x140)     /* FNSAVE */ \
    F(PDIR, 0x1b0)    /* physical address of the page directory */ \
    F(WFROM, 0x1b4)   /* the memory read to empty the caches begins here */ \
    F(CMOS, 0x200) \
    F(SUM, 0x400)     /* two sums (even and odd doublewords) for every MB */
enum {
#define F(n, o) S_##n = o,
    FIELDS
#undef F
    S_END
};
__asm__(
#define F(n, o) ".equ S_" #n ", " #o "\n"
    FIELDS
#undef F
    R"(
    .intel_syntax noprefix
    .text
    .globl _snap_code, _snap_resume, _snap_jump, _snap_end, _gate0
    .p2align 4
_snap_code:                                 # the gate of IRQ0: interrupts are off, ring 0 stack
    pushad
    push ds
    push es
    push fs
    push gs
    cld
    mov ax, ss
    mov ds, ax
    mov es, ax
    call .Lhere
.Lhere:
    pop ebx
    and ebx, 0xfffff000
    sub ebx, 0x2000                         # EBX = S
    inc dword ptr [ebx+S_TICKS]
    cmp dword ptr [ebx+S_ARM], 0
    je .Lchain
    inc dword ptr [ebx+S_TRIES]
    mov eax, [esp+48]                       # does this instruction fit?
    mov [ebx+S_LAST], eax
    test dword ptr [esp+56], 0x20000
    jz .Lring3
    cmp dword ptr [ebx+S_ANY], 0
    je .Lchain
    jmp .Lfits
.Lring3:
    mov cl, [esp+52]
    and cl, 3
    cmp cl, 3
    jne .Lchain
    mov cx, [esp+4]
    cmp cx, [ebx+S_NOTFS]
    je .Lchain
    cmp eax, [ebx+S_LO]
    jb .Lchain
    cmp eax, [ebx+S_HI]
    ja .Lchain
.Lfits:
    mov al, 0x0b                            # nothing but IRQ0 in service?
    out 0x20, al
    in al, 0x20
    mov ah, al
    mov al, 0x0b
    out 0xa0, al
    in al, 0xa0
    xchg al, ah
    push eax
    mov al, 0x0a
    out 0x20, al
    pop eax
    cmp ax, 1
    jne .Lchain
    mov dx, 0x3f6                           # the disk neither busy nor in the middle of a transfer?
    in al, dx
    test al, 0x88
    jnz .Lchain
    mov al, 0x0a                            # and no interrupt of a disk that has not been taken yet? (one that is masked may wait for ever)
    out 0xa0, al
    in al, 0xa0
    mov ah, al
    in al, 0xa1
    not al
    and al, ah
    test al, 0xc0
    jnz .Lchain

    # ---- save ----
    mov dword ptr [ebx+S_ARM], 0
    mov dword ptr [ebx+S_STATE], 1
    inc dword ptr [ebx+S_SEQ]
    mov [ebx+S_ESP0], esp
    mov esi, esp
    lea edi, [ebx+S_FRAME]
    mov ecx, 21
    rep movsd
    rdtsc
    mov [ebx+S_TSC], eax
    mov [ebx+S_TSC+4], edx
    mov eax, cr0
    mov [ebx+S_CR0], eax
    mov eax, cr2
    mov [ebx+S_CR2], eax
    mov eax, cr3
    mov [ebx+S_CR3], eax
    mov eax, cr4
    mov [ebx+S_CR4], eax
    mov eax, dr0
    mov [ebx+S_DR], eax
    mov eax, dr1
    mov [ebx+S_DR+4], eax
    mov eax, dr2
    mov [ebx+S_DR+8], eax
    mov eax, dr3
    mov [ebx+S_DR+12], eax
    mov eax, dr6
    mov [ebx+S_DR+16], eax
    mov eax, dr7
    mov [ebx+S_DR+20], eax
    sgdt [ebx+S_GDTR]
    sidt [ebx+S_IDTR]
    sldt [ebx+S_LDTR]
    str [ebx+S_TR]
    mov word ptr [ebx+S_CS0], cs
    mov word ptr [ebx+S_SS0], ss
    clts
    fnsave [ebx+S_FPU]
    frstor [ebx+S_FPU]
    lea edi, [ebx+S_PIC]                    # PIC: IRR, ISR, mask
    mov dx, 0x20
.Lpic:
    mov al, 0x0a
    out dx, al
    in al, dx
    stosb
    mov al, 0x0b
    out dx, al
    in al, dx
    stosb
    inc edx
    in al, dx
    stosb
    add edx, 0x7f
    cmp edx, 0xa0
    je .Lpic
    mov al, 0x0a
    out 0x20, al
    out 0xa0, al
    mov al, 0xc2                            # PIT: status and count of counter 0, then the largest count within two periods
    out 0x43, al
    in al, 0x40
    mov [ebx+S_PIT], al
    in al, 0x40
    mov ah, al
    in al, 0x40
    xchg al, ah
    mov [ebx+S_PIT+2], ax
    movzx esi, ax                           # ESI the last count, EDI the largest, EBP periods begun
    xor edi, edi
    xor ebp, ebp
    mov ecx, 400000
.Lpit:
    xor eax, eax
    out 0x43, al
    in al, 0x40
    mov ah, al
    in al, 0x40
    xchg al, ah
    movzx edx, ax
    dec edx                                 # (0 is 65536)
    movzx edx, dx
    inc edx
    cmp edx, esi
    jbe .Lnowrap
    inc ebp
.Lnowrap:
    mov esi, edx
    cmp edx, edi
    jbe .Lnotmax
    mov edi, edx
.Lnotmax:
    cmp ebp, 3
    jae .Lpitend
    dec ecx
    jnz .Lpit
.Lpitend:
    mov [ebx+S_PIT+4], edi
    xor ecx, ecx
.Lcmos:
    mov al, cl
    out 0x70, al
    in al, 0x71
    mov [ebx+ecx+S_CMOS], al
    inc ecx
    cmp ecx, 128
    jb .Lcmos
    mov dx, 0xcf8                           # the PCI display card on bus 0
    in eax, dx
    push eax
    xor ecx, ecx
.Lpci:
    mov eax, ecx
    shl eax, 11
    or eax, 0x80000008
    mov dl, 0xf8
    out dx, eax
    mov dl, 0xfc
    in eax, dx
    shr eax, 24
    cmp al, 3
    je .Lcard
    inc ecx
    cmp ecx, 32
    jb .Lpci
    jmp .Lnocard
.Lcard:
    shl ecx, 11
    mov eax, ecx
    or eax, 0x80000000
    mov dl, 0xf8
    out dx, eax
    mov dl, 0xfc
    in eax, dx
    mov [ebx+S_VGAID], eax
    lea eax, [ecx+0x80000010]
    mov dl, 0xf8
    out dx, eax
    mov dl, 0xfc
    in eax, dx
    and eax, 0xfffffff0
    mov [ebx+S_VGABAR], eax
.Lnocard:
    pop eax
    mov dl, 0xf8
    out dx, eax

    # ---- own page tables and stack: memory as the processor sees it, then out of the caches ----
.Lagain:
    lea esp, [ebx+0x2000]
    mov eax, [ebx+S_PDIR]
    mov cr3, eax
    xor eax, eax
    lea edi, [ebx+S_SUM]
    mov ecx, 256
    rep stosd
    cmp dword ptr [ebx+S_SUMS], 0
    je .Lnosums
    xor esi, esi
.Lpage:
    mov ecx, esi
    shr ecx, 12
    lea eax, [ecx-0xa0]                     # (not the display memory and the ROMs)
    cmp eax, 0x60
    jb .Lskip
    mov eax, [ebx+S_PHYS]                   # (not this block)
    shr eax, 12
    sub ecx, eax
    cmp ecx, [ebx+S_PAGES]
    jb .Lskip
    mov edi, esi
    shr edi, 20
    lea edi, [ebx+edi*8+S_SUM]
    mov eax, [edi]
    mov edx, [edi+4]
    mov ecx, 128
.Lline:
    add eax, [esi]
    add edx, [esi+4]
    add eax, [esi+8]
    add edx, [esi+12]
    add eax, [esi+16]
    add edx, [esi+20]
    add eax, [esi+24]
    add edx, [esi+28]
    add esi, 32
    dec ecx
    jnz .Lline
    mov [edi], eax
    mov [edi+4], edx
    jmp .Lnext
.Lskip:
    add esi, 4096
.Lnext:
    mov eax, esi
    shr eax, 20
    cmp eax, [ebx+S_MEM]
    jb .Lpage
.Lnosums:
    mov dword ptr [ebx+S_STATE], 2
    mov esi, 0x4f0                          # what is there now goes into S before the caches are emptied
    lea edi, [ebx+S_OLDNOTE]
    movsd
    movsd
    movsd
    movsd
    call .Lwash
    mov eax, [ebx+S_SEQ]                    # the note: S is there, number, state. The host only believes it when the rest is in the DDR4
    mov ds:[0x4f8], eax
    mov dword ptr ds:[0x4fc], 2
    mov eax, [ebx+S_PHYS]
    mov ds:[0x4f4], eax
    mov dword ptr ds:[0x4f0], 0x50414e53    # "SNAP"
    call .Lnoteout
    lea esi, [ebx+.Lt_ready-_snap_code]     # (as drops the 0x2000 when it is in the brackets, too)
    add esi, 0x2000
    call .Lsay

    # ---- wait for the host; nothing is written to memory ----
    mov ebp, [ebx+S_WAIT]
    xor ecx, ecx
.Lkey:
    in al, 0x64
    test al, 1
    jz .Lnokey
    mov ah, al
    in al, 0x60
    test ah, 0x20                           # (the mouse)
    jnz .Lkey
    cmp al, 0x81                            # Esc released: go on
    je .Lgoon
    cmp al, 0xbf                            # F5 released: the test, then ready again
    jne .Lkey
    or dword ptr [ebx+S_MODE], 2
    jmp .Lgoon
.Lnokey:
    xor eax, eax                            # seconds of the clock
    out 0x70, al
    in al, 0x71
    cmp al, cl
    je .Lkey
    mov cl, al
    dec ebp
    jnz .Lkey
.Lgoon:
    lea esi, [ebx+S_OLDNOTE]                # the note away, also in the DDR4
    mov edi, 0x4f0
    movsd
    movsd
    movsd
    movsd
    call .Lnoteout
    test dword ptr [ebx+S_MODE], 2
    jnz .Lback
    mov dword ptr [ebx+S_STATE], 3
.Lback:
    mov eax, [ebx+S_CR3]
    mov cr3, eax

    # ---- the board goes on here, a simulator starts here: EBX = S, ESP anywhere in the block ----
_snap_resume:
    mov esp, [ebx+S_ESP0]
    mov eax, [ebx+S_CR4]
    mov cr4, eax
    mov eax, [ebx+S_CR2]
    mov cr2, eax
    mov eax, [ebx+S_DR]
    mov dr0, eax
    mov eax, [ebx+S_DR+4]
    mov dr1, eax
    mov eax, [ebx+S_DR+8]
    mov dr2, eax
    mov eax, [ebx+S_DR+12]
    mov dr3, eax
    mov eax, [ebx+S_DR+16]
    mov dr6, eax
    mov eax, [ebx+S_DR+20]
    mov dr7, eax
    mov ecx, 0x10
    mov eax, [ebx+S_TSC]
    mov edx, [ebx+S_TSC+4]
    wrmsr
    clts
    test dword ptr [ebx+S_MODE], 2
    jz .Lnottest
    and dword ptr [ebx+S_MODE], -3
    lea esp, [ebx+0x2000]
    call .Ltest
    inc dword ptr [ebx+S_SEQ]
    jmp .Lagain
.Lnottest:
    frstor [ebx+S_FPU]
    mov eax, [ebx+S_CR0]
    mov cr0, eax
    test dword ptr [ebx+S_MODE], 1
    jnz .Leoi
.Lchain:
    pop gs
    pop fs
    pop es
    pop ds
    popad
_snap_jump:
    .byte 0xe9                              # Windows' own code (the installation fills in the distance)
    .long 0
.Leoi:
    mov al, 0x20                            # end of the interrupt, back to the program
    out 0x20, al
    pop gs
    pop fs
    pop es
    pop ds
    popad
    iretd

.Lwash:                                     # every line of WASH MB, in pieces of 4 MB (16 lines for every set of the L2)
    mov edi, [ebx+S_WFROM]
    mov edx, [ebx+S_WASH]
    shr edx, 2
    jz .Lwashed
.Lpiece:
    mov ebp, 127*32                         # the same line of all pages, then the line before
.Lpass:
    lea esi, [edi+ebp]
    mov ecx, 1024
.Lwashl:
    mov eax, [esi]
    and eax, 0                              # (the next address waits for these data)
    lea esi, [esi+eax+4096]
    dec ecx
    jnz .Lwashl
    sub ebp, 32
    jns .Lpass
    add edi, 0x400000
    dec edx
    jnz .Lpiece
.Lwashed:
    ret

.Lnoteout:                                  # the line of the note alone: 32 other lines of its set, one after the other
    mov esi, [ebx+S_WFROM]
    add esi, 0x4e0
    mov ecx, 32
.Lout:
    mov eax, [esi]
    and eax, 0
    lea esi, [esi+eax+0x40000]
    dec ecx
    jnz .Lout
    ret

.Lsay:                                      # text at ESI to port E9h, number of the snapshot, address of S
    lodsb
    test al, al
    jz .Lsaynum
    out 0xe9, al
    jmp .Lsay
.Lsaynum:
    mov edx, [ebx+S_SEQ]
    call .Lhex
    mov edx, [ebx+S_PHYS]
    call .Lhex
    mov al, 10
    out 0xe9, al
    ret
.Lhex:
    mov al, 32
    out 0xe9, al
    mov ecx, 8
.Ldigit:
    rol edx, 4
    mov al, dl
    and al, 15
    add al, 48
    cmp al, 58
    jb .Ldec
    add al, 39
.Ldec:
    out 0xe9, al
    dec ecx
    jnz .Ldigit
    ret
.Lt_ready: .asciz "SNAP ready"

    # ---- the test: 40,000 rounds; only defined flags are used ----
.Ltest:
    lea edi, [ebx+38*4096]                  # two pages of pseudo random numbers
    mov ecx, 2048
    mov eax, 0x12345678
.Lfill:
    imul eax, eax, 1103515245
    add eax, 12345
    stosd
    dec ecx
    jnz .Lfill
    fninit
    fldln2
    fldpi
    lea ebp, [ebx+38*4096]
    mov ecx, 40000
    mov esi, 0x9e3779b9                     # hash
.Lround:
    mov eax, esi                            # an address in the pages, any alignment
    and eax, 0x1fef
    mov edx, [ebp+eax]
    xor edx, esi
    rol edx, 7
    adc edx, ecx
    mov [ebp+eax+3], dx
    movzx edi, byte ptr [ebp+eax+4]
    imul edi, esi
    add esi, edi
    xor esi, edx
    mov eax, esi
    or eax, 1
    xchg eax, edx                           # EDX odd: a divisor
    push edx
    mul dword ptr [esp]
    mov edi, edx
    pop edx
    push edx
    xor edx, edx
    div dword ptr [esp]
    pop edx
    add esi, edi
    lea esi, [esi+eax*2+1]
    test ecx, 63
    jnz .Lnoblock
    push ecx                                # a string move across the page boundary, x87
    push esi
    push edi
    mov eax, esi
    and eax, 0xff
    lea esi, [ebp+eax+0xf40]
    lea edi, [ebp+eax+0x1100]
    mov ecx, 77
    rep movsd
    movsb
    pop edi
    pop esi
    pop ecx
    push esi
    and dword ptr [esp], 0x7fffffff
    fiadd dword ptr [esp]
    fsqrt
    fmul st, st(1)
    fld st
    fistp qword ptr [ebp+0x1ff0]
    pop eax
    xor esi, [ebp+0x1ff0]
.Lnoblock:
    dec ecx
    jnz .Lround
    fstp qword ptr [ebx+S_RESULT+4]
    emms
    movd mm0, esi                           # MMX: a sum of products over the pages
    pxor mm1, mm1
    xor ecx, ecx
.Lmmx:
    movq mm2, [ebp+ecx]
    movq mm3, mm2
    pmaddwd mm2, mm3
    paddd mm1, mm2
    paddusb mm0, mm3
    pxor mm1, mm0
    add ecx, 8
    cmp ecx, 0x1ff0
    jb .Lmmx
    movd eax, mm1
    psrlq mm1, 32
    movd edx, mm1
    xor eax, edx
    mov [ebx+S_RESULT+12], eax
    emms
    mov [ebx+S_RESULT], esi
    ret
_snap_end:

_gate0:                                     # vector 5 while this program calls a function in ring 0
    pushad
    push ds
    push es
    cld
    mov ax, ss
    mov ds, ax
    mov es, ax
    call dword ptr [_r0fn]
    pop es
    pop ds
    popad
    iretd
    .att_syntax prefix
)");
extern unsigned char snap_code[], snap_resume[], snap_jump[], snap_end[]; extern void gate0(void);

static DWORD *idt, *blk, phys, tabs[64], jumpto; static int ntabs; void (*r0fn)(void); static DWORD buf[1024], par[8];
static void say(const char *f, ...) { char b[400]; va_list a; int i; va_start(a, f); vsprintf(b, f, a); va_end(a); printf("%s", b); fflush(stdout); for (i = 0; b[i]; i++) __asm__ volatile("outb %0, %1" : : "a"(b[i]), "Nd"((unsigned short)0xE9)); }
/* runs f in ring 0, interrupts off: vector 5 (BOUND, nobody uses it) is an interrupt gate for the few instructions around the INT */
static void r0(void (*f)(void)) { DWORD *g = idt + 10, a = g[0], b = g[1], h = (DWORD)gate0; r0fn = f; g[0] = 0x00280000 | (h & 0xFFFF); g[1] = (h & 0xFFFF0000) | 0xEE00; __asm__ volatile("int $5" : : : "memory"); g[0] = a; g[1] = b; }
static DWORD target(DWORD *t, int v) { return (t[2 * v] & 0xFFFF) | (t[2 * v + 1] & 0xFFFF0000); }
static void aim(DWORD *t, int v, DWORD a) { t[2 * v] = (t[2 * v] & 0xFFFF0000) | (a & 0xFFFF); t[2 * v + 1] = (t[2 * v + 1] & 0xFFFF) | (a & 0xFFFF0000); }

static void alloc0(void) {              /* _PageAllocate(pages, PG_SYS, 0, 0, 0, highest page number + 1, &phys, zeroed | aligned | contiguous | fixed): these pages never move */
    __asm__ volatile("sti\n pushl $15\n pushl %1\n pushl $0x100000\n pushl $0\n pushl $0\n pushl $0\n pushl $1\n pushl %2\n int $0x20\n .long 0x00010053\n addl $32, %%esp\n cli" : "=a"(blk) : "r"(&phys), "i"(NPAGES) : "ecx", "edx", "memory", "cc"); }
static void copy0(void) { memcpy(buf, blk, 4096); }
static void hook0(void) { int i; for (i = 0; i < ntabs; i++) aim((DWORD *)tabs[i], par[0], (DWORD)blk + 0x2000); }
static void unhook0(void) { int i; for (i = 0; i < ntabs; i++) if (target((DWORD *)tabs[i], par[0]) == (DWORD)blk + 0x2000) aim((DWORD *)tabs[i], par[0], jumpto); }
static void arm0(void) { blk[S_TRIES / 4] = 0; blk[S_STATE / 4] = 0; blk[S_ARM / 4] = par[1]; }
static void setup0(void) {
    DWORD *pd = blk + 3 * 1024, *pt = blk + 4 * 1024, *own = blk + 36 * 1024, i, lin = (DWORD)blk, c = lin + 0x2000;
    memcpy(blk + 2 * 1024, snap_code, snap_end - snap_code); *(DWORD *)(c + (snap_jump - snap_code) + 1) = jumpto - (c + (snap_jump - snap_code) + 5);
    for (i = 0; i < 32 * 1024; i++) pt[i] = i << 12 | 0x63;                                                       /* present, writable, accessed and dirty already: the processor never writes to these tables */
    for (i = 0; i < 32; i++) pd[i] = (phys + (4 + i) * 4096) | 0x63;
    for (i = 0; i < NPAGES; i++) own[((lin >> 12) & 1023) + i] = (phys + i * 4096) | 0x63;                         /* (may go on in the second table) */
    pd[lin >> 22] = (phys + 36 * 4096) | 0x63; pd[(lin >> 22) + 1] = (phys + 37 * 4096) | 0x63;
    memcpy(blk, "KU5P-SNAPSHOT-1", 16);
#define S(n) blk[S_##n / 4]
    S(SELF) = lin; S(PHYS) = phys; S(PAGES) = NPAGES; S(MEM) = par[2]; S(LO) = par[3]; S(HI) = par[4]; S(ANY) = par[5]; S(NOTFS) = par[6]; S(WAIT) = par[7]; S(WASH) = 8; S(SUMS) = 1;
    S(RESUME) = c + (snap_resume - snap_code); S(PDIR) = phys + 3 * 4096; S(WFROM) = phys < 64 << 20 ? 80 << 20 : 16 << 20; ((BYTE *)blk)[S_PIC + 6] = par[0]; }

/* the interrupt tables of the other kinds of virtual machines (DOS boxes): 16 gates like those of the hardware interrupts here, and the same gates for the exceptions 0, 6 and 8 */
static void findtabs(int v) {
    DWORD a, *p, *e; int k; tabs[0] = (DWORD)idt; ntabs = 1;
    for (a = 0xC0001000; a < 0xC0200000; a += 4096) {
        if (IsBadReadPtr((void *)a, 4096)) continue;
        for (p = (DWORD *)a, e = p + 1024; p < e; p++) {
            if (p[0] != idt[2 * v] || ((DWORD)(p + 32) & ~4095) != a && IsBadReadPtr(p, 128)) continue;
            for (k = 0; k < 32 && p[k] == idt[2 * v + k]; k++);
            if (k < 32 || p - 2 * v == idt || IsBadReadPtr(p - 2 * v, 128)) continue;
            for (k = 0; k < 9; k++) if ((k == 0 || k == 6 || k == 8) && (p[2 * (k - v)] != idt[2 * k] || p[2 * (k - v) + 1] != idt[2 * k + 1])) break;
            if (k == 9 && ntabs < 64) tabs[ntabs++] = (DWORD)(p - 2 * v);
        }
    }
}
static volatile int stop; static BOOL WINAPI ctrl(DWORD t) { stop = 1; Sleep(1500); return TRUE; }
static int opt(char *a, const char *n, char **v) { int l = strlen(n); if ((*a != '/' && *a != '-') || strnicmp(a + 1, n, l)) return 0; a += l + 1; *v = *a == '=' ? a + 1 : a; return *a == '=' || !*a; }

int main(int argc, char **argv) {
    struct { WORD l; DWORD b; } __attribute__((packed)) t; MEMORYSTATUS m; char *v; int i, n = 0, key = VK_SCROLL, done = 0, armed = 0, was = 1, quit = 0; double at = -1, every = 0; DWORD t0 = GetTickCount(), t1 = 0, seq = 0; WORD fs;
    par[0] = 0x50; par[3] = 0x400000; par[4] = 0x7FFFFFFF; par[5] = 0; par[7] = 300;
    for (i = 1; i < argc; i++) {
        if (opt(argv[i], "t", &v)) at = atof(v); else if (opt(argv[i], "n", &v)) n = atoi(v); else if (opt(argv[i], "every", &v)) every = atof(v); else if (opt(argv[i], "key", &v)) key = strtoul(v, NULL, 0);
        else if (opt(argv[i], "eip", &v)) { par[3] = strtoul(v, &v, 16); if (*v == '-') par[4] = strtoul(v + 1, NULL, 16); } else if (opt(argv[i], "any", &v)) { par[5] = 1; par[3] = 0; par[4] = 0xFFFFFFFF; }
        else if (opt(argv[i], "wait", &v)) par[7] = atoi(v); else if (opt(argv[i], "quit", &v)) quit = 1;
        else { printf("SNAP [/t=<seconds>] [/n=<number>] [/every=<seconds>] [/eip=<from>-<to>] [/any] [/key=<virtual key>] [/wait=<seconds>] [/quit]\nTakes snapshots of the machine for tools/lab/board/snap.py: after <t> seconds, and with Scroll Lock.\n"); return 1; }
    }
    if ((LONG)GetVersion() >= 0 || LOBYTE(GetVersion()) != 4) { printf("only for Windows 95 and 98\n"); return 1; }
    __asm__ volatile("sidt %0" : "=m"(t)); __asm__ volatile("movw %%fs, %0" : "=r"(fs)); idt = (DWORD *)t.b; par[6] = fs;
    if (t.l < 8 * 0x60 - 1 || IsBadWritePtr(idt, t.l + 1)) { say("SNAP: the interrupt table at %08lx cannot be changed\n", t.b); return 2; }
    memset(&m, 0, sizeof m); m.dwLength = sizeof m; GlobalMemoryStatus(&m); par[2] = (((m.dwTotalPhys - 1) >> 20) + 4) & ~3;
    if (par[2] > 128) { say("SNAP: %lu MB of memory, only the first 128 are looked at\n", par[2]); par[2] = 128; }
    jumpto = target(idt, par[0]);
    for (i = 0; i < 16; i++) if ((idt[2 * (par[0] + i) + 1] & 0xFFFF) != 0x8E00 || idt[2 * (par[0] + i)] >> 16 != 0x28) { say("SNAP: vector %lx is not a hardware interrupt here\n", par[0] + i); return 3; }
    findtabs(par[0]); r0(alloc0);
    if (!blk || !phys) { say("SNAP: no memory\n"); return 4; }
    r0(setup0); SetConsoleCtrlHandler(ctrl, TRUE); SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS); SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL); r0(hook0);
    say("SNAP: resident at %08lx, physical %08lx, %lu MB, %d interrupt tables, timer code %08lx\n", (DWORD)blk, phys, par[2], ntabs, jumpto);
    Sleep(500); r0(copy0); if (!buf[S_TICKS / 4]) { r0(unhook0); say("SNAP: no timer interrupts seen\n"); return 5; }
    RegisterHotKey(NULL, 1, 0, key);                                                                              /* (the state of a key is not always visible while another program has the keyboard) */
    while (!stop) {
        DWORD now = GetTickCount(); int k = (GetAsyncKeyState(key) & 0x8000) != 0; MSG q;
        while (PeekMessage(&q, NULL, 0, 0, PM_REMOVE)) if (q.message == WM_HOTKEY) { k = 1; was = 0; }
        if (k && !was && !armed) { Sleep(300); now = GetTickCount(); }                                              /* (the release of the key must not fall into the stop: Windows would take it for held) */
        if (!armed && ((k && !was) || (at >= 0 && now - t0 >= at * 1000))) { armed = 1; at = every > 0 ? at + every : -1; if (every > 0 && at * 1000 < now - t0) at = (now - t0) / 1000.0 + every; t1 = now; par[1] = 1; r0(arm0); }
        was = k; Sleep(armed ? 50 : 10); if (!armed) continue;
        r0(copy0);
        if (buf[S_SEQ / 4] != seq && buf[S_STATE / 4] == 3) {
            seq = buf[S_SEQ / 4]; armed = 0; done++; say("SNAP: number %lu at %04lx:%08lx, went on\n", seq, buf[S_FRAME / 4 + 13] & 0xFFFF, buf[S_FRAME / 4 + 12]);
            if ((n && done >= n) || (quit && at < 0)) break;
        } else if (now - t1 > 60000) { armed = 0; par[1] = 0; r0(arm0); say("SNAP: no instruction in %08lx-%08lx within a minute; %lu interrupts, the last one at %08lx\n", par[3], par[4], buf[S_TRIES / 4], buf[S_LAST / 4]); }
    }
    r0(unhook0); say("SNAP: ends after %d snapshots\n", done); return 0;                                            /* (the block stays: a program that has copied an interrupt table may still use it) */
}
