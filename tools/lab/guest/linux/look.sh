#!/bin/bash
# the look of the desktop: settings that are made from files of the distribution (called by stage_c.sh, before the user is created)
set -e
R=/w/root; K=$R/etc/skel
# nothing of the original profile for programs that are not here
( cd $K; rm -rf .config/gigolo .config/google-chrome .config/chromium .config/xfce4 .config/Terminal .config/terminator .config/hexchat .config/dmenu .config/nitrogen .config/compton.conf .config/Trolltech.conf .config/gsimplecal .conkyrc .cbpp-user-setup .pbuilderrc .local templates .gtkrc-2.0.mine .config/openbox/autostart )
cat > $K/.gtkrc-2.0 <<'EOF'
gtk-theme-name="Clearlooks"
gtk-icon-theme-name="gnome"
gtk-font-name="DejaVu Sans 9"
gtk-cursor-theme-name="DMZ-White"
gtk-toolbar-style=GTK_TOOLBAR_ICONS
gtk-menu-images=1
gtk-enable-animations=0
EOF
mkdir -p $K/.config/gtk-3.0 $K/.config/openbox $K/.config/geany
printf '[Settings]\ngtk-theme-name=Adwaita\ngtk-icon-theme-name=gnome\ngtk-font-name=DejaVu Sans 9\ngtk-cursor-theme-name=DMZ-White\ngtk-enable-animations=0\n' > $K/.config/gtk-3.0/settings.ini
cat > $K/.Xresources <<'EOF'
Xcursor.theme: DMZ-White
Xft.dpi: 96
XTerm*faceName: DejaVu Sans Mono
XTerm*faceSize: 9
XTerm*geometry: 90x28
XTerm*background: #101820
XTerm*foreground: #d8e0e8
XTerm*cursorColor: #ffd040
XTerm*saveLines: 2000
XTerm*scrollBar: false
XTerm*utf8: 1
XTerm*selectToClipboard: true
XTerm*metaSendsEscape: true
XTerm*color4: #5c8fd6
XTerm*color12: #8fb8f0
XTerm.termName: xterm-256color
EOF
# Openbox: its own default file with our theme, fonts, two desktops, more keys
python2.7 - "$R/etc/xdg/openbox/rc.xml" "$K/.config/openbox/rc.xml" 2>/dev/null <<'EOF' || { echo "rc.xml: no python"; exit 1; }
import re, sys
t = open(sys.argv[1]).read()
t = t.replace('<name>Clearlooks</name>', '<name>Clearlooks-3.4</name>').replace('<number>4</number>', '<number>2</number>', 1)
t = re.sub(r'<font place="(\w+)">\s*<name>[^<]*</name>\s*<size>\d+</size>', r'<font place="\1">\n      <name>DejaVu Sans</name>\n      <size>9</size>', t)
t = t.replace('<animateIconify>yes</animateIconify>', '<animateIconify>no</animateIconify>')
k = [('W-t', 'xterm'), ('W-e', 'thunar'), ('W-g', 'geany'), ('W-r', 'gmrun'), ('Print', 'scrot /home/ku5/shot-%H%M%S.png'), ('W-Up', 'amixer -q set Master 5%+'), ('W-Down', 'amixer -q set Master 5%-')]
s = ''.join('  <keybind key="%s">\n    <action name="Execute"><command>%s</command></action>\n  </keybind>\n' % x for x in k) + '  <keybind key="W-space">\n    <action name="ShowMenu"><menu>root-menu</menu></action>\n  </keybind>\n'
t = re.sub(r'  <keybind key="W-e">.*?</keybind>\n', '', t, flags=re.S)
t = t.replace('</keyboard>', s + '</keyboard>')
open(sys.argv[2], 'w').write(t)
EOF
# starters of the panel
D=$R/usr/local/share/ku5; mkdir -p $D
st() { printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\nIcon=%s\n' "$2" "$3" "$4" > $D/$1.desktop; }
st menu "Menu (also: right click on the desktop)" "xdotool key super+space" start-here
st terminal "Terminal" xterm utilities-terminal
st files "Files" thunar system-file-manager
st editor "Editor" geany accessories-text-editor
st volume "Volume" "xterm -T Volume -e alsamixer" multimedia-volume-control
st doom "Doom" "ku5-game doom" applications-games
st quake "Quake" "ku5-game quake 512 384" input-gaming
cp /host/data/wallpaper.jpg $D/
