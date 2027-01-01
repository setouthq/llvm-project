# Test that -z stable-layout changes nothing for outputs that it does not
# support, and that wrong spellings of it are reported.

# RUN: rm -rf %t && split-file %s %t && cd %t
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown main.s -o main.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown rodata.s -o rodata.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown pic.s -o pic.o
# RUN: mkdir on off

## The option does change this link.
# RUN: wasm-ld main.o -o off/exe
# RUN: wasm-ld main.o -o on/exe -z stable-layout
# RUN: not cmp off/exe on/exe

# RUN: wasm-ld -r main.o -o off/relocatable
# RUN: wasm-ld -r main.o -o on/relocatable -z stable-layout
# RUN: cmp off/relocatable on/relocatable

# RUN: wasm-ld -shared pic.o -o off/shared
# RUN: wasm-ld -shared pic.o -o on/shared -z stable-layout
# RUN: cmp off/shared on/shared

# RUN: wasm-ld -pie --no-gc-sections --no-entry pic.o -o off/pie
# RUN: wasm-ld -pie --no-gc-sections --no-entry pic.o -o on/pie -z stable-layout
# RUN: cmp off/pie on/pie

## The memory has a given size, which the gaps may not fit in.
# RUN: wasm-ld --initial-memory=131072 main.o -o off/initial
# RUN: wasm-ld --initial-memory=131072 main.o -o on/initial -z stable-layout
# RUN: cmp off/initial on/initial

# RUN: wasm-ld --max-memory=131072 main.o -o off/max
# RUN: wasm-ld --max-memory=131072 main.o -o on/max -z stable-layout
# RUN: cmp off/max on/max

## The memory comes from outside and may have a given size too.
# RUN: wasm-ld --import-memory main.o -o off/import
# RUN: wasm-ld --import-memory main.o -o on/import -z stable-layout
# RUN: cmp off/import on/import

## The memory cannot grow, so a heap that begins at the end of a page would stay
## empty.
# RUN: wasm-ld --no-growable-memory main.o -o off/fixed
# RUN: wasm-ld --no-growable-memory main.o -o on/fixed -z stable-layout
# RUN: cmp off/fixed on/fixed

# RUN: wasm-ld --shared-memory --no-check-features main.o -o off/threads
# RUN: wasm-ld --shared-memory --no-check-features main.o -o on/threads -z stable-layout
# RUN: cmp off/threads on/threads

# RUN: wasm-ld --no-merge-data-segments main.o -o off/unmerged
# RUN: wasm-ld --no-merge-data-segments main.o -o on/unmerged -z stable-layout
# RUN: cmp off/unmerged on/unmerged

## A program that asks for the region of its read-only data.
# RUN: wasm-ld rodata.o main.o -o off/rodata
# RUN: wasm-ld rodata.o main.o -o on/rodata -z stable-layout
# RUN: cmp off/rodata on/rodata

# RUN: wasm-ld --export=__rodata_end main.o -o off/export
# RUN: wasm-ld --export=__rodata_end main.o -o on/export -z stable-layout
# RUN: cmp off/export on/export

# RUN: wasm-ld --export-all main.o -o off/export-all
# RUN: wasm-ld --export-all main.o -o on/export-all -z stable-layout
# RUN: cmp off/export-all on/export-all

## --verbose tells that the option has no effect.
# RUN: wasm-ld --verbose --no-growable-memory main.o -o on/fixed -z stable-layout 2>&1 | FileCheck %s --check-prefix=FIXED
# FIXED: -z stable-layout has no effect with --no-growable-memory or --shared-memory
# RUN: wasm-ld --verbose --export-all main.o -o on/export-all -z stable-layout 2>&1 | FileCheck %s --check-prefix=RODATA
# RODATA: -z stable-layout has no effect with __rodata_start or __rodata_end

# RUN: wasm-ld main.o -o %t/unknown -z stable-layouts 2>&1 | FileCheck %s
# CHECK: warning: unknown -z value: stable-layouts

## The form with a name needs one.  Without it the option stays off.
# RUN: wasm-ld main.o -o on/exe -z stable-layout= 2>&1 | FileCheck %s --check-prefix=EMPTY
# RUN: cmp off/exe on/exe
# EMPTY: warning: unknown -z value: stable-layout={{$}}

#--- main.s
.functype weak_func () -> ()
.weak weak_func

.globl _start
_start:
  .functype _start () -> ()
  i32.const text
  drop
  i32.const data
  drop
  i32.const _start
  drop
  call weak_func
  end_function

.section .rodata.text,"",@
text:
  .asciz "text"
  .size text, 5

.section .data.data,"",@
.p2align 2
data:
  .int32 1
  .size data, 4

#--- rodata.s
.globl weak_func
weak_func:
  .functype weak_func () -> ()
  i32.const __rodata_start
  drop
  i32.const __rodata_end
  drop
  end_function

#--- pic.s
.globaltype __memory_base, i32, immutable

.globl pic_func
pic_func:
  .functype pic_func () -> (i32)
  global.get __memory_base
  i32.const pic_data@MBREL
  i32.add
  end_function

.section .data.pic_data,"",@
.p2align 2
pic_data:
  .int32 1
  .size pic_data, 4
