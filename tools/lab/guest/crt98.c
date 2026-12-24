/* crt98.c - start-up code for test programs on Windows 98: only MSVCRT.DLL and KERNEL32.DLL, nothing of the mingw-w64 start-up files (they import functions that Windows 98 has not) */
extern int main(int, char **); void __cdecl exit(int); int __cdecl __getmainargs(int *, char ***, char ***, int, int *);
void __main(void) {}
__attribute__((force_align_arg_pointer)) void start98(void) { int c = 0, m = 0; char **v = 0, **e = 0; __getmainargs(&c, &v, &e, 0, &m); exit(main(c, v)); }
