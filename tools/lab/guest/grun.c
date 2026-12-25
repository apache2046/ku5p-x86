/* GRUN <seconds> <program and arguments>: start a program; when the time is over end it and everything it has started, and restore the display mode.
   So a series of games always starts from a clean desktop. GRUN <seconds> - starts nothing: ends what somebody else starts in that time (an icon on the desktop).
   (Win98: Toolhelp32 from KERNEL32) */
#include <windows.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef HANDLE (WINAPI *SNAP)(DWORD, DWORD);
typedef BOOL (WINAPI *P32)(HANDLE, PROCESSENTRY32 *);
static SNAP fsnap; static P32 ffirst, fnext;
static DWORD old[256]; static int nold;
static int list(DWORD *p, char n[][64], int max) {
    PROCESSENTRY32 e; HANDLE s = fsnap(TH32CS_SNAPPROCESS, 0); int k = 0; e.dwSize = sizeof e;
    if (s == (HANDLE)-1) return 0;
    if (ffirst(s, &e)) do { char *b = strrchr(e.szExeFile, '\\'); if (k < max) { p[k] = e.th32ProcessID; if (n) { strncpy(n[k], b ? b + 1 : e.szExeFile, 63); n[k][63] = 0; } k++; } } while (fnext(s, &e));
    CloseHandle(s); return k;
}
static int stays(char *n) { return !stricmp(n, "DDHELP.EXE") || !stricmp(n, "RPCSS.EXE"); }      /* these clean up behind a DirectDraw program and stay */
static BOOL CALLBACK closew(HWND h, LPARAM l) { DWORD p = 0; GetWindowThreadProcessId(h, &p); if (p == (DWORD)l) PostMessage(h, WM_CLOSE, 0, 0); return TRUE; }
int main(int argc, char **argv) {
    STARTUPINFO si; PROCESS_INFORMATION pi; char cmd[1000]; int sec, i, j, n, round, nmine; DWORD now[256], mine[256]; static char nm[256][64]; HMODULE k = GetModuleHandle("KERNEL32.DLL"); DWORD t0;
    if (argc < 3) { printf("GRUN <seconds> <program> [arguments]\n"); return 1; }
    fsnap = (SNAP)GetProcAddress(k, "CreateToolhelp32Snapshot"); ffirst = (P32)GetProcAddress(k, "Process32First"); fnext = (P32)GetProcAddress(k, "Process32Next");
    if (!fsnap) { printf("no Toolhelp32\n"); return 1; }
    sec = atoi(argv[1]); cmd[0] = 0;
    for (i = 2; i < argc; i++) { if (i > 2) strcat(cmd, " "); strcat(cmd, argv[i]); }
    nold = list(old, NULL, 256); memset(&si, 0, sizeof si); si.cb = sizeof si;
    if (!strcmp(argv[2], "-")) { Sleep(sec * 1000); goto over; }
    if (!CreateProcess(NULL, cmd, NULL, NULL, FALSE, 0, NULL, NULL, &si, &pi)) { printf("cannot start %s (%lu)\n", cmd, GetLastError()); return 2; }
    t0 = GetTickCount(); i = WaitForSingleObject(pi.hProcess, sec * 1000);
    printf("%s: %s after %lu ms\n", cmd, i == WAIT_TIMEOUT ? "stopped" : "ended", GetTickCount() - t0);
    if (i != WAIT_TIMEOUT) while (GetTickCount() - t0 < (DWORD)sec * 1000) {       /* a launcher that ends at once: its child is the game */
        n = list(now, nm, 256); for (i = j = 0; i < n; i++) { int o; for (o = 0; o < nold && old[o] != now[i]; o++); if (o == nold && !stays(nm[i])) j++; }
        if (!j) return 0;                                                          /* nothing left of it: what comes now was started by somebody else (the next game), leave it alone */
        Sleep(500);
    }
over:
    nmine = list(mine, NULL, 256);          /* only these: a game that is started while this is still at work belongs to somebody else */
    for (round = 0; round < 4; round++) {
        n = list(now, nm, 256);
        for (i = 0; i < n; i++) {
            HANDLE h; for (j = 0; j < nold && old[j] != now[i]; j++);
            if (j < nold || now[i] == GetCurrentProcessId()) continue;
            for (j = 0; j < nmine && mine[j] != now[i]; j++);
            if (j == nmine) continue;
            if (stays(nm[i])) continue;
            if (round == 0) { EnumWindows(closew, (LPARAM)now[i]); if (!stricmp(nm[i], "WINOA386.MOD")) continue; }
            h = OpenProcess(PROCESS_TERMINATE, FALSE, now[i]); printf("  end %s: %s\n", nm[i], h && TerminateProcess(h, 99) ? "ok" : "no"); if (h) CloseHandle(h);
        }
        Sleep(1200);
    }
    ChangeDisplaySettings(NULL, 0); return 0;
}
