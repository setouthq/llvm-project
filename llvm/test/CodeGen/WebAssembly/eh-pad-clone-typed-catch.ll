; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=LEGACY
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=LEGACY
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=EXN
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O2 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=EXN

; A typed catch (catch (int)) whose EH pad is cloned by
; FixIrreducibleControlFlow, as the only entry of a loop and as an entry of an
; irreducible loop. A typed catch's EH scope has a block that rethrows the
; exception when the type does not match (llvm.wasm.rethrow). LateEHPrepare
; gives that RETHROW the EH pad it finds through the block's predecessors.
; With only the EH pad cloned, the rethrow block was shared by the original and
; the clone, LateEHPrepare found two EH pads there, and llc crashed. The clone
; now takes the whole EH scope along, so each rethrow block has one EH pad,
; its own.
;
; The ASM runs check that the whole pipeline compiles, in both encodings at -O0
; and -O2. The LEGACY runs check that each rethrow block's only predecessor is
; the EH pad it rethrows for. The EXN runs check that both EH pads catch with
; catch_ref, so each throw_ref rethrows the exception its own EH pad caught.

target triple = "wasm32-unknown-unknown"

@_ZTIi = external dso_local constant ptr

declare void @foo()
declare void @bar()
declare ptr @__cxa_begin_catch(ptr)
declare void @__cxa_end_catch()
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)
declare i32 @llvm.wasm.get.ehselector(token)
declare void @llvm.wasm.rethrow()
declare i32 @llvm.eh.typeid.for(ptr)

; The typed catchpad %catch.start heads the loop {%catch.start, %catch,
; %retry}: its catchret goes to %retry, which unwinds back into it.
; ASM-LABEL: loophdr_typed:
; ASM-NOT: Invalid depth
; ASM: end_function

; LEGACY-LABEL: # Machine code for function loophdr_typed:
; LEGACY: bb.{{[0-9]+}}.rethrow:
; LEGACY-NEXT: ; predecessors: %bb.[[A:[0-9]+]]{{$}}
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[A]]{{,|$}}
; LEGACY: bb.{{[0-9]+}}.rethrow:
; LEGACY-NEXT: ; predecessors: %bb.[[B:[0-9]+]]{{$}}
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[B]]{{,|$}}
; LEGACY: # End machine code for function loophdr_typed.

; EXN-LABEL: # Machine code for function loophdr_typed:
; EXN-COUNT-2: = CATCH_REF &__cpp_exception
; EXN-NOT: CATCH_REF
; EXN: # End machine code for function loophdr_typed.
define void @loophdr_typed() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr @_ZTIi]
  %exn = call ptr @llvm.wasm.get.exception(token %cp)
  %sel = call i32 @llvm.wasm.get.ehselector(token %cp)
  %tid = call i32 @llvm.eh.typeid.for(ptr @_ZTIi)
  %matches = icmp eq i32 %sel, %tid
  br i1 %matches, label %catch, label %rethrow

catch:
  %b = call ptr @__cxa_begin_catch(ptr %exn) [ "funclet"(token %cp) ]
  call void @__cxa_end_catch() [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

rethrow:
  call void @llvm.wasm.rethrow() [ "funclet"(token %cp) ]
  unreachable

retry:
  invoke void @bar() to label %exit unwind label %catch.dispatch

exit:
  ret void
}

; The irreducible loop {%loop, %catch.start, %catch} is entered at %loop
; (normal edge from %entry) and at the typed catchpad %catch.start (unwind edge
; from %entry).
; ASM-LABEL: irr_typed:
; ASM-NOT: Invalid depth
; ASM: end_function

; LEGACY-LABEL: # Machine code for function irr_typed:
; LEGACY: bb.{{[0-9]+}}.rethrow:
; LEGACY-NEXT: ; predecessors: %bb.[[A:[0-9]+]]{{$}}
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[A]]{{,|$}}
; LEGACY: bb.{{[0-9]+}}.rethrow:
; LEGACY-NEXT: ; predecessors: %bb.[[B:[0-9]+]]{{$}}
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[B]]{{,|$}}
; LEGACY: # End machine code for function irr_typed.

; EXN-LABEL: # Machine code for function irr_typed:
; EXN-COUNT-2: = CATCH_REF &__cpp_exception
; EXN-NOT: CATCH_REF
; EXN: # End machine code for function irr_typed.
define void @irr_typed() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %loop unwind label %catch.dispatch

loop:
  invoke void @foo() to label %loop unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr @_ZTIi]
  %exn = call ptr @llvm.wasm.get.exception(token %cp)
  %sel = call i32 @llvm.wasm.get.ehselector(token %cp)
  %tid = call i32 @llvm.eh.typeid.for(ptr @_ZTIi)
  %matches = icmp eq i32 %sel, %tid
  br i1 %matches, label %catch, label %rethrow

catch:
  %b = call ptr @__cxa_begin_catch(ptr %exn) [ "funclet"(token %cp) ]
  call void @__cxa_end_catch() [ "funclet"(token %cp) ]
  catchret from %cp to label %loop

rethrow:
  call void @llvm.wasm.rethrow() [ "funclet"(token %cp) ]
  unreachable
}
