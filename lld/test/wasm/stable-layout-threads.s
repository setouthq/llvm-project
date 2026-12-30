# Test -z stable-layout with --cooperative-threading: thread-local data, the
# passive segment it is in, and the imports that access the thread context.

# RUN: rm -rf %t && split-file %s %t && cd %t
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown main.s -o main.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown lib.s -o lib.o
# RUN: llvm-mc -filetype=obj -triple=wasm32-unknown-unknown context.s -o context.o
# RUN: llvm-ar rcs lib.a lib.o

## Without the option.
# RUN: wasm-ld --cooperative-threading --export=__wasm_init_tls -o normal.wasm main.o context.o lib.a
# RUN: obj2yaml normal.wasm | FileCheck %s --check-prefixes=IMPORTS-NORMAL,NORMAL
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr normal.wasm | FileCheck %s --check-prefix=NORMAL-DIS

# RUN: wasm-ld --cooperative-threading --export=__wasm_init_tls -z stable-layout -o stable.wasm main.o context.o lib.a
# RUN: obj2yaml stable.wasm | FileCheck %s --check-prefixes=IMPORTS,STABLE
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr stable.wasm | FileCheck %s --check-prefixes=DIS,INIT

## With an imported memory the .bss segments are filled at the start.
# RUN: wasm-ld --cooperative-threading --import-memory -z stable-layout -o import.wasm main.o context.o lib.a
# RUN: llvm-objdump -d --no-show-raw-insn --no-leading-addr import.wasm | FileCheck %s --check-prefix=FILL

## The functions that access the thread context are the first imports.
# IMPORTS-NORMAL: - Type:            IMPORT
# IMPORTS-NORMAL:       Field:           __wasm_set_tls_base
# IMPORTS-NORMAL:       Field:           __wasm_get_tls_base
# IMPORTS-NORMAL:       Field:           ext
# IMPORTS-NORMAL:       Field:           __wasm_get_stack_pointer
# IMPORTS-NORMAL:       Field:           __wasm_set_stack_pointer
# IMPORTS-NORMAL-NOT:   Field:

#        IMPORTS: - Type:            IMPORT
#        IMPORTS:       Field:           __wasm_set_tls_base
#        IMPORTS:       Field:           __wasm_get_tls_base
#        IMPORTS:       Field:           __wasm_get_stack_pointer
#        IMPORTS:       Field:           __wasm_set_stack_pointer
#        IMPORTS:       Field:           ext
#    IMPORTS-NOT:       Field:

## __init_tls_base, then the data.
#      NORMAL:   - Type:            GLOBAL
#      NORMAL:           Value:           65544
#      NORMAL:   - Type:            DATA{{$}}
# NORMAL-NEXT:     Segments:
# NORMAL-NEXT:       - SectionOffset:
# NORMAL-NEXT:         InitFlags:       0
#      NORMAL:           Value:           65536
# NORMAL-NEXT:         Content:         '1100000021000000'
# NORMAL-NEXT:       - SectionOffset:
# NORMAL-NEXT:         InitFlags:       1
# NORMAL-NEXT:         Content:         '1200000022000000'
#  NORMAL-NOT:         InitFlags:

# NORMAL-DIS-LABEL: <__wasm_init_memory>:
#       NORMAL-DIS:   memory.init 1, 0
# NORMAL-DIS-LABEL: <_start>:

## .data of lib.a is at 65536, its .bss at 65540, .tdata of both files at 65544,
## .data of main.o at 66560 and its .bss at 67584.
#      STABLE:   - Type:            GLOBAL
#      STABLE:           Value:           65544
#      STABLE:   - Type:            DATA{{$}}
# STABLE-NEXT:     Segments:
# STABLE-NEXT:       - SectionOffset:
# STABLE-NEXT:         InitFlags:       0
#      STABLE:           Value:           65536
# STABLE-NEXT:         Content:         '21000000'
# STABLE-NEXT:       - SectionOffset:
# STABLE-NEXT:         InitFlags:       1
# STABLE-NEXT:         Content:         '2200000012000000'
# STABLE-NEXT:       - SectionOffset:
# STABLE-NEXT:         InitFlags:       0
#      STABLE:           Value:           66560
# STABLE-NEXT:         Content:         '11000000'
#  STABLE-NOT:         InitFlags:

