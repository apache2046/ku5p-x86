Linux on the FPGA PC
====================
This is CrunchBang++ 9 (Debian 9, i686), cut down for a PC with 128 MB
of memory and a processor of the class of a Pentium II.

User ku5, password ku5.  root: password ku5.  sudo asks for nothing.

Menu: right click on the desktop, or the first button of the panel.
  Win+T terminal     Win+E files       Win+G editor    Win+R run ...
  Alt+Tab next window                  Alt+F4 close the window
  Win+Up / Win+Down  louder / softer   Win+Space menu

Games: menu Games, or in a terminal  ku5-game NAME
  doom heretic hexen freedoom1 freedoom2 quake openttd supertux
  Doom, Heretic, Hexen: Ctrl fires, Space opens doors, F10 and Y ends
  the game (during the game Alt+F4 goes to the game).  Quake: Esc, Quit.
Compiler: gcc, g++, make, gdb.
CD: menu Tools, "Open the CD".
Self test of the PC: menu Tools, or  sudo /root/selftest.sh
  (some minutes; the result also goes to COM1)

Before you switch off: menu "Shut down", then wait for "System halted".
The PC cannot switch itself off.

Sources and licences:
  /usr/local/share/doc/ku5/SOURCES.txt  and  /usr/share/doc/*/copyright


FPGA 电脑上的 Linux
===================
CrunchBang++ 9（Debian 9，i686），为 128 MB 内存、
相当于奔腾 II 的处理器裁剪。

用户 ku5，密码 ku5。root 的密码也是 ku5。sudo 不用输密码。

菜单：在桌面上点右键，或点面板上第一个按钮。
  Win+T 终端    Win+E 文件    Win+G 编辑器    Win+R 运行
  Alt+Tab 换窗口    Alt+F4 关窗口    Win+↑ / Win+↓ 音量

游戏：菜单 Games，或在终端里输入  ku5-game 名字（名字见上面）。
  Doom 一类：Ctrl 开火，空格开门，F10 再按 Y 退出。Quake：Esc → Quit。
编译器：gcc、g++、make、gdb。
光盘：菜单 Tools → Open the CD。
整机自检：菜单 Tools → Self test，或  sudo /root/selftest.sh
  （几分钟，结果同时从串口 COM1 送出）

关机：菜单 Shut down，等屏幕上出现 “System halted” 再断电
（这台 PC 不能自己断电）。
