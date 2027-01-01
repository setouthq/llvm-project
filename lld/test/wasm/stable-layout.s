# Test that -z stable-layout keeps the addresses and the function table entries
# of everything that did not change when one object of the link does.

# RUN: rm -rf %t && split-file %s %t && cd %t
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown main.s -o main.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown main-edited.s -o main-edited.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown other.s -o other.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown work.s -o work.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown lib.s -o lib.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown -mattr=+reference-types,+tail-call tables.s -o tables.o
# RUN: llvm-ar rcs work.a work.o
# RUN: llvm-ar rcs lib.a lib.o

## Without the option the data and the table entries follow the order of the
## link and there are no gaps.
# RUN: wasm-ld -o normal.wasm main.o other.o work.a lib.a --export=__data_end --export=__heap_base
# RUN: obj2yaml normal.wasm | FileCheck %s --check-prefix=NORMAL
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr normal.wasm | FileCheck %s --check-prefix=NORMAL-DIS

## With it an edit to main.o leaves the other three functions as they were.
# RUN: wasm-ld -z stable-layout=work.a -o stable.wasm main.o other.o work.a lib.a --export=__data_end --export=__heap_base
# RUN: obj2yaml stable.wasm | FileCheck %s --check-prefixes=STABLE,FIRST
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr stable.wasm | FileCheck %s --check-prefix=DIS

# RUN: wasm-ld -z stable-layout=work.a -o edited.wasm main-edited.o other.o work.a lib.a --export=__data_end --export=__heap_base
# RUN: obj2yaml edited.wasm | FileCheck %s --check-prefixes=STABLE,EDITED
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr edited.wasm | FileCheck %s --check-prefix=DIS

## An archive that is not named is placed with the other files, without a gap.
# RUN: wasm-ld -z stable-layout -o unnamed.wasm main.o other.o work.a lib.a
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr unnamed.wasm | FileCheck %s --check-prefix=UNNAMED

## Indirect calls and instructions for other tables do not see the size of the
## function table, so it has room.  The function "size" is not linked here.
# RUN: wasm-ld --verbose -z stable-layout -o calls.wasm main.o other.o work.a lib.a tables.o --export=calls 2>&1 | FileCheck %s --check-prefix=ROOM
# RUN: obj2yaml calls.wasm | FileCheck %s --check-prefix=CALLS
#   ROOM-NOT: is not rounded up
#      CALLS:   - Type:            TABLE
#      CALLS:         ElemType:        FUNCREF
# CALLS-NEXT:         Limits:
# CALLS-NEXT:           Flags:           [ HAS_MAX ]
# CALLS-NEXT:           Minimum:         0x100
# CALLS-NEXT:           Maximum:         0x100

## table.size does see it, so the table has the size that it has without the
## option.  Its entries are still in the new order.
# RUN: wasm-ld --verbose -z stable-layout -o size.wasm main.o other.o work.a lib.a tables.o --export=calls --export=size 2>&1 | FileCheck %s --check-prefix=NO-ROOM
# RUN: obj2yaml size.wasm | FileCheck %s --check-prefix=SIZE
#    NO-ROOM: -z stable-layout: the size of the function table is not rounded up because table instructions use it
#       SIZE:   - Type:            TABLE
#       SIZE:         ElemType:        FUNCREF
#  SIZE-NEXT:         Limits:
#  SIZE-NEXT:           Flags:           [ HAS_MAX ]
#  SIZE-NEXT:           Minimum:         0x5
#  SIZE-NEXT:           Maximum:         0x5
#       SIZE:   - Type:            ELEM
#       SIZE:         Functions:       [ 2, 3, 0, 1 ]

## So do table.get and table.copy, also if the function table is the second of
## the two tables that an instruction names.
# RUN: wasm-ld --verbose -z stable-layout -o get.wasm main.o other.o work.a lib.a tables.o --export=get 2>&1 | FileCheck %s --check-prefix=NO-ROOM
# RUN: obj2yaml get.wasm | FileCheck %s --check-prefix=SEEN
# RUN: wasm-ld --verbose -z stable-layout -o copy.wasm main.o other.o work.a lib.a tables.o --export=copy 2>&1 | FileCheck %s --check-prefix=NO-ROOM
# RUN: obj2yaml copy.wasm | FileCheck %s --check-prefix=SEEN
#       SEEN:   - Type:            TABLE
#   SEEN-NOT:           Minimum:         0x100
#       SEEN:           Minimum:         0x5
#  SEEN-NEXT:           Maximum:         0x5
#   SEEN-NOT:           Minimum:         0x100
#       SEEN:   - Type:            MEMORY

## The next multiple of 256 would not fit in 32 bits, so the table keeps its size.
## Its entries are in the new order all the same.
# RUN: wasm-ld -z stable-layout --table-base=4294967040 -o high.wasm main.o other.o work.a lib.a
# RUN: obj2yaml high.wasm | FileCheck %s --check-prefix=HIGH
#       HIGH:   - Type:            TABLE
#       HIGH:           Minimum:         0xFFFFFF04
#  HIGH-NEXT:           Maximum:         0xFFFFFF04
#       HIGH:   - Type:            ELEM
#       HIGH:         Functions:       [ 2, 3, 0, 1 ]

