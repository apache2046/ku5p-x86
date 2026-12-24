/* SPIN <seconds>: keeps known values in all registers, in x87 and in flags, and checks them in a loop: a snapshot (snap.c) must not change anything for the program it stops. Result on the screen and on port E9h */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static void out(const char *b) { int i; printf("%s", b); fflush(stdout); for (i = 0; b[i]; i++) __asm__ volatile("outb %0, %1" : : "a"(b[i]), "Nd"((unsigned short)0xE9)); }
unsigned bad, loops; static unsigned char fp0[108], fp1[108];
/* 1,000,000 rounds: EAX counts, the others keep 11111111 22222222 ...; ESP is checked at the end */
void spin1(void);
__asm__(".globl _spin1\n_spin1:\n pushal\n movl %esp, save\n movl $0x11111111, %ebx\n movl $0x22222222, %ecx\n movl $0x33333333, %edx\n movl $0x44444444, %esi\n movl $0x55555555, %edi\n movl $0x66666666, %ebp\n movl $1000000, %eax\n .globl _spinl\n_spinl:\n"
        " cmpl $0x11111111, %ebx\n jne 9f\n cmpl $0x22222222, %ecx\n jne 9f\n cmpl $0x33333333, %edx\n jne 9f\n cmpl $0x44444444, %esi\n jne 9f\n cmpl $0x55555555, %edi\n jne 9f\n cmpl $0x66666666, %ebp\n jne 9f\n cmpl save, %esp\n jne 9f\n incl _loops\n decl %eax\n jnz _spinl\n popal\n ret\n9: incl _bad\n movl save, %esp\n popal\n ret\n .data\nsave: .long 0\n .text\n");
int main(int c, char **v) {
    int s = c > 1 ? atoi(v[1]) : 10; DWORD t0 = GetTickCount(); char b[200]; unsigned n = 0; double x[8]; int i; WORD fs0, fs1;
    for (i = 0; i < 8; i++) x[i] = 1.0 / (i + 3); __asm__ volatile("movw %%fs, %0" : "=r"(fs0));
    __asm__ volatile("fninit\n fldl (%0)\n fldl 8(%0)\n fldl 16(%0)\n fldpi\n fldl2t" : : "r"(x)); __asm__ volatile("fnsave %0\n frstor %0" : "=m"(fp0));
    sprintf(b, "SPIN: loop at %08lx, counter at %08lx\n", (DWORD)&spin1, (DWORD)&loops); out(b);
    while (GetTickCount() - t0 < (DWORD)s * 1000) { spin1(); n++; __asm__ volatile("fnsave %0\n frstor %0" : "=m"(fp1)); if (memcmp(fp0, fp1, 12) || memcmp(fp0 + 28, fp1 + 28, 80)) bad |= 0x10000; __asm__ volatile("movw %%fs, %0" : "=r"(fs1)); if (fs1 != fs0) bad |= 0x100000; }
    sprintf(b, "SPIN: %u million rounds, %s (%x)\n", n, bad || loops != n * 1000000 ? "WRONG" : "all values kept", bad); out(b); return bad != 0;
}
