# RISC-V ELF relocation retention for post-link optimization

## Decision

For consumers that only need static relocations applied to allocated sections,
try `-Wl,--emit-relocs-alloc` with this branch's linker. It implies
`--emit-relocs` and also restricts an explicit `-q`. The filter tests
`SHF_ALLOC` on the **input section being relocated**. It still applies
relocations to DWARF and keeps the debug data. Partial links retain all
relocations. Consumers needing debug relocation records should use full `-q`.

For the RISC-V lld executable this reduced elapsed time by 28% and logical
file size by 63% relative to the original `-q`. Compared with a normal link,
the remaining overhead was 15% time, 18% size and 4% peak RSS. The separate
local symbol index change alone saved 9% time and about 516 MiB peak RSS on
this link while preserving the output byte for byte.

## Method

The baseline was fa241cf9d1d7. Debian Clang and lld 19.1.7 built a Release
Clang 24 and lld on x86-64 with X86 and RISCV targets. Stage two used this
compiler with the Debian riscv64-linux-gnu GCC 14 headers and libraries.
Both stage-two architectures enabled only the RISCV LLVM backend. The
programs were PIEs built with -O2 -g -DNDEBUG, function and data sections,
--gc-sections, and -mrelax on RISC-V. The stage-two lld includes the
experimental source changes. All linker comparisons reused identical objects.

The machine reported an i7-13700 and 31 GiB RAM. Each group used the same
Ninja link command with the linker selected via --ld-path, 12 linker threads,
time tracing enabled and build IDs omitted. The order was shuffled each round.
Tables report the median after one warmup round. Time includes the compiler
driver. Size is logical ELF length in MiB, independent of sparse file storage.
RSS is the peak reported by wait4. Short timings are sensitive to system load.

## Main comparison

Each cell gives seconds / MiB. Three measured rounds. Full means the original
linker with -q. Indexed means the patched linker with -q. Alloc means the
patched linker with --emit-relocs-alloc.

| Architecture and program | Plain | Full | Indexed | Alloc |
|---|---:|---:|---:|---:|
| RV64 lld | 2.541 / 709.6 | 4.070 / 2256.0 | 3.722 / 2256.0 | 2.923 / 837.5 |
| RV64 llvm-dwarfdump | 0.443 / 119.1 | 0.665 / 356.4 | 0.656 / 356.4 | 0.506 / 134.9 |
| RV64 llvm-readobj | 0.518 / 133.6 | 0.770 / 413.6 | 0.721 / 413.6 | 0.546 / 152.5 |
| RV64 llvm-mc | 0.190 / 39.3 | 0.285 / 120.1 | 0.271 / 120.1 | 0.207 / 45.3 |
| x86-64 llvm-mc | 0.077 / 38.7 | 0.091 / 55.8 | 0.092 / 55.8 | 0.085 / 40.0 |

Peak RSS for RV64 lld was 5829, 7896, 7380 and 6039 MiB respectively.
The x86-64 control has only 9,117 symbols with -q versus 948,568 for RV64
llvm-mc. The index optimization has little value for the smaller table.

## Where the bytes go

RV64 lld retains 3,801,047 allocated-section RELA slots. Full -q also
reserves 41,259,479 non-allocated slots (944 MiB), dominated by
.debug_loclists, .debug_str_offsets and .debug_rnglists. All of the latter
41,259,479 slots had relocation type zero. Symbol count falls from 18,756,224
to 1,613,754 when the new filter also avoids marking symbols used only by
non-allocated sections. The savings from .symtab and .strtab together are
about 474 MiB.

In InputSection::copyRelocations, a relaxing RISC-V final link copies the
internal relocation vector. scanRelocations scans allocated sections and
relocateNonAlloc consumes raw records directly. The resulting empty slots
in debug relocation sections are a separate correctness concern for full
-q. This experiment leaves that behavior unchanged. On x86-64 llvm-mc,
648,764 of 688,546 non-allocated slots had nonzero type.

The local index optimization uses the existing dynsymIndex slot for locals
after sorting .symtab. Locals cannot enter .dynsym. Section symbols retain
the output-section lookup and non-locals retain the separate lazy map.

## Why changing the MC hook is insufficient

A separate experiment took Clang 24 assembly for LLVM Support/StringRef.cpp
and assembled the same input with three llvm-mc variants, explicitly selecting
+relax. The restricted variant allowed section symbols only for R_RISCV_32
and R_RISCV_64 targeting defined symbols in non-linker-relaxable sections,
subject to the generic ELF checks. Neither experimental MC change is shipped.

| Policy | Symbols | RELA slots | Object bytes |
|---|---:|---:|---:|
| Original | 6,441 | 12,712 | 831,880 |
| Restricted | 2,895 | 12,712 | 683,920 |
| Always allow section symbols | 135 | 12,712 | 601,160 |

ELFObjectWriter::useSectionSymbol selects the representation of an existing
relocation. RISCVAsmBackend handles unresolved fixups, including paired
ADD/SUB or SET/SUB records for differences across relaxation boundaries.
Changing the former does not remove the latter. Absolute symbol offsets
can change during relaxation. For example, assemble the following with
llvm-mc -triple=riscv64 -mattr=+relax -filetype=obj and link at -Ttext=0x10000.

```asm
.text
.globl _start
_start:
  call f
.Lafter:
  nop
f:
  ret
.section .debug_addr,"",@progbits
  .quad .Lafter
```

