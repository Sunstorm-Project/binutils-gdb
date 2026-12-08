#!/bin/sh
# Run after pkgadd on Solaris. Startup must work outside the root directory.
set -e
SST_PREFIX=${SST_PREFIX:-/opt/sst}
GDB=$SST_PREFIX/bin/gdb
[ -x "$GDB" ] || { echo 'FAIL: gdb is not executable'; exit 1; }
umask 077
work=${TMPDIR:-/tmp}/sst-gdb-smoke-$$
mkdir "$work"
trap 'cd /; rm -rf "$work"' 0
mkdir "$work/deep"
cd "$work/deep"
if "$GDB" --batch -nx -ex 'show version' -ex pwd -ex 'show sysroot' > "$work/output" 2>&1; then
    :
else
    status=$?
    cat "$work/output"
    echo 'FAIL: gdb startup outside the root directory'
    exit "$status"
fi
cat "$work/output"
if grep 'error finding working directory' "$work/output" >/dev/null; then
    echo 'FAIL: gdb cannot determine its working directory'
    exit 1
fi
fgrep "$work/deep" "$work/output" >/dev/null
fgrep 'The current system root is "/"' "$work/output" >/dev/null
# Keep the existing architecture, buffered-pipe and ELF symbol-reader checks.
file "$GDB" | grep -i sparc >/dev/null 2>&1 \
    || { echo 'FAIL: gdb is not SPARC ELF'; exit 1; }
"$GDB" --version 2>&1 | grep -i 'gnu gdb' >/dev/null 2>&1 \
    || { echo 'FAIL: gdb --version pipe output'; exit 1; }
"$GDB" --batch -nx -ex 'info files' "$GDB" 2>&1 \
    | grep -i 'file type' >/dev/null 2>&1 \
    || { echo 'FAIL: gdb ELF symbol reader'; exit 1; }
echo 'PASS: gdb architecture, pipe output, symbols, working directory and sysroot'