## The option can be repeated.  A name that is not in the link is reported with
## --verbose.  The outputs that are compared have one name, because it is part of
## them.
# RUN: mkdir one two
# RUN: wasm-ld -z stable-layout=work.a -o one/out.wasm main.o other.o work.a lib.a
# RUN: wasm-ld --verbose -z stable-layout -z stable-layout=work.a -z stable-layout=absent.a -o two/out.wasm main.o other.o work.a lib.a 2>&1 | FileCheck %s --check-prefix=VERBOSE
# RUN: cmp one/out.wasm two/out.wasm
# VERBOSE-NOT: -z stable-layout=work.a
#     VERBOSE: -z stable-layout=absent.a: no member of this archive is used
# VERBOSE-NOT: -z stable-layout=work.a

## The output depends on nothing but the inputs.
# RUN: wasm-ld -z stable-layout=work.a -o two/out.wasm main.o other.o work.a lib.a
# RUN: cmp one/out.wasm two/out.wasm
# RUN: wasm-ld --threads=1 -z stable-layout=work.a -o two/out.wasm main.o other.o work.a lib.a
# RUN: cmp one/out.wasm two/out.wasm

## The last one counts.
# RUN: wasm-ld -o one/out.wasm main.o other.o work.a lib.a
# RUN: wasm-ld -z stable-layout=work.a -z nostable-layout -o two/out.wasm main.o other.o work.a lib.a
# RUN: cmp one/out.wasm two/out.wasm
# RUN: wasm-ld -z stable-layout -o one/out.wasm main.o other.o work.a lib.a
# RUN: wasm-ld -z stable-layout=work.a -z nostable-layout -z stable-layout -o two/out.wasm main.o other.o work.a lib.a
# RUN: cmp one/out.wasm two/out.wasm

#      NORMAL:   - Type:            TABLE
#      NORMAL:           Minimum:         0x5
# NORMAL-NEXT:           Maximum:         0x5
#      NORMAL:   - Type:            ELEM
#      NORMAL:         Functions:       [ 0, 1, 2, 3 ]
#      NORMAL:   - Type:            DATA{{$}}
# NORMAL-NEXT:     Segments:
#      NORMAL:           Value:           65536
# NORMAL-NEXT:         Content:         616200006F000000770000006C000000
#      NORMAL:           Value:           65552
#  NORMAL-NOT:           Value:

# NORMAL-DIS-LABEL: <other_func>:
#       NORMAL-DIS:   i32.const 65540
#       NORMAL-DIS:   i32.const 65556
#       NORMAL-DIS:   i32.const 65572
# NORMAL-DIS-LABEL: <lib_func>:
#       NORMAL-DIS:   i32.const 65548
#       NORMAL-DIS:   i32.const 65564
#       NORMAL-DIS:   i32.const 65580
#       NORMAL-DIS:   i32.const 4

## The table has room.  The entry of lib.a comes first, then that of work.a, then
## those of main.o and other.o.
#      STABLE:   - Type:            TABLE
#      STABLE:           Minimum:         0x100
# STABLE-NEXT:           Maximum:         0x100
## __data_end and __heap_base are multiples of 64 KiB.  Nothing uses
## __stack_pointer, so there is no global for it.
#      STABLE:   - Type:            GLOBAL
#      STABLE:           Value:           131072
#      STABLE:           Value:           131072
#  STABLE-NOT:           Value:
#      STABLE:   - Type:            EXPORT
#      STABLE:   - Type:            ELEM
#       FIRST:         Functions:       [ 3, 2, 0, 1 ]
#      EDITED:         Functions:       [ 4, 3, 0, 1, 2 ]
#      STABLE:   - Type:            DATA{{$}}
# STABLE-NEXT:     Segments:
## .rodata and .data of lib.a.  Its .bss follows, at 65544.
#      STABLE:           Value:           65536
# STABLE-NEXT:         Content:         6C000000
#      STABLE:           Value:           65540
# STABLE-NEXT:         Content:         '01000000'
## .rodata and .data of work.a, each at a multiple of 1 KiB.  Its .bss follows, at
## 68608.
#      STABLE:           Value:           66560
# STABLE-NEXT:         Content:         '77000000'
#      STABLE:           Value:           67584
# STABLE-NEXT:         Content:         '02000000'
## .rodata of main.o and other.o.
#      STABLE:           Value:           69632
#  FIRST-NEXT:         Content:         '616200'
# EDITED-NEXT:         Content:         6162636465666768696A6B6C6D6E6F7000
#      STABLE:           Value:           70656
# STABLE-NEXT:         Content:         6F000000
## .data of the same files.
#      STABLE:           Value:           71680
#  FIRST-NEXT:         Content:         '03000000'
# EDITED-NEXT:         Content:         '030000000400000009000000'
#      STABLE:           Value:           72704
#  STABLE-NOT:           Value:

