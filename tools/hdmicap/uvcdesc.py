"""uvcdesc.py: all formats that the capture card offers in its USB descriptors (macOS shows only those it knows); reads the configuration descriptor with libusb, claims nothing"""
import ctypes as C, struct
u = C.CDLL('/opt/homebrew/lib/libusb-1.0.dylib'); u.libusb_open_device_with_vid_pid.restype = C.c_void_p; u.libusb_open_device_with_vid_pid.argtypes = [C.c_void_p, C.c_uint16, C.c_uint16]; u.libusb_control_transfer.argtypes = [C.c_void_p, C.c_uint8, C.c_uint8, C.c_uint16, C.c_uint16, C.c_char_p, C.c_uint16, C.c_uint]; u.libusb_close.argtypes = [C.c_void_p]
x = C.c_void_p(); u.libusb_init(C.byref(x)); h = u.libusb_open_device_with_vid_pid(x, 0x2b89, 0x5348); assert h, 'card not found or not accessible'
b = C.create_string_buffer(8192); n = u.libusb_control_transfer(h, 0x80, 6, 0x0200, 0, b, 8192, 1000); d = b.raw[:n]; u.libusb_close(h); print(n, 'bytes of configuration descriptor'); i = 0; itf = None
while i + 2 <= n and d[i]:
    s = d[i:i + d[i]]; t = s[1]
    if t == 4: itf = s[5:7]; print(f'interface {s[2]} alt {s[3]} class {s[5]:02x}/{s[6]:02x}')
    elif t == 5: print(f'  endpoint {s[2]:02x} attributes {s[3]:02x} packet {struct.unpack_from("<H", s, 4)[0]}')
    elif t == 0x24 and itf == b'\x0e\x02':
        if s[2] == 4: print(f'  FORMAT {s[3]} uncompressed guid {s[5:21].hex()} "{"".join(chr(c) if 32 <= c < 127 else "." for c in s[5:9])}" {s[21]} bit, {s[4]} sizes')
        elif s[2] == 6: print(f'  FORMAT {s[3]} MJPEG, {s[4]} sizes')
        elif s[2] in (5, 7): w, hh = struct.unpack_from('<HH', s, 5); k = s[25]; print(f'     {s[3]}: {w}x{hh}', ' '.join('%.0f' % (1e7 / v) for v in struct.unpack_from(f'<{k}I', s, 26)))
        elif s[2] == 13: print(f'  colour matching: primaries {s[3]} transfer {s[4]} matrix {s[5]}')
    i += d[i]
