; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=ON

; Retry loops entered at an EH pad, where a block of the loop that unwinds into
; the EH pad is an EH pad itself (a cleanup), where several blocks unwind into
; it, or where the loop has two EH pad entries. FixIrreducibleControlFlow makes
; one clone of an EH pad for all the blocks of the loop that unwind into it.
; The ON run counts the EH pads after the pass, and the ASM runs check that the
; whole pipeline compiles.

target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)

; The irreducible loop {%retry, %ehcleanup, %catch.start} is entered at %retry
; (normal edge from %entry) and at %ehcleanup (unwind edge from %entry). The
; cleanup is cloned first. The catchpad is then entered from the original
; cleanup, and its in-loop predecessor is the cloned one.
; ASM-LABEL: retry_cleanup_irr:
; ASM-NOT: Invalid depth
; ASM: end_function

; ON-LABEL: # Machine code for function retry_cleanup_irr:
; ON-COUNT-4: (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_cleanup_irr.
define void @retry_cleanup_irr() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %retry unwind label %ehcleanup

ehcleanup:
  %c = cleanuppad within none []
  call void @mark(i32 67) [ "funclet"(token %c) ]
  cleanupret from %c unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %ehcleanup

exit:
  ret void
}

; Both EH pads are entries of the loop {%catch.start, %retry, %ehcleanup}, and
; the cleanup unwinds into the catchpad, which comes first in block order. The
; cleanup has to be cloned first. With the catchpad cloned first, the original
; cleanup, by then outside the loop, would unwind into the catchpad's clone.
; ASM-LABEL: retry_two_pad_entries:
; ASM-NOT: Invalid depth
; ASM: end_function

; ON-LABEL: # Machine code for function retry_two_pad_entries:
; ON-COUNT-4: (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_two_pad_entries.
define void @retry_two_pad_entries() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %cont unwind label %catch.dispatch

cont:
  invoke void @foo() to label %exit unwind label %ehcleanup

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %ehcleanup

ehcleanup:
  %c = cleanuppad within none []
  call void @mark(i32 67) [ "funclet"(token %c) ]
  cleanupret from %c unwind label %catch.dispatch

exit:
  ret void
}

; A cleanup inside the loop: %retry unwinds into it and it unwinds into the
; catchpad that heads the loop, as %retry2 does directly. The two share one
; clone of the catchpad, and the cleanup is not cloned.
; ASM-LABEL: retry_drop_scope:
; ASM-NOT: Invalid depth
; ASM: end_function

; ON-LABEL: # Machine code for function retry_drop_scope:
; ON-COUNT-3: (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_drop_scope.
define void @retry_drop_scope() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %retry2 unwind label %ehcleanup

retry2:
  invoke void @bar() to label %exit unwind label %catch.dispatch

ehcleanup:
  %c = cleanuppad within none []
  call void @mark(i32 67) [ "funclet"(token %c) ]
  cleanupret from %c unwind label %catch.dispatch

exit:
  ret void
}

; %retry and %retry2 both unwind to the inner catchpad %inner, whose next unwind
; destination is the catchpad that heads the loop. The two share one clone of
; the outer catchpad, so %inner keeps a single next unwind destination.
; ASM-LABEL: retry_two_calls:
; ASM-NOT: Invalid depth
; ASM: end_function

; ON-LABEL: # Machine code for function retry_two_calls:
; ON-COUNT-3: (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_two_calls.
define void @retry_two_calls() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %retry2 unwind label %inner.dispatch

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %catch.dispatch

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  call void @mark(i32 88) [ "funclet"(token %ip) ]
  catchret from %ip to label %exit

retry2:
  invoke void @bar() to label %exit unwind label %inner.dispatch

exit:
  ret void
}
