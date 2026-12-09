#!/bin/sh
# gdb/test.sh — runs on the Solaris 7 VM after pkgadd of SSTgdb.
# Exit 0 = pass; non-zero = fail.

set -e
SST_PREFIX="${SST_PREFIX:-/opt/sst}"

[ -x "${SST_PREFIX}/bin/gdb" ] \
    || { echo "FAIL: ${SST_PREFIX}/bin/gdb not executable"; exit 1; }

file "${SST_PREFIX}/bin/gdb" | grep -i sparc >/dev/null 2>&1 \
    || { echo "FAIL: ${SST_PREFIX}/bin/gdb is not SPARC ELF"; exit 1; }

# Exercise stdio-via-pipe output, which doubles as a regression guard
# for the crt1.o _cleanup fix — gdb --version must produce text when
# stdout is a pipe (fully-buffered).
"${SST_PREFIX}/bin/gdb" --version 2>&1 | grep -i "gnu gdb" >/dev/null 2>&1 \
    || { echo "FAIL: gdb --version produced no 'GNU gdb' output"; exit 1; }

# Load a known binary and list its symbols — exercises libbfd reading
# SPARC ELF and the batch-mode pipe path.
"${SST_PREFIX}/bin/gdb" --batch -ex "info files" "${SST_PREFIX}/bin/gdb" 2>&1 \
    | grep -i "file type" >/dev/null 2>&1 \
    || { echo "FAIL: gdb --batch info files failed"; exit 1; }

echo "PASS: gdb smoke test"
