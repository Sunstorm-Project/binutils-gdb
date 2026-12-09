#!/bin/sh
# binutils/test.sh — runs on the Solaris 7 VM after pkgadd of SSTbinut.
# Exit 0 = pass; non-zero = fail.

set -e
SST_PREFIX="${SST_PREFIX:-/opt/sst}"

# Binutils ships the core tools (ar, as, nm, objdump, strip, objcopy,
# ranlib, readelf) under the target-triplet subdir so they don't shadow
# Solaris /usr/ccs/bin/* on PATH — the cross gcc wrapper finds them via
# its internal target-prefix search.  A handful of non-conflicting
# utilities (size, strings, gprof, elfedit) land directly in /opt/sst/bin.
# pkgadd creates /opt/sst/bin/{ar,as,ld,nm,...} as hardlinks (SVR4 'l'
# pkgmap entries) to the triplet-bin versions so the VM's default PATH
# (/opt/sst/bin) resolves to GNU.
TRIPLET_BIN=${SST_PREFIX}/sparc-sun-solaris2.7/bin
COMMON_BIN=${SST_PREFIX}/bin

for tool in ar as ld nm objdump strip objcopy ranlib readelf; do
    [ -x "$TRIPLET_BIN/$tool" ] \
        || { echo "FAIL: $TRIPLET_BIN/$tool not executable"; exit 1; }
    file "$TRIPLET_BIN/$tool" | grep -i sparc >/dev/null 2>&1 \
        || { echo "FAIL: $TRIPLET_BIN/$tool is not SPARC ELF"; exit 1; }
    [ -x "$COMMON_BIN/$tool" ] \
        || { echo "FAIL: $COMMON_BIN/$tool missing"; exit 1; }
done
for tool in size strings gprof elfedit; do
    [ -x "$COMMON_BIN/$tool" ] \
        || { echo "FAIL: $COMMON_BIN/$tool not executable"; exit 1; }
done

tmpdir=/tmp/sst-binutils-test.$$
mkdir -p "$tmpdir"
# cd / before rm so removing $tmpdir doesn't fail with "Cannot remove any
# directory in the path of the current working directory" on Solaris.
trap 'cd /; rm -rf "$tmpdir"' EXIT
cd "$tmpdir"

# Exercise gas/ar/nm/objdump end-to-end on real SPARC assembly.  Uses
# -o FILE (short option + required argument, positional after) to
# stress the argv path that regressed under the previous broken crt1.o
# stub: without a proper `save` in _start, main()'s prologue spilled
# %i0/%i1 into the kernel-provided argv[0]/argv[1] slots, erasing the
# program name and the first real argument.  Fixed in toolchain/build.sh.
cat > test.s <<'ASM'
        .section ".text"
        .globl test_fn
        .type test_fn, #function
test_fn:
        retl
        mov 42, %o0
        .size test_fn, .-test_fn
ASM

$COMMON_BIN/as -o test.o test.s \
    || { echo "FAIL: as failed to assemble"; exit 1; }

$COMMON_BIN/objdump -t test.o 2>&1 | grep "test_fn" >/dev/null 2>&1 \
    || { echo "FAIL: objdump did not list test_fn symbol"; exit 1; }

$COMMON_BIN/ar rcs test.a test.o \
    || { echo "FAIL: ar could not create archive"; exit 1; }
$COMMON_BIN/nm test.a 2>&1 | grep "test_fn" >/dev/null 2>&1 \
    || { echo "FAIL: nm did not list test_fn from archive"; exit 1; }

# Long-option smoke test — exercises getopt_long's --long handling.
$COMMON_BIN/nm --version >/dev/null 2>&1 \
    || { echo "FAIL: nm --version failed"; exit 1; }
$COMMON_BIN/objdump --version >/dev/null 2>&1 \
    || { echo "FAIL: objdump --version failed"; exit 1; }

# GNU ld may print an empty sysroot for /. Check where it finds native libc.
runtime_sysroot=`"$COMMON_BIN/ld" --print-sysroot`
case "$runtime_sysroot" in
    ""|/) ;;
    *) echo "FAIL: native ld has a build sysroot: $runtime_sysroot"; exit 1 ;;
esac
"$COMMON_BIN/ld" -t -e test_fn -o link-probe test.o -lc > linker-search
nawk '
    $0 == "/lib/libc.so" || $0 == "/usr/lib/libc.so" { found=1 }
    END { exit !found }
' linker-search || { echo "FAIL: native linker did not find Solaris libc"; exit 1; }
# Check both default executable and shared scripts; compiler flags alone do
# not stop a linker from moving legacy constructor inputs into INIT_ARRAY.
for mode in executable shared; do
    if [ "$mode" = shared ]; then
        "$COMMON_BIN/ld" -shared --verbose > linker-script
    else
        "$COMMON_BIN/ld" --verbose > linker-script
    fi
    nawk '
        $1 == ".init_array" { region=1; seen=1 }
        $1 == ".fini_array" { region=2 }
        $1 == "}" { region=0 }
        region==1 && index($0,".ctors") { bad=1 }
        region==2 && index($0,".dtors") { bad=1 }
        END { if (!seen) exit 2; exit bad }
    ' linker-script || { echo "FAIL: native linker converts legacy constructors"; exit 1; }
done

echo "PASS: binutils smoke test"
