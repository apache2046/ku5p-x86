"""prelude.py OUT.wav : J. S. Bach, Prelude in C major BWV 846 (public domain), calculated as plucked strings; 44.1 kHz stereo"""
import sys, wave
import numpy as np
SR = 44100; N = {'C': 0, 'D': 2, 'E': 4, 'F': 5, 'G': 7, 'A': 9, 'B': 11}
def hz(s): k = N[s[0]] + 12 * (int(s[-1]) + 1) + s.count('#') - s[1:].count('b'); return 440 * 2 ** ((k - 69) / 12)
B = '''C4 E4 G4 C5 E5|C4 D4 A4 D5 F5|B3 D4 G4 D5 F5|C4 E4 G4 C5 E5|C4 E4 A4 E5 A5|C4 D4 F#4 A4 D5|B3 D4 G4 D5 G5|B3 C4 E4 G4 C5|A3 C4 E4 G4 C5|D3 A3 D4 F#4 C5|G3 B3 D4 G4 B4|G3 Bb3 E4 G4 C#5|F3 A3 D4 A4 D5|F3 Ab3 D4 F4 B4
|E3 G3 C4 G4 C5|E3 F3 A3 C4 F4|D3 F3 A3 C4 F4|G2 D3 G3 B3 F4|C3 E3 G3 C4 E4|C3 G3 Bb3 C4 E4|F2 F3 A3 C4 E4|F#2 C3 A3 C4 Eb4|Ab2 F3 B3 C4 D4|G2 F3 G3 B3 D4|G2 E3 G3 C4 E4|G2 D3 G3 C4 F4|G2 D3 G3 B3 F4|G2 Eb3 A3 C4 F#4|G2 E3 G3 C4 G4
|G2 D3 G3 C4 F4|G2 D3 G3 B3 F4|C2 C3 G3 Bb3 E4'''.replace('\n', '').split('|')
S = []                                                  # (time in sixteenths, note, length)
t = 0
for b in B:
    n = b.split()
    for h in (0, 8):
        S += [(t + h, n[0], 8), (t + h + 1, n[1], 7)] + [(t + h + 2 + i, n[2 + i % 3], 2) for i in range(6)]
    t += 16
for n in ('C2 C3 F3 A3 C4 F4 C4 A3 C4 A3 F3 A3 F3 D3 F3 D3', 'C2 B2 G4 B4 D5 F5 D5 B4 D5 B4 G4 B4 D4 F4 E4 D4'):
    n = n.split(); S += [(t, n[0], 16), (t + 1, n[1], 15)] + [(t + 2 + i, x, 2) for i, x in enumerate(n[2:])]; t += 16
S += [(t + i * 0.15, x, 16) for i, x in enumerate('C2 C3 E4 G4 C5'.split())]
Q = 0.205; L = int((t + 24) * Q * SR); o = np.zeros((L, 2))
for a, x, d in S:
    f = hz(x); m = int(min(3.5, d * Q + 1.2) * SR); k = np.arange(m) / SR; w = sum(np.sin(2 * np.pi * f * h * np.sqrt(1 + 0.0002 * h * h) * k) * np.exp(-k * (1.1 + 0.5 * h) * (f / 260) ** 0.5) / h ** 1.25 for h in range(1, 9) if f * h < 16000)
    w *= np.minimum(1, k / 0.004) * np.minimum(1, (m / SR - k) / 0.15); i = int(a * Q * SR); p = np.clip((np.log2(f / 260) + 2) / 4, 0.2, 0.8); e = min(L, i + m); o[i:e, 0] += w[:e - i] * (1 - p); o[i:e, 1] += w[:e - i] * p
o[int(0.031 * SR):] += 0.18 * o[:-int(0.031 * SR), ::-1]; o /= abs(o).max() * 1.1
w = wave.open(sys.argv[1], 'wb'); w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes((o * 32767).astype('<i2').tobytes()); w.close(); print(L / SR, 's')
