# Binutils 2.45 on Solaris 7 SPARC

Rebuilt binutils and zlib from their checksum-pinned recipes with GCC 15.3 and the pipeline's pinned libsolcompat. Both exact SVR4 datastreams installed with dependency checks enabled and passed pkgchk on an emulated SPARCstation 4.

The installed assembler created a SPARC object. GNU ar archived it, and nm and objdump found the test symbol. The installed linker selected Solaris libc and kept legacy constructors and destructors separate from the init and fini arrays in its executable and shared-library scripts. GNU ld reported version 2.45.
