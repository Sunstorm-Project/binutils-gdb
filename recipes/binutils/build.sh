PKG_CODE="SSTbinut"
VERSION="2.45"
URL="https://ftpmirror.gnu.org/gnu/binutils/binutils-${VERSION}.tar.xz"
SHA256="c50c0e7f9cb188980e2cc97e4537626b1672441815587f1eab69d2a1bfbef5d2"

build_binutils() {
    local TARGET_CPP="${CC} --sysroot=${SYSROOT} -E"
    local TARGET_CXXCPP="${CXX} --sysroot=${SYSROOT} -E"
    banner "Building: binutils ${VERSION}"
    ensure_deps binutils || return 1
    local dest="${STAGING}/binutils"
    rm -rf "$dest" "${WORK}/binutils-${VERSION}"

    download "${URL}" "${SOURCES}/binutils-${VERSION}.tar.xz" || return 1
    verify_sha256 "${SOURCES}/binutils-${VERSION}.tar.xz" "${SHA256}" || return 1
    cd "$WORK" && tar xf "${SOURCES}/binutils-${VERSION}.tar.xz"

    # Solaris 7 mmap(2) returns EINVAL for non-page-aligned file offsets.
    # BFD's `_bfd_mmap_temporary` never checks for MAP_FAILED return, so
    # when `_bfd_elf_slurp_version_tables` mmaps a Verneed section that
    # starts at a non-page-aligned offset (as in `/usr/lib/libc.so.1`
    # where the Verneed is at 0x176ac), the caller dereferences the
    # returned 0xFFFFFFFF → SIGSEGV in `bfd_getb16` → `collect2: fatal
    # error: ld terminated with signal 11`.  The existing mmap-persistent
    # path has the fall-back for MAP_FAILED (line ~1155 of libbfd.c);
    # mmap-temporary just forgot it.  Propagate the same `_bfd_malloc_and_read`
    # fallback to the temporary path so no caller can ever see a
    # MAP_FAILED pointer.
    log "  Patching libbfd.c: _bfd_mmap_temporary must handle MAP_FAILED on Solaris 7..."
    local bfd_libbfd_c="${WORK}/binutils-${VERSION}/bfd/libbfd.c"
    python3 - "${bfd_libbfd_c}" <<'PYEOF' || { log "    WARNING: libbfd.c MAP_FAILED patch failed"; return 1; }
import sys
path = sys.argv[1]
src = open(path).read()
old = '''  if (rsize < _bfd_minimum_mmap_size)
    {
      void *mem = _bfd_malloc_and_read (abfd, rsize, rsize);
      /* NB: Set *MAP_ADDR to MEM and *MAP_SIZE to 0 to indicate that
	 _bfd_malloc_and_read is called.  */
      *map_addr = mem;
      *map_size = 0;
      return mem;
    }

  return bfd_mmap_local (abfd, rsize, map_addr, map_size);
}'''
new = '''  if (rsize < _bfd_minimum_mmap_size)
    {
      void *mem = _bfd_malloc_and_read (abfd, rsize, rsize);
      /* NB: Set *MAP_ADDR to MEM and *MAP_SIZE to 0 to indicate that
	 _bfd_malloc_and_read is called.  */
      *map_addr = mem;
      *map_size = 0;
      return mem;
    }

  void *mem = bfd_mmap_local (abfd, rsize, map_addr, map_size);
  /* On Solaris 7, mmap() returns EINVAL (=> MAP_FAILED) for non-page-
     aligned file offsets; the Verneed section of /usr/lib/libc.so.1
     lives at 0x176ac which is not page-aligned.  Fall back to malloc +
     read so callers never see MAP_FAILED as a valid pointer.  */
  if (mem == MAP_FAILED)
    {
      mem = _bfd_malloc_and_read (abfd, rsize, rsize);
      *map_addr = mem;
      *map_size = 0;
    }
  return mem;
}'''
if old not in src:
    print("PATCH FAILED: old pattern not found", file=sys.stderr)
    sys.exit(1)
open(path, "w").write(src.replace(old, new, 1))
print("PATCH OK")
PYEOF
    log "    libbfd.c patched"

    # binutils has a parallel make race in libiberty — build it first
    # sequentially, then the rest can go parallel safely.
    local binutils_build_dir="${WORK}/binutils-build"
    rm -rf "${binutils_build_dir}"
    mkdir -p "${binutils_build_dir}"
    cd "${binutils_build_dir}"

    # libiberty's sub-configure runs independently of binutils' top-level
    # configure, so cache vars passed as ./configure arguments don't reach
    # it.  Load the shared SST cache as env vars so every sub-configure
    # inherits them — this includes ac_cv_header_sys_prctl_h=no (libiberty
    # setproctitle.c won't compile if a sub-configure thinks sys/prctl.h
    # exists on Debian's build host).
    source_sst_cache

    # Binutils' top-level configure re-runs sub-configures in each
    # subdir (bfd, binutils, libiberty, libctf, libsframe, ...).  The
    # sub-configures inherit CPPFLAGS/CFLAGS/LDFLAGS via the environment,
    # not through the positional VAR=value overrides we pass to the
    # top-level configure — those only hit the top-level's own
    # config.cache and do not propagate to host_configargs /
    # target_configargs.  Exporting before the configure call means the
    # inner configures see the same -isystem libsolcompat/override
    # that the top-level does, so every compile unit in every subdir
    # picks up AT_FDCWD, struct addrinfo, etc. from libsolcompat.
    export CPPFLAGS="${COMMON_CPPFLAGS}"
    export CFLAGS="${COMMON_CFLAGS}"
    # The shared BFD library must use this build's PIC helper archive.
    # SDK -L paths otherwise shadow it with an installed non-PIC libiberty.a.
    export LDFLAGS="-L${WORK}/binutils-build/libiberty/pic ${COMMON_LDFLAGS}"
    export LIBS="${COMMON_LIBS}"

    log "  Configuring binutils..."
    "${WORK}/binutils-${VERSION}/configure" \
        --host="${TARGET}" \
        --build="${BUILD}" \
        --prefix="${PREFIX}" \
        --with-sysroot=/ \
        --with-build-sysroot="${SYSROOT}" \
        --disable-initfini-array \
        --with-system-zlib \
        --enable-obsolete \
        --disable-nls \
        --disable-multilib \
        --enable-shared \
        --disable-werror \
        --disable-libctf \
        --enable-install-libiberty \
        CC="${CC}" \
        CXX="${CXX}" \
        AR="${AR}" \
        AS="${AS}" \
        LD="${LD}" \
        RANLIB="${RANLIB}" \
        STRIP="${STRIP}" \
        NM="${NM}" \
        CPP="${TARGET_CPP}" \
        CXXCPP="${TARGET_CXXCPP}" \
        > "${LOGS}/binutils-configure.log" 2>&1 \
    || { log "  Configure FAILED:"; tail -50 "${LOGS}/binutils-configure.log"; return 1; }

    # Build libiberty first (serial) to avoid parallel make race
    log "  Building libiberty (serial)..."
    logged_make "${LOGS}/binutils-libiberty.log" -j1 all-libiberty
    [ -s "${WORK}/binutils-build/libiberty/pic/libiberty.a" ] \
        || { log "  Required fresh PIC libiberty archive is missing"; return 1; }

    log "  Building binutils..."
    logged_make "${LOGS}/binutils-make.log" -j"${NPROC}"

    log "  Installing binutils to staging..."
    logged_make "${LOGS}/binutils-install.log" install DESTDIR="${dest}"

    # Copy headers and libs to sysroot so downstream packages can use binutils libs
    cp -r "${dest}${PREFIX}/include"/* "${SYSROOT}${PREFIX}/include/" 2>/dev/null || true
    cp "${dest}${PREFIX}/lib"/libbfd.* "${dest}${PREFIX}/lib"/libopcodes.* \
        "${dest}${PREFIX}/lib"/libiberty.* \
        "${SYSROOT}${PREFIX}/lib/" 2>/dev/null || true

    # GNU-prefixed aliases belong to this package, never to SSTgcc's
    # separately versioned bootstrap helper set.
    for tool in ld as ar nm ranlib objdump objcopy strip readelf size strings addr2line c++filt elfedit gprof; do
        [ -x "${dest}${PREFIX}/bin/${tool}" ] || die "Missing installed binutils tool ${tool}"
        ln -sf "${tool}" "${dest}${PREFIX}/bin/g${tool}"
    done

    pkg_staging "${PKG_CODE}" "${VERSION}" "${dest}" "${PACKAGES_DIR}/binutils"
}
