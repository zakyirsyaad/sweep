#!/bin/sh
# Runs the tests with whichever toolchain is active. Arguments go to `swift test`.
set -eu

cd "$(dirname "$0")/.."
DEV="${DEVELOPER_DIR:-$(xcode-select -p)}"
case "$DEV" in
  */CommandLineTools|*/CommandLineTools/) ;;
  *) exec swift test "$@" ;;
esac

# Command Line Tools ship Swift Testing outside the default search path.
F="${DEV%/}/Library/Developer/Frameworks"
L="${DEV%/}/Library/Developer/usr/lib"
exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" \
  -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
