PKG_CODE="SSTgdb"
# GDB 17.1 retains the SPARC Solaris native backends.
VERSION="17.1"
URL="https://ftpmirror.gnu.org/gnu/gdb/gdb-${VERSION}.tar.xz"
SHA256="14996f5f74c9f68f5a543fdc45bca7800207f91f92aeea6c2e791822c7c6d876"

build_gdb() {
    banner "Building: gdb ${VERSION}"
    local dest="${STAGING}/gdb"
    rm -rf "$dest" "${WORK}/gdb-${VERSION}"

    download "${URL}" "${SOURCES}/gdb-${VERSION}.tar.xz" || return 1
    verify_sha256 "${SOURCES}/gdb-${VERSION}.tar.xz" "${SHA256}" || return 1
    cd "$WORK" && tar xf "${SOURCES}/gdb-${VERSION}.tar.xz"

    # gdb/configure.tgt lists *-*-solaris2.[2-9]* in the "Support has been
    # REMOVED" exit-1 block (GDB 10.2 line 16).  The later case statement
    # still has a real sparc-*-solaris2* target definition (line ~645),
    # it's just unreachable because the dead-target case fires first.
    # Strip solaris2 from the removal block so the real rule wins.
    local tgt="${WORK}/gdb-${VERSION}/gdb/configure.tgt"
    if [ -f "${tgt}" ]; then
        # Completely excise the first `case $targ in ... esac` block,
        # which is the removed-targets sentinel.  The real sparc-*-solaris2*
        # target rule lives further down and is reachable once this block
        # is gone.  Use awk to drop all lines from the opening `case` to
        # the matching `esac`.
        awk '
            /^case \$targ in/ {in_block=1; next}
            in_block && /^esac$/ {in_block=0; next}
            !in_block {print}
        ' "${tgt}" > "${tgt}.new" && mv "${tgt}.new" "${tgt}"
        log "  gdb/configure.tgt: excised first case block (removed-targets sentinel)"
        log "  tgt file path: ${tgt}"
        log "  tgt file size: $(wc -c < "${tgt}") bytes"
        log "  tgt md5: $(md5sum "${tgt}" | awk '{print $1}')"
        log "  tgt first 5 lines after 'NOTE' comment:"
        awk '/^# NOTE/,/^$/' "${tgt}" | while IFS= read -r line; do log "    >> $line"; done
        log "  grep REMOVED on tgt:"
        grep -c 'REMOVED' "${tgt}" | while IFS= read -r c; do log "    match count: $c"; done
    fi
    # gdb_bfd.cc calls posix_madvise under a `extern "C++"` context.
    # The sysroot's <sys/mman.h> declares posix_madvise without an
    # extern "C" wrapper (via libsolcompat's sys/mman.h.append), so
    # the C++ compiler mangles the reference and the linker can't find
    # the C-linkage libsolcompat symbol.  Patch the sysroot in place
    # so the declaration gets proper extern "C" linkage when included
    # from C++ TUs inside this gdb build.
    local sysroot_mman="/opt/sysroot-build/usr/include/sys/mman.h"
    if [ -f "${sysroot_mman}" ]; then
        # The Solaris extern "C" block closes before libsolcompat's appended
        # posix_madvise declaration, so the C++ compiler sees unmangled
        # libsolcompat C symbol but calls the mangled C++ version.  Wrap
        # just the posix_madvise line.
        sed -i 's|^int posix_madvise(void \*addr, size_t len, int advice);$|#ifdef __cplusplus\nextern "C" int posix_madvise(void *addr, size_t len, int advice);\n#else\nint posix_madvise(void *addr, size_t len, int advice);\n#endif|' "${sysroot_mman}"
        if grep -q '^extern "C" int posix_madvise' "${sysroot_mman}"; then
            log "  sysroot mman.h: posix_madvise wrapped with extern \"C\""
        else
            log "  WARNING: sysroot mman.h posix_madvise wrap did not apply"
        fi
    fi

    # gdb/proc-events.c hardcodes Solaris 10+ syscall names (SYS_lwp_rwlock_sys,
    # SYS_pollsys, SYS_port, SYS_privsys, SYS_zone, etc.) that Solaris 7 lacks.
    # Each occurrence looks like `syscall_table[SYS_xxx] = "xxx"` on one line.
    # Wrap every such line in an #ifdef SYS_xxx so the missing ones drop out
    # at preprocess time.
    local proc_events="${WORK}/gdb-${VERSION}/gdb/proc-events.c"
    if [ -f "${proc_events}" ]; then
        python3 - "${proc_events}" <<'PYEOF'
import re, sys
path = sys.argv[1]
with open(path) as f:
    src = f.read()
pattern = re.compile(r'^(\s*)syscall_table\[(SYS_\w+)\] = "[^"]*";\s*$', re.MULTILINE)
def wrap(m):
    indent, sym = m.group(1), m.group(2)
    return f"{indent}#ifdef {sym}\n{m.group(0)}\n{indent}#endif"
new = pattern.sub(wrap, src)
with open(path, "w") as f:
    f.write(new)
print(f"wrapped {len(pattern.findall(src))} syscall_table entries")
PYEOF
        log "  gdb/proc-events.c: guarded SYS_* entries with #ifdef"
    fi

    # Solaris 7 `sys/mman.h` (line 80) defines PRIVATE as 0x20 — a legacy
    # mmap flag macro.  gdb 17.1's `gdb/gdbtypes.h` has
    # `enum class accessibility { PUBLIC=0, PROTECTED=1, PRIVATE=2 };` and
    # `gdbsupport/scoped_mmap.h` unconditionally `#include <sys/mman.h>`
    # without undefining legacy macros, so any TU that transitively pulls
    # in both (e.g. `gdb/dwarf2/index-cache.c`) gets `PRIVATE` replaced
    # with `0x20` and compilation fails with "expected identifier before
    # numeric constant".  Solaris headers define only PRIVATE, not PUBLIC
    # or PROTECTED, so a one-token undef is sufficient.  Do it in
    # scoped_mmap.h right after the mman.h include — local to the gdb
    # source tree, doesn't perturb other packages' use of the sysroot.
    local scoped_mmap="${WORK}/gdb-${VERSION}/gdbsupport/scoped_mmap.h"
    if [ -f "${scoped_mmap}" ]; then
        if ! grep -q "^#undef PRIVATE" "${scoped_mmap}"; then
            sed -i '/^#include <sys\/mman.h>$/a\
\
/* Solaris 7 mman.h defines PRIVATE as 0x20, which collides with\
 * gdb/gdbtypes.h'"'"'s enum class accessibility::PRIVATE.  Undef\
 * it here so C++ identifiers downstream are safe. */\
#undef PRIVATE' "${scoped_mmap}"
            log "  gdbsupport/scoped_mmap.h: added #undef PRIVATE after mman.h include"
        fi
    fi

    # Apply the same excision to gdb/configure.host — it has an
    # identical first-case removed-hosts block keyed on $host (not $targ).
    local host_tgt="${WORK}/gdb-${VERSION}/gdb/configure.host"
    if [ -f "${host_tgt}" ]; then
        awk '
            /^case \$host in/ || /^case "\$host" in/ {in_block=1; next}
            in_block && /^esac$/ {in_block=0; next}
            !in_block {print}
        ' "${host_tgt}" > "${host_tgt}.new" && mv "${host_tgt}.new" "${host_tgt}"
        if grep -q 'REMOVED' "${host_tgt}"; then
            log "  WARNING: 'REMOVED' still in configure.host after excision"
        else
            log "  gdb/configure.host: excised removed-hosts block (confirmed no REMOVED)"
        fi
    fi

    local gdb_build_dir="${WORK}/gdb-build"
    rm -rf "${gdb_build_dir}"
    mkdir -p "${gdb_build_dir}"
    cd "${gdb_build_dir}"

    # gdb shares binutils' top-level configure style: sub-configures
    # (bfd, libiberty, readline-in-tree, etc.) run independently, so
    # CPPFLAGS/CFLAGS/LDFLAGS must be exported rather than passed
    # positionally so every sub-configure picks them up.
    source_sst_cache
    export CPPFLAGS="${COMMON_CPPFLAGS}"
    export CFLAGS="${COMMON_CFLAGS}"
    # gdb 10.2 has a few const-correctness issues (e.g. completer.c:2039
    # assigns a `const char *` to a `char *`) that modern C++ rejects.
    # -fpermissive downgrades those to warnings so the build can proceed.
    export CXXFLAGS="${COMMON_CXXFLAGS} -fpermissive"
    # SPARC Solaris 7 fix: -lpthread needed for std::thread support.
    # Solaris 7 libc stubs pthread_* as weak/no-ops; real libpthread
    # must be explicit or std::thread::__thread_data_t::_M_run throws
    # std::system_error ("Enable multithreading to use std::thread:
    # Not owner") at first std::thread use (incl. std::this_thread::
    # get_id() in run-on-main-thread.c INIT_GDB_FILE).
    # -Wl,-E exports gdb's ps_* callbacks so libthread_db.so.1 can
    # dlopen under RTLD_NOW without UNDEF-relocation failure.
    export LDFLAGS="${COMMON_LDFLAGS} -Wl,-E"
    # libstdc++.a's thread.o references nanosleep@@SUNW_0.7, which lives
    # in librt.so.1 on Solaris 7.  Without -lrt the final CXXLD step
    # fails with `librt.so.1: error adding symbols: DSO missing from
    # command line`.  Add -lrt before -lpthread (libpthread itself
    # depends on librt's clock_gettime symbols on Solaris 7).
    export LIBS="${COMMON_LIBS} -lrt -lpthread"

    ensure_deps gdb

    log "  Configuring gdb..."
    "${WORK}/gdb-${VERSION}/configure" \
        --host="${TARGET}" \
        --build="${BUILD}" \
        --prefix="${PREFIX}" \
        --with-sysroot="${SYSROOT}" \
        --enable-obsolete \
        --disable-nls \
        --disable-multilib \
        --disable-werror \
        --disable-gas \
        --disable-ld \
        --disable-binutils \
        --disable-gprof \
        --disable-gprofng \
        --disable-gold \
        --with-system-readline \
        --with-system-zlib \
        --with-expat \
        --with-mpfr="${SYSROOT}${PREFIX}" \
        --with-gmp="${SYSROOT}${PREFIX}" \
        --without-guile \
        --without-python \
        --without-babeltrace \
        --without-debuginfod \
        --enable-tui \
        CC="${CC}" \
        CXX="${CXX}" \
        AR="${AR}" \
        AS="${AS}" \
        LD="${LD}" \
        RANLIB="${RANLIB}" \
        STRIP="${STRIP}" \
        NM="${NM}" \
        CPP="${CC} -E" \
        > "${LOGS}/gdb-configure.log" 2>&1 \
    || { log "  Configure FAILED:"; tail -50 "${LOGS}/gdb-configure.log"; return 1; }

    log "  Building libiberty (serial)..."
    logged_make "${LOGS}/gdb-libiberty.log" -j1 all-libiberty

    log "  Building gdb..."
    logged_make "${LOGS}/gdb-make.log" -j"${NPROC}"

    log "  Installing gdb to staging..."
    logged_make "${LOGS}/gdb-install.log" install DESTDIR="${dest}"

    pkg_staging "${PKG_CODE}" "${VERSION}" "${dest}" "${PACKAGES_DIR}/gdb"
}