## The .bss of main.o and other.o is at 73728 and 74752.
#   DIS-LABEL: <other_func>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 70656
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 72704
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 74752
#    DIS-NEXT:   drop
#    DIS-NEXT:   end
#   DIS-LABEL: <work_func>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 66560
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67584
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 68608
#    DIS-NEXT:   drop
#    DIS-NEXT:   end
#   DIS-LABEL: <lib_func>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 65536
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65540
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65544
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 1
#    DIS-NEXT:   drop
#    DIS-NEXT:   end

# UNNAMED-LABEL: <work_func>:
#       UNNAMED:   i32.const 65536
#       UNNAMED:   i32.const 65544
#       UNNAMED:   i32.const 65552
# UNNAMED-LABEL: <lib_func>:
#       UNNAMED:   i32.const 65540
#       UNNAMED:   i32.const 65548
#       UNNAMED:   i32.const 65556
#       UNNAMED:   i32.const 2

#--- main.s
.functype other_func () -> ()
.functype work_func () -> ()
.functype lib_func () -> ()

.globl _start
_start:
  .functype _start () -> ()
  i32.const main_text
  drop
  i32.const main_data
  drop
  i32.const main_zero
  drop
  i32.const _start
  drop
  call other_func
  call work_func
  call lib_func
  end_function

.section .rodata.main_text,"",@
main_text:
  .asciz "ab"
  .size main_text, 3

.section .data.main_data,"",@
.p2align 2
main_data:
  .int32 _start
  .size main_data, 4

.section .bss.main_zero,"",@
.p2align 2
main_zero:
  .int32 0
  .size main_zero, 4

#--- main-edited.s
## A longer text, more data, more zeros, a new function and a new table entry.
.functype other_func () -> ()
.functype work_func () -> ()
.functype lib_func () -> ()

.globl _start
_start:
  .functype _start () -> ()
  i32.const main_text
  drop
  i32.const main_data
  drop
  i32.const main_zero
  drop
  i32.const _start
  drop
  call other_func
  call work_func
  call lib_func
  end_function

new_func:
  .functype new_func () -> ()
  end_function

.section .rodata.main_text,"",@
main_text:
  .asciz "abcdefghijklmnop"
  .size main_text, 17

.section .data.main_data,"",@
.p2align 2
main_data:
  .int32 _start
  .int32 new_func
  .int32 9
  .size main_data, 12

.section .bss.main_zero,"",@
.p2align 2
main_zero:
  .skip 40
  .size main_zero, 40

#--- other.s
.globl other_func
other_func:
  .functype other_func () -> ()
  i32.const other_text
  drop
  i32.const other_data
  drop
  i32.const other_zero
  drop
  end_function

.section .rodata.other_text,"",@
.p2align 2
other_text:
  .int32 0x6f
  .size other_text, 4

.section .data.other_data,"",@
.p2align 2
other_data:
  .int32 other_func
  .size other_data, 4

.section .bss.other_zero,"",@
.p2align 2
other_zero:
  .int32 0
  .size other_zero, 4

#--- work.s
.globl work_func
work_func:
  .functype work_func () -> ()
  i32.const work_text
  drop
  i32.const work_data
  drop
  i32.const work_zero
  drop
  end_function

.section .rodata.work_text,"",@
.p2align 2
work_text:
  .int32 0x77
  .size work_text, 4

.section .data.work_data,"",@
.p2align 2
work_data:
  .int32 work_func
  .size work_data, 4

.section .bss.work_zero,"",@
.p2align 2
work_zero:
  .int32 0
  .size work_zero, 4

#--- lib.s
.globl lib_func
lib_func:
  .functype lib_func () -> ()
  i32.const lib_text
  drop
  i32.const lib_data
  drop
  i32.const lib_zero
  drop
  i32.const lib_func
  drop
  end_function

.section .rodata.lib_text,"",@
.p2align 2
lib_text:
  .int32 0x6c
  .size lib_text, 4

.section .data.lib_data,"",@
.p2align 2
lib_data:
  .int32 lib_func
  .size lib_data, 4

.section .bss.lib_zero,"",@
.p2align 2
lib_zero:
  .int32 0
  .size lib_zero, 4

#--- tables.s
.tabletype __indirect_function_table, funcref
.tabletype other_table, externref
other_table:
.tabletype copy_table, funcref
copy_table:

.globl calls
calls:
  .functype calls () -> ()
  i32.const 0
  call_indirect __indirect_function_table, () -> ()
  table.size other_table
  drop
  i32.const 0
  return_call_indirect __indirect_function_table, () -> ()
  end_function

.globl size
size:
  .functype size () -> ()
  table.size __indirect_function_table
  drop
  end_function

.globl get
get:
  .functype get () -> ()
  i32.const 0
  table.get __indirect_function_table
  drop
  end_function

.globl copy
copy:
  .functype copy () -> ()
  i32.const 0
  i32.const 0
  i32.const 0
  table.copy copy_table, __indirect_function_table
  end_function