The call becomes a four-byte jal. The original and restricted assemblers
produce 0x10004 in .debug_addr. Unconditionally returning false from
needsRelocateWithSymbol leaves the stale address 0x10008.

## Validation and limits

* The five main inputs produced byte-identical full -q files with the two
  linkers. Full versus Alloc matched all file-backed allocated and .debug
  section contents. All retained static RELA entries matched in order after
  resolving symbol indices to name, binding/type, visibility, section name,
  value and size. This included all 3,801,047 entries for RV64 lld.
* BOLT ignores relocations applied to non-allocated sections in
  RewriteInstance.cpp. llvm-bolt ran on RV64 llvm-mc with --relocs
  --reorder-functions=cdsort, both with and without --update-debug-sections,
  on Full and Alloc. All four rewrites succeeded and produced identical
  .text bytes. No execution profile was available. The targets were not
  executed. BOLT warned about __global_pointer$ in both modes.
* llvm-dwarfdump --verify reported range errors even on the plain link.
  Plain, Full and Alloc all reported 15,873 parent containment errors,
  398 overlapping DW_AT_ranges, 4,919 overlapping DIE ranges and 900 invalid
  ranges. With --no-gc-sections the counts fell to 3,129, 193, 1,081 and 202
  in each mode. These errors remain unresolved. Matching bytes do not
  establish DWARF correctness.
* check-lld-elf passed 1,348 tests with 714 unsupported and no failures
  in the X86/RISCV build.

## Separating compiler and linker choices

RV64 llvm-mc, five measured rounds after warmup for each additional row.
The baseline is repeated from above. Times are seconds and sizes are MiB.
The last column counts full -q static RELA slots for non-allocated sections.

| Build or link change | Plain | Full | Indexed | Alloc | Slots |
|---|---:|---:|---:|---:|---:|
| -mrelax -g | 0.190 / 39.3 | 0.285 / 120.1 | 0.271 / 120.1 | 0.207 / 45.3 | 2,223,114 |
| Link only --no-relax | 0.192 / 39.3 | 0.293 / 120.2 | 0.275 / 120.2 | 0.206 / 45.4 | 2,223,114 |
| Rebuild -mno-relax -g | 0.139 / 38.9 | 0.205 / 74.2 | 0.195 / 74.2 | 0.142 / 41.3 | 683,052 |
| -mrelax -gline-tables-only | 0.140 / 14.0 | 0.182 / 46.9 | 0.175 / 46.9 | 0.157 / 20.1 | 805,892 |
| -mrelax -g0 | 0.072 / 6.5 | 0.083 / 12.5 | 0.081 / 12.5 | 0.079 / 12.5 | 0 |
| Link only --strip-debug | 0.173 / 6.5 | 0.189 / 12.6 | 0.188 / 12.6 | 0.188 / 12.6 | 0 |

Link-only --no-relax preserved the input relocation count and changed all
2,223,114 non-allocated slots from type zero to nonzero. Rebuilding with
-mno-relax (also forwarded to lld as --no-relax) reduced the count by 69%.
With -g0 the two retention policies have essentially the same cost.
Link-time stripping loses DWARF and still incurs much of the input cost.
The byte comparison and normalized relocation checks also passed for these
five configurations.

## Reproduction outline

Build the baseline and patched host linkers separately. Use the same host
Clang for all compilations. An example stage-two configuration follows.
HOST points to the absolute host build directory containing bin/llvm-tblgen.

```sh
cmake -G Ninja -S llvm -B rv \
  -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=riscv64 \
  -DLLVM_HOST_TRIPLE=riscv64-unknown-linux-gnu \
  -DCMAKE_C_COMPILER="$HOST/bin/clang" -DCMAKE_CXX_COMPILER="$HOST/bin/clang++" \
  -DCMAKE_C_COMPILER_TARGET=riscv64-linux-gnu \
  -DCMAKE_CXX_COMPILER_TARGET=riscv64-linux-gnu \
  -DCMAKE_ASM_COMPILER_TARGET=riscv64-linux-gnu \
  -DCMAKE_C_FLAGS=-mrelax -DCMAKE_CXX_FLAGS=-mrelax \
  -DCMAKE_AR="$HOST/bin/llvm-ar" -DCMAKE_RANLIB="$HOST/bin/llvm-ranlib" \
  -DLLVM_NATIVE_TOOL_DIR="$HOST/bin" -DLLVM_TABLEGEN="$HOST/bin/llvm-tblgen" \
  -DLLVM_USE_LINKER=lld -DLLVM_TARGETS_TO_BUILD=RISCV \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo -DLLVM_ENABLE_PROJECTS=lld \
  -DLLVM_ENABLE_ZLIB=OFF -DLLVM_ENABLE_ZSTD=OFF -DLLVM_ENABLE_LIBXML2=OFF \
  -DLLVM_ENABLE_LIBEDIT=OFF
ninja -C rv include/llvm/CodeGen/GenVT.inc
ninja -C rv llvm-mc llvm-readobj llvm-dwarfdump lld
ninja -C rv -t commands lld | tail -1
```

Replay the final link inside rv with separate output paths, replacing
-fuse-ld=lld with --ld-path pointing at each ld.lld. Use
`-Wl,--threads=12,--time-trace=trace.json,--time-trace-granularity=5000`
and the retention option from the table. Check sizes with stat, compare
full outputs with cmp and inspect section counts with llvm-readelf -SW.
