/* MKLNK [list]: makes shortcuts on the desktop of Windows 98 from a list (default D:\ICONS\ICONS.LST), one per line, fields separated by |:
      title | program | arguments | directory | icon file | number of the icon in it | 1 normal, 7 minimized
   Lines that begin with ! are commands that are run first and waited for (regedit /s ...). A shortcut whose program is not there is not made. Result: D:\ICONS\ICONS.LOG
   The shell's own IShellLink is used, so that the .lnk files hold what Windows 98 expects in them (item list, short names). */
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
static const GUID cShellLink = {0x00021401, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}, iShellLinkA = {0x000214EE, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}}, iPersistFile = {0x0000010B, 0, 0, {0xC0, 0, 0, 0, 0, 0, 0, 0x46}};
typedef HRESULT (WINAPI *CI)(void *); typedef HRESULT (WINAPI *CC)(const GUID *, void *, DWORD, const GUID *, void **); typedef void (WINAPI *CN)(LONG, UINT, const void *, const void *);

int main(int argc, char **argv) {
    char line[1024], desk[300], *f[8], path[600], *p; WCHAR w[600]; DWORD n = sizeof desk; HKEY k; int i, made = 0, bad = 0;
    HMODULE o = LoadLibrary("OLE32.DLL"), s = LoadLibrary("SHELL32.DLL"); CI ci = (CI)GetProcAddress(o, "CoInitialize"); CC cc = (CC)GetProcAddress(o, "CoCreateInstance"); CN cn = (CN)GetProcAddress(s, "SHChangeNotify");
    FILE *l = fopen(argc > 1 ? argv[1] : "D:\\ICONS\\ICONS.LST", "r"), *g = fopen("D:\\ICONS\\ICONS.LOG", "w");
    if (!l || !g || !ci || !cc) { printf("no list or no OLE\n"); return 1; }
    if (RegOpenKeyEx(HKEY_CURRENT_USER, "Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\Shell Folders", 0, KEY_READ, &k) || RegQueryValueEx(k, "Desktop", 0, 0, (BYTE *)desk, &n)) strcpy(desk, "C:\\WINDOWS\\Desktop");
    ci(0); fprintf(g, "desktop %s\n", desk);
    while (fgets(line, sizeof line, l)) {
        IShellLinkA *a = 0; IPersistFile *q = 0; HRESULT r;
        line[strcspn(line, "\r\n")] = 0; if (!line[0]) continue;
        if (line[0] == '!') {
            STARTUPINFO si; PROCESS_INFORMATION pi; memset(&si, 0, sizeof si); si.cb = sizeof si;
            if (CreateProcess(0, line + 1, 0, 0, 0, 0, 0, 0, &si, &pi)) { WaitForSingleObject(pi.hProcess, 20000); fprintf(g, "ran %s\n", line + 1); } else { fprintf(g, "NOT RUN %s (%lu)\n", line + 1, GetLastError()); bad++; }
            continue;
        }
        for (i = 0, p = line; i < 8; i++) { f[i] = p; if (p && (p = strchr(p, '|'))) *p++ = 0; if (!f[i]) f[i] = ""; }
        if (GetFileAttributes(f[1]) == 0xFFFFFFFF) { fprintf(g, "NO PROGRAM %s: %s\n", f[0], f[1]); bad++; continue; }
        r = cc(&cShellLink, 0, CLSCTX_INPROC_SERVER, &iShellLinkA, (void **)&a);
        if (r >= 0) { a->lpVtbl->SetPath(a, f[1]); a->lpVtbl->SetArguments(a, f[2]); a->lpVtbl->SetWorkingDirectory(a, f[3]); a->lpVtbl->SetDescription(a, f[0]); if (f[4][0]) a->lpVtbl->SetIconLocation(a, f[4], atoi(f[5])); if (atoi(f[6])) a->lpVtbl->SetShowCmd(a, atoi(f[6])); r = a->lpVtbl->QueryInterface(a, &iPersistFile, (void **)&q); }
        wsprintf(path, "%s\\%s.lnk", desk, f[0]); MultiByteToWideChar(CP_ACP, 0, path, -1, w, 600);
        if (r >= 0) r = q->lpVtbl->Save(q, w, TRUE);
        if (q) q->lpVtbl->Release(q); if (a) a->lpVtbl->Release(a);
        if (r >= 0) { made++; fprintf(g, "ok %s\n", f[0]); if (cn) cn(SHCNE_CREATE, SHCNF_PATHA, path, 0); } else { bad++; fprintf(g, "FAILED %s %08lx\n", f[0], (long)r); }
    }
    fprintf(g, "%d shortcuts, %d problems\n", made, bad); printf("%d shortcuts, %d problems\n", made, bad); return bad != 0;
}
