# Test what -z stable-layout does with named sections, weak and COMDAT data,
# merged strings, exception tables, debug information, the map file and the place
# of the stack and the heap.

# RUN: rm -rf %t && split-file %s %t && cd %t
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown main.s -o main.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown lib.s -o lib.o
# RUN: llvm-ar rcs lib.a lib.o

## Without the option.
# RUN: wasm-ld -o normal.wasm main.o lib.a -Map=normal.map
# RUN: obj2yaml normal.wasm | FileCheck %s --check-prefix=NORMAL

# RUN: wasm-ld -z stable-layout -o stable.wasm main.o lib.a -Map=stable.map
# RUN: obj2yaml stable.wasm | FileCheck %s --check-prefix=STABLE
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr stable.wasm | FileCheck %s --check-prefix=DIS
# RUN: FileCheck %s --check-prefix=MAP < stable.map

## The copy of a weak or COMDAT definition that is used is the first one of the
## link, as without the option, and it stays with the data of its file.
# RUN: wasm-ld -z stable-layout -o lib-first.wasm --whole-archive lib.a --no-whole-archive main.o
# RUN: obj2yaml lib-first.wasm | FileCheck %s --check-prefix=LIB-FIRST

## The stack and the heap follow the data at a multiple of 64 KiB.
# RUN: wasm-ld -z stable-layout --no-stack-first -o stack-last.wasm main.o lib.a --export=__data_end --export=__heap_base
# RUN: obj2yaml stack-last.wasm | FileCheck %s --check-prefix=STACK-LAST

## The data ends at 0xfffe080c here.  At the next multiple of 64 KiB the stack
## would end, and the heap begin, behind the last address.  So the data ends where
## it does without the option.
# RUN: wasm-ld -z stable-layout --no-stack-first --global-base=4294836224 -o high.wasm main.o lib.a --export=__data_end --export=__heap_base
# RUN: obj2yaml high.wasm | FileCheck %s --check-prefix=HIGH

#      NORMAL:   - Type:            DATA{{$}}
# NORMAL-NEXT:     Segments:
#      NORMAL:           Value:           65536
# NORMAL-NEXT:         Content:         74776F006F6E650074687265650000004500000055000000
#      NORMAL:           Value:           65560
# NORMAL-NEXT:         Content:         '4600000056000000'
#      NORMAL:           Value:           65568
# NORMAL-NEXT:         Content:         '11000000220000003300000051000000'
#      NORMAL:           Value:           65584
# NORMAL-NEXT:         Content:         '4400000054000000'
#  NORMAL-NOT:           Value:

## Strings are merged within the data of lib.a and within that of main.o.  The
## exception table of each follows them.
#      STABLE:   - Type:            DATA{{$}}
# STABLE-NEXT:     Segments:
#      STABLE:           Value:           65536
# STABLE-NEXT:         Content:         74776F00746872656500000055000000
#      STABLE:           Value:           65552
# STABLE-NEXT:         Content:         '51000000'
## The named sections are in one piece and in the order of the link.  A name that
## only begins like .rodata is one of them.
#      STABLE:           Value:           65556
# STABLE-NEXT:         Content:         '4600000056000000'
#      STABLE:           Value:           65564
# STABLE-NEXT:         Content:         '4400000054000000'
#      STABLE:           Value:           66560
# STABLE-NEXT:         Content:         74776F006F6E650045000000
#      STABLE:           Value:           67584
# STABLE-NEXT:         Content:         '110000002200000033000000'
#  STABLE-NOT:           Value:
## Debug information has the new addresses: main_data, main_table, lib_data and
## lib_table.
#      STABLE:     Name:            .debug_info
# STABLE-NEXT:     Payload:         {{'?}}0008010008040100100001000C000100{{'?}}

## main_data, weak_data, group_data, __start_named, __stop_named and main_table.
#   DIS-LABEL: <_start>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 67584
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67588
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67592
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65564
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65572
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 66568
#    DIS-NEXT:   drop
#   DIS-LABEL: <lib_func>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 65548
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65552
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67588
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67592
#    DIS-NEXT:   drop

#      MAP:    Addr      Off     Size Out     In      Symbol
#      MAP:   10000 {{.*}} 10 .rodata{{$}}
#      MAP:   10010 {{.*}} 4 .data{{$}}
#      MAP:   10010 {{.*}} lib_data{{$}}
#      MAP:   10014 {{.*}} 8 .rodata_x{{$}}
#      MAP:   1001c {{.*}} 8 named{{$}}
#      MAP:   10400 {{.*}} c .rodata{{$}}
#      MAP:   10800 {{.*}} c .data{{$}}
#      MAP:   10800 {{.*}} main_data{{$}}
#      MAP:   10804 {{.*}} weak_data{{$}}
#      MAP:   10808 {{.*}} group_data{{$}}

