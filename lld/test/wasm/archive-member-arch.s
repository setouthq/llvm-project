# wasm-ld reads every member of an archive when it adds the archive, before
# any member is extracted, and checks each member's architecture right away:
# a wasm64 member stops a wasm32 link even though nothing pulls it in.

# RUN: rm -rf %t && mkdir -p %t
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown %p/Inputs/start.s -o %t/start.o
# RUN: llvm-mc -filetype=obj -triple=wasm64-unknown-unknown %s -o %t/unused64.o
# RUN: llvm-ar rcs %t/lib64.a %t/unused64.o
# RUN: not wasm-ld %t/start.o %t/lib64.a -o /dev/null 2>&1 | FileCheck %s

# CHECK: lib64.a(unused64.o): must specify -mwasm64 to process wasm64 object files

  .globl unused64
unused64:
  .functype unused64 () -> ()
  end_function
