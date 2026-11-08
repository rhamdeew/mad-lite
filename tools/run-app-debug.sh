#!/bin/sh
# Starts MacAutoDiag in debug mode with agent access. The session log with every K-line byte of
# loader operations goes to Documents/<edition>/Debug/session_<date>.log.
#
#   tools/run-app-debug.sh [app arguments, e.g. firmware.bin]
exec "$(dirname "$0")/run-app.sh" -- "$@" --agent -debug
