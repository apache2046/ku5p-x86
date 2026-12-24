"""ku5_keys.py: names of keys (KeyboardEvent.code of the browsers) -> scan codes of a PS/2 keyboard, set 2; characters of a US keyboard -> keys"""
KEYS = {
    "KeyA": (0x1C,), "KeyB": (0x32,), "KeyC": (0x21,), "KeyD": (0x23,), "KeyE": (0x24,),
    "KeyF": (0x2B,), "KeyG": (0x34,), "KeyH": (0x33,), "KeyI": (0x43,), "KeyJ": (0x3B,),
    "KeyK": (0x42,), "KeyL": (0x4B,), "KeyM": (0x3A,), "KeyN": (0x31,), "KeyO": (0x44,),
    "KeyP": (0x4D,), "KeyQ": (0x15,), "KeyR": (0x2D,), "KeyS": (0x1B,), "KeyT": (0x2C,),
    "KeyU": (0x3C,), "KeyV": (0x2A,), "KeyW": (0x1D,), "KeyX": (0x22,), "KeyY": (0x35,),
    "KeyZ": (0x1A,),
    "Digit0": (0x45,), "Digit1": (0x16,), "Digit2": (0x1E,), "Digit3": (0x26,), "Digit4": (0x25,),
    "Digit5": (0x2E,), "Digit6": (0x36,), "Digit7": (0x3D,), "Digit8": (0x3E,), "Digit9": (0x46,),
    "Backquote": (0x0E,), "Minus": (0x4E,), "Equal": (0x55,), "Backslash": (0x5D,),
    "BracketLeft": (0x54,), "BracketRight": (0x5B,), "Semicolon": (0x4C,), "Quote": (0x52,),
    "Comma": (0x41,), "Period": (0x49,), "Slash": (0x4A,),
    "Space": (0x29,), "Tab": (0x0D,), "Backspace": (0x66,), "Enter": (0x5A,),
    "Escape": (0x76,), "CapsLock": (0x58,),
    "ShiftLeft": (0x12,), "ShiftRight": (0x59,),
    "ControlLeft": (0x14,), "ControlRight": (0xE0, 0x14),
    "AltLeft": (0x11,), "AltRight": (0xE0, 0x11),
    "MetaLeft": (0xE0, 0x1F), "MetaRight": (0xE0, 0x27),
    "F1": (0x05,), "F2": (0x06,), "F3": (0x04,), "F4": (0x0C,),
    "F5": (0x03,), "F6": (0x0B,), "F7": (0x83,), "F8": (0x0A,),
    "F9": (0x01,), "F10": (0x09,), "F11": (0x78,), "F12": (0x07,),
    "ArrowUp": (0xE0, 0x75), "ArrowDown": (0xE0, 0x72),
    "ArrowLeft": (0xE0, 0x6B), "ArrowRight": (0xE0, 0x74),
    "Insert": (0xE0, 0x70), "Delete": (0xE0, 0x71),
    "Home": (0xE0, 0x6C), "End": (0xE0, 0x69),
    "PageUp": (0xE0, 0x7D), "PageDown": (0xE0, 0x7A),
    "Numpad0": (0x70,), "Numpad1": (0x69,), "Numpad2": (0x72,), "Numpad3": (0x7A,),
    "Numpad4": (0x6B,), "Numpad5": (0x73,), "Numpad6": (0x74,), "Numpad7": (0x6C,),
    "Numpad8": (0x75,), "Numpad9": (0x7D,), "NumpadAdd": (0x79,), "NumpadSubtract": (0x7B,),
    "NumpadMultiply": (0x7C,), "NumpadDivide": (0xE0, 0x4A), "NumpadEnter": (0xE0, 0x5A),
    "NumpadDecimal": (0x71,),
    "ScrollLock": (0x7E,), "NumLock": (0x77,), "ContextMenu": (0xE0, 0x2F),
    "PrintScreen": (0xE0, 0x12, 0xE0, 0x7C), "Pause": (0xE1, 0x14, 0x77, 0xE1, 0xF0, 0x14, 0xF0, 0x77),
}

BREAKS = {"PrintScreen": bytes((0xE0, 0xF0, 0x7C, 0xE0, 0xF0, 0x12)), "Pause": b""}


def make(k):
    return bytes(KEYS[k])


def brk(k):
    s = KEYS[k]
    return BREAKS[k] if k in BREAKS else bytes((0xE0, 0xF0, s[1])) if s[0] == 0xE0 else bytes((0xF0, s[0]))


# Printable ASCII -> (DOM code, need_shift) for automated HID typing
CHARS = {
    " ": ("Space", False), "\n": ("Enter", False), "\r": ("Enter", False), "\t": ("Tab", False),
    "-": ("Minus", False), "_": ("Minus", True), "=": ("Equal", False), "+": ("Equal", True),
    "[": ("BracketLeft", False), "{": ("BracketLeft", True),
    "]": ("BracketRight", False), "}": ("BracketRight", True),
    "\\": ("Backslash", False), "|": ("Backslash", True),
    ";": ("Semicolon", False), ":": ("Semicolon", True),
    "'": ("Quote", False), "\"": ("Quote", True),
    ",": ("Comma", False), "<": ("Comma", True),
    ".": ("Period", False), ">": ("Period", True),
    "/": ("Slash", False), "?": ("Slash", True),
    "`": ("Backquote", False), "~": ("Backquote", True),
    "!": ("Digit1", True), "@": ("Digit2", True), "#": ("Digit3", True),
    "$": ("Digit4", True), "%": ("Digit5", True), "^": ("Digit6", True),
    "&": ("Digit7", True), "*": ("Digit8", True), "(": ("Digit9", True), ")": ("Digit0", True),
}
for _c in "abcdefghijklmnopqrstuvwxyz":
    CHARS[_c] = (f"Key{_c.upper()}", False)
    CHARS[_c.upper()] = (f"Key{_c.upper()}", True)
for _d in "0123456789":
    CHARS[_d] = (f"Digit{_d}", False)