## The .bss segments are not in the file, so .tdata has index 1.
#  INIT-LABEL: <__wasm_init_tls>:
#        INIT:   memory.init 1, 0
#  INIT-LABEL: <__wasm_init_memory>:
#  INIT-EMPTY:
#   INIT-NEXT:   i32.const 65544
#   INIT-NEXT:   i32.const 65544
#   INIT-NEXT:   call 0
#   INIT-NEXT:   i32.const 0
#   INIT-NEXT:   i32.const 8
#   INIT-NEXT:   memory.init 1, 0
#   INIT-NEXT:   end

#   DIS-LABEL: <_start>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 66560
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 67584
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 4
#    DIS-NEXT:   drop
#   DIS-LABEL: <lib_func>:
#   DIS-EMPTY:
#    DIS-NEXT:   i32.const 65536
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 65540
#    DIS-NEXT:   drop
#    DIS-NEXT:   i32.const 0
#    DIS-NEXT:   drop

#  FILL-LABEL: <__wasm_init_memory>:
#  FILL-EMPTY:
#   FILL-NEXT:   i32.const 65540
#   FILL-NEXT:   i32.const 0
#   FILL-NEXT:   i32.const 4
#   FILL-NEXT:   memory.fill 0
#   FILL-NEXT:   i32.const 65544
#   FILL-NEXT:   i32.const 65544
#   FILL-NEXT:   call 0
#   FILL-NEXT:   i32.const 0
#   FILL-NEXT:   i32.const 8
#   FILL-NEXT:   memory.init 1, 0
#   FILL-NEXT:   i32.const 67584
#   FILL-NEXT:   i32.const 0
#   FILL-NEXT:   i32.const 4
#   FILL-NEXT:   memory.fill 0
#   FILL-NEXT:   end

#--- main.s
.functype lib_func () -> ()

.globl _start
_start:
  .functype _start () -> ()
  i32.const main_data
  drop
  i32.const main_zero
  drop
  i32.const main_tls@TLSREL
  drop
  call lib_func
  end_function

.section .data.main_data,"",@
.p2align 2
main_data:
  .int32 0x11
  .size main_data, 4

.section .bss.main_zero,"",@
.p2align 2
main_zero:
  .int32 0
  .size main_zero, 4

.section .tdata.main_tls,"T",@
.p2align 2
main_tls:
  .int32 0x12
  .size main_tls, 4

.section .custom_section.target_features,"",@
  .int8 2
  .int8 43
  .int8 7
  .ascii "atomics"
  .int8 43
  .int8 11
  .ascii "bulk-memory"

#--- lib.s
.globl lib_func
lib_func:
  .functype lib_func () -> ()
  i32.const lib_data
  drop
  i32.const lib_zero
  drop
  i32.const lib_tls@TLSREL
  drop
  end_function

.section .data.lib_data,"",@
.p2align 2
lib_data:
  .int32 0x21
  .size lib_data, 4

.section .bss.lib_zero,"",@
.p2align 2
lib_zero:
  .int32 0
  .size lib_zero, 4

.section .tdata.lib_tls,"T",@
.p2align 2
lib_tls:
  .int32 0x22
  .size lib_tls, 4

.section .custom_section.target_features,"",@
  .int8 2
  .int8 43
  .int8 7
  .ascii "atomics"
  .int8 43
  .int8 11
  .ascii "bulk-memory"

#--- context.s
.functype ext () -> ()
.import_module ext, other
.import_name ext, ext
.functype __wasm_get_tls_base () -> (i32)
.import_module __wasm_get_tls_base, env
.import_name __wasm_get_tls_base, __wasm_get_tls_base
.functype __wasm_set_tls_base (i32) -> ()
.import_module __wasm_set_tls_base, env
.import_name __wasm_set_tls_base, __wasm_set_tls_base
.functype __wasm_get_stack_pointer () -> (i32)
.import_module __wasm_get_stack_pointer, env
.import_name __wasm_get_stack_pointer, __wasm_get_stack_pointer
.functype __wasm_set_stack_pointer (i32) -> ()
.import_module __wasm_set_stack_pointer, env
.import_name __wasm_set_stack_pointer, __wasm_set_stack_pointer

.section .text.use_context,"",@
.globl use_context
.export_name use_context, use_context
use_context:
  .functype use_context () -> ()
  call ext
  call __wasm_get_stack_pointer
  call __wasm_set_stack_pointer
  call __wasm_get_tls_base
  call __wasm_set_tls_base
  end_function

.section .custom_section.target_features,"",@
  .int8 2
  .int8 43
  .int8 7
  .ascii "atomics"
  .int8 43
  .int8 11
  .ascii "bulk-memory"
