"""mkview.py: builds the window for the HDMI picture: .build/KU5View.app"""
import os, plistlib, subprocess, sys
D = os.path.dirname(os.path.abspath(__file__)); A = os.path.join(D, '../../.build/KU5View.app'); M = A + '/Contents/MacOS'; os.makedirs(M, exist_ok=True)
plistlib.dump({'CFBundleName': 'KU5View', 'CFBundleExecutable': 'ku5view', 'CFBundleIdentifier': 'local.ku5view', 'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '1', 'LSMinimumSystemVersion': '14.0', 'NSHighResolutionCapable': True}, open(A + '/Contents/Info.plist', 'wb'))
r = subprocess.run(['clang', '-O2', '-fobjc-arc', '-Wall', '-Wno-unused', '-Wno-deprecated-declarations', '-o', M + '/ku5view.new', D + '/ku5view.m', '-framework', 'Cocoa', '-framework', 'QuartzCore', '-framework', 'IOSurface', '-framework', 'Metal', '-framework', 'Accelerate'], capture_output=True, text=True); print(r.stderr[-6000:])
if r.returncode: sys.exit(1)
os.replace(M + '/ku5view.new', M + '/ku5view'); subprocess.run(['codesign', '-s', '-', '-f', A], capture_output=True); print(os.path.normpath(A))
