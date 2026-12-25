/* RUNDOS <directory> <command> [arguments]: starts a DOS program full screen in its directory; its window closes when it ends. For shortcuts on the desktop: the shell of Windows 98
   does not take an .lnk to a DOS program (it wants a .pif), and COMMAND.COM /c does not get its arguments from one. (PE subsystem: WINDOWS, no window of its own) */
#include <windows.h>
#include <string.h>

int main(int argc, char **argv) {
    STARTUPINFO si; PROCESS_INFORMATION pi; char cmd[600], sys[300]; int i;
    if (argc < 3) { MessageBox(0, "RUNDOS <directory> <command> [arguments]", "RUNDOS", MB_OK); return 1; }
    if (!SetCurrentDirectory(argv[1])) { MessageBox(0, argv[1], "RUNDOS: there is no such directory", MB_OK); return 1; }
    if (!GetEnvironmentVariable("COMSPEC", sys, sizeof sys)) strcpy(sys, "C:\\COMMAND.COM");
    strcpy(cmd, sys); strcat(cmd, " /c"); for (i = 2; i < argc; i++) { strcat(cmd, " "); strcat(cmd, argv[i]); }
    memset(&si, 0, sizeof si); si.cb = sizeof si; si.dwFlags = STARTF_RUNFULLSCREEN; si.lpTitle = argv[2];
    if (!CreateProcess(0, cmd, 0, 0, FALSE, CREATE_NEW_CONSOLE, 0, argv[1], &si, &pi)) { MessageBox(0, cmd, "RUNDOS: cannot start", MB_OK); return 2; }
    return 0;
}