#      LIB-FIRST:   - Type:            DATA{{$}}
# LIB-FIRST-NEXT:     Segments:
#      LIB-FIRST:           Value:           65536
#      LIB-FIRST:           Value:           65552
# LIB-FIRST-NEXT:         Content:         '510000005200000053000000'
#      LIB-FIRST:           Value:           65564
# LIB-FIRST-NEXT:         Content:         '5600000046000000'
#      LIB-FIRST:           Value:           65572
# LIB-FIRST-NEXT:         Content:         '5400000044000000'
#      LIB-FIRST:           Value:           66560
#      LIB-FIRST:           Value:           67584
# LIB-FIRST-NEXT:         Content:         '11000000'
#  LIB-FIRST-NOT:           Value:

## __stack_pointer, __data_end and __heap_base.
#      STACK-LAST:   - Type:            GLOBAL
#      STACK-LAST:           Value:           131072
#      STACK-LAST:           Value:           65536
#      STACK-LAST:           Value:           131072
#      STACK-LAST:   - Type:            DATA{{$}}
# STACK-LAST-NEXT:     Segments:
#      STACK-LAST:           Value:           1024
#      STACK-LAST:           Value:           1040
#      STACK-LAST:           Value:           1044
#      STACK-LAST:           Value:           1052
#      STACK-LAST:           Value:           2048
#      STACK-LAST:           Value:           3072
#  STACK-LAST-NOT:           Value:

## The same three, as signed numbers: 0xffff0810, 0xfffe080c and 0xffff0810.
#      HIGH:   - Type:            GLOBAL
#      HIGH:           Value:           -63472
#      HIGH:           Value:           -129012
#      HIGH:           Value:           -63472
#      HIGH:   - Type:            EXPORT

#--- main.s
.functype lib_func () -> ()
.globaltype __stack_pointer, i32

.globl _start
_start:
  .functype _start () -> ()
  i32.const main_data
  drop
  i32.const weak_data
  drop
  i32.const group_data
  drop
  i32.const __start_named
  drop
  i32.const __stop_named
  drop
  i32.const main_table
  drop
  i32.const main_strings
  drop
  global.get __stack_pointer
  drop
  call lib_func
  end_function

.section .data.main_data,"",@
.p2align 2
main_data:
  .int32 0x11
  .size main_data, 4

.section .data.weak_data,"",@
.weak weak_data
.p2align 2
weak_data:
  .int32 0x22
  .size weak_data, 4

.section .data.group_data,"G",@,group_data,comdat
.weak group_data
.p2align 2
group_data:
  .int32 0x33
  .size group_data, 4

.section .rodata.strings,"S",@
main_strings:
  .asciz "one"
  .asciz "two"
  .size main_strings, 8

.section .rodata.gcc_except_table._start,"",@
.p2align 2
main_table:
  .int32 0x45
  .size main_table, 4

.section .debug_info,"",@
  .int32 main_data
  .int32 main_table

.section named,"R",@
.p2align 2
main_named:
  .int32 0x44
  .size main_named, 4

.section .rodata_x,"R",@
.p2align 2
main_rodata_x:
  .int32 0x46
  .size main_rodata_x, 4

#--- lib.s
.globl lib_func
lib_func:
  .functype lib_func () -> ()
  i32.const lib_table
  drop
  i32.const lib_data
  drop
  i32.const weak_data
  drop
  i32.const group_data
  drop
  i32.const lib_strings
  drop
  end_function

.section .data.lib_data,"",@
.p2align 2
lib_data:
  .int32 0x51
  .size lib_data, 4

.section .data.weak_data,"",@
.weak weak_data
.p2align 2
weak_data:
  .int32 0x52
  .size weak_data, 4

.section .data.group_data,"G",@,group_data,comdat
.weak group_data
.p2align 2
group_data:
  .int32 0x53
  .size group_data, 4

.section .rodata.strings,"S",@
lib_strings:
  .asciz "two"
  .asciz "three"
  .size lib_strings, 10

.section .rodata.gcc_except_table.lib_func,"",@
.p2align 2
lib_table:
  .int32 0x55
  .size lib_table, 4

.section .debug_info,"",@
  .int32 lib_data
  .int32 lib_table

.section named,"R",@
.p2align 2
lib_named:
  .int32 0x54
  .size lib_named, 4

.section .rodata_x,"R",@
.p2align 2
lib_rodata_x:
  .int32 0x56
  .size lib_rodata_x, 4
