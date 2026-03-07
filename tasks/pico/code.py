# code.py — Pico 2 TAS HID keyboard spoofer
# Listens on CDC data serial for single-byte bitmask commands.
# Each byte = keys to hold (same format as TAS input log).
# Translates to real USB HID keyboard press/release events.

import usb_hid
import usb_cdc
import time
import microcontroller
from adafruit_hid.keyboard import Keyboard
from adafruit_hid.keycode import Keycode

kbd = Keyboard(usb_hid.devices)
# Use DATA port only (binary-safe). Never consume commands from console CDC:
# bytes like 0x03 can be interpreted as Ctrl-C on console and kill code.py.
serial = usb_cdc.data

# TAS input log bitmask -> HID keycode
BIT_TO_KEY = [
    Keycode.LEFT_ARROW,    # bit 0 = LEFT
    Keycode.RIGHT_ARROW,   # bit 1 = RIGHT
    Keycode.UP_ARROW,      # bit 2 = UP
    Keycode.DOWN_ARROW,    # bit 3 = DOWN
    Keycode.LEFT_CONTROL,  # bit 4 = JUMP (CTRL)
    Keycode.LEFT_SHIFT,    # bit 5 = SHIFT
    Keycode.F5,            # bit 6 = F5 (restart race)
]

current_mask = 0
last_rx_time = time.monotonic()
TIMEOUT_S = 0.5  # release all if no command in 500ms

while True:
    try:
        if serial and serial.in_waiting > 0:
            data = serial.read(serial.in_waiting)
            if not data:
                continue

            # only process the last byte (most recent command)
            cmd = data[-1]
            last_rx_time = time.monotonic()

            if cmd == 0xFE:
                # Hardware reset: full USB re-enumeration (equivalent to replug)
                kbd.release_all()
                microcontroller.reset()
                # never reached

            if cmd == 0xFF:
                kbd.release_all()
                current_mask = 0
                continue

            changed = current_mask ^ cmd
            for i in range(7):
                bit = 1 << i
                if changed & bit:
                    if cmd & bit:
                        kbd.press(BIT_TO_KEY[i])
                    else:
                        kbd.release(BIT_TO_KEY[i])
            current_mask = cmd
    except Exception:
        # Keep HID alive even if a transient serial/USB error occurs.
        kbd.release_all()
        current_mask = 0
        time.sleep(0.05)

    # safety timeout
    if current_mask != 0 and (time.monotonic() - last_rx_time) > TIMEOUT_S:
        kbd.release_all()
        current_mask = 0
