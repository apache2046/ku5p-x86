#ifndef CRT_LIB_H
#define CRT_LIB_H

#include <stddef.h>
#include <stdint.h>

typedef int32_t  nb_int32;
typedef uint32_t nb_u32;
typedef uint16_t nb_u16;
typedef uint8_t  nb_u8;

/* Freestanding memory/string routines (also linked as libc symbols) */
void *memcpy(void *dst, const void *src, size_t n);
void *memmove(void *dst, const void *src, size_t n);
void *memset(void *dst, int c, size_t n);
int   memcmp(const void *a, const void *b, size_t n);
int   strncmp(const char *a, const char *b, size_t n);
int   strcmp(const char *a, const char *b);
char *strcpy(char *dst, const char *src);
int   abs(int x);

/* Official BYTEmark / nbench 2.2.3 RNG (misc.c) */
nb_int32 nb_randnum(nb_int32 lngval);
nb_int32 nb_randwc(nb_int32 num);
nb_u32   nb_abs_randwc(nb_u32 num);

/* Pure-C hardware-x87 IEEE-754 double-precision math helpers */
double nb_fabs(double x);
double nb_exp(double x);
double nb_log(double x);
double nb_sin(double x);
double nb_cos(double x);
double nb_pow(double x, double y);

/* Deterministic FNV-1a checksum helpers (for bit-exact Unicorn verification) */
static inline uint32_t fnv_init(void) { return 0x811c9dc5u; }
static inline uint32_t fnv_u8(uint32_t h, uint8_t b) {
    return (h ^ (uint32_t)b) * 0x01000193u;
}
static inline uint32_t fnv_u32(uint32_t h, uint32_t v) {
    return (h ^ v) * 0x01000193u;
}
static inline uint32_t fnv_f64(uint32_t h, double d) {
    union { double d; uint32_t u[2]; } cvt;
    cvt.d = d;
    h = fnv_u32(h, cvt.u[0]);
    h = fnv_u32(h, cvt.u[1]);
    return h;
}

/* Required benchmark entry points (implemented by each payload) */
void     bench_setup(void);
void     bench_kernel(void);
uint32_t bench_verify(void);

#endif /* CRT_LIB_H */
