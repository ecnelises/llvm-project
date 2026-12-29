# REQUIRES: riscv
# RUN: llvm-mc -filetype=obj -triple=riscv64 -mattr=+relax %s -o %t.o
# RUN: ld.lld --emit-relocs-alloc -X %t.o -o %t
# RUN: llvm-readelf -r -s %t | FileCheck %s
# RUN: ld.lld --gc-sections -q --emit-relocs-alloc -X %t.o -o %t.gc
# RUN: llvm-readelf -r -s %t.gc | FileCheck %s
# RUN: llvm-readelf -x .debug_test %t.gc | FileCheck %s --check-prefix=DATA
# RUN: ld.lld -r --emit-relocs-alloc %t.o -o %t.r
# RUN: llvm-readelf -r %t.r | FileCheck %s --check-prefix=PARTIAL

# CHECK:      Relocation section '.rela.text'
# CHECK:      R_RISCV_JAL {{.*}} .Lcallee
# CHECK-NOT:  .rela.debug_test
# CHECK:      Symbol table '.symtab'
# CHECK-NOT:  .Ldebug
# DATA:       08000000
# PARTIAL:    Relocation section '.rela.debug_test'
# PARTIAL:    R_RISCV_32

.globl _start
_start:
  call .Lcallee
.Lcallee:
  ret

.section .debug_test,"",@progbits
  .word .Ldebug
  .space 4
.Ldebug:
  .word 0
