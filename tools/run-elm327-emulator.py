#!/usr/bin/env python3
"""Run Ircama's unmodified MT05 scenario over loopback TCP or a virtual serial port.

Install its dependencies in a venv and put the reviewed upstream checkout on
PYTHONPATH; see docs/elm327.md. This launcher does not download or install code.
"""
import argparse
import time

from elm import Elm


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", type=int, default=35001)
    parser.add_argument("--seconds", type=int, default=180)
    parser.add_argument("--serial", action="store_true", help="use a PTY instead of TCP")
    parser.add_argument("--interbyte-ms", type=float, default=0)
    parser.add_argument("--response-ms", type=float, default=0)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535 or args.seconds <= 0:
        parser.error("port must be 1...65535 and seconds must be positive")
    emulator = Elm(batch_mode=True, net_port=None if args.serial else args.port, net_interface="127.0.0.1")
    if args.interbyte_ms < 0 or args.response_ms < 0:
        parser.error("delays must be nonnegative")
    emulator.set_sorted_obd_msg("mt05")
    emulator.interbyte_out_delay = args.interbyte_ms / 1000
    emulator.delay = args.response_ms / 1000
    try:
        with emulator:
            deadline = time.monotonic() + args.seconds
            announced = False
            while time.monotonic() < deadline:
                if emulator.threadState == emulator.THREAD.TERMINATED:
                    raise RuntimeError("ELM327 emulator stopped before the test completed")
                if not announced and emulator.threadState == emulator.THREAD.ACTIVE:
                    endpoint = emulator.slave_name if args.serial else f"127.0.0.1:{args.port}"
                    print(f"ELM327 emulator ready: {endpoint}", flush=True)
                    announced = True
                time.sleep(0.1)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
