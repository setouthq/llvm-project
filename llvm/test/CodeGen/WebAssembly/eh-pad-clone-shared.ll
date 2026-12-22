; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | FileCheck %s --check-prefix=ASM
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | llvm-mc -triple=wasm32-unknown-unknown -mattr=+exception-handling -o /dev/null
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | llvm-mc -triple=wasm32-unknown-unknown -mattr=+exception-handling -o /dev/null
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=ON

; Retry loops entered at an EH pad, where a block of the loop that unwinds into
; the EH pad is an EH pad itself (a cleanup), where several blocks unwind into
; it, where the loop has two EH pad entries, or where an inner EH pad is shared
; with code outside the loop, also behind a catch_all, or cannot be cloned but
; is reached by no exception. FixIrreducibleControlFlow makes one clone of an EH
; pad for all the blocks of the loop that unwind into it.
;
; The ON run follows the unwind edges after the pass: which copy of each EH pad
; a block names. In a successor list the normal destination comes first, then
; the EH pads, the innermost first. The ASM runs check that the whole pipeline
; compiles and that the printer finds no try, catch or delegate out of place.
; The llvm-mc runs check the legacy output's block nesting, operand types and
; branch depths. Nothing here checks the depth of a rethrow.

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
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_cleanup_irr:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[C:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[C2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C2]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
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
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_two_pad_entries:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.{{[0-9]+}}.cont:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[C:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[C2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C2]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[C]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y]]{{(\(.*)?$}}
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
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_drop_scope:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[C:[0-9]+]]{{(\(.*)?$}}
; ON: bb.{{[0-9]+}}.retry2:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y2]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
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
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_two_calls:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[X]].inner (landing-pad
; ON: bb.{{[0-9]+}}.retry2:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X]]{{[^,]*}}, %bb.[[Y2]]{{(\(.*)?$}}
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

; %inner, whose catch reads the exception, is shared by %retry in the loop and
; by %entry outside it, and its next unwind destination is the cleanup that
; heads the loop. An exception without the C++ tag has to run the cleanup from
; both. %inner is cloned first, so that each copy has one next unwind
; destination. With only the cleanup cloned, %inner had two, and such an
; exception went to the caller past the cleanup, with no error.
; ASM-LABEL: retry_shared_inner:
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_shared_inner:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[C:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X2:[0-9]+]]{{[^,]*}}, %bb.[[C2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C2]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[X2]].inner (landing-pad
; ON: bb.{{[0-9]+}}.retry2:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[D:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[D]].ehcleanup2 (landing-pad
; ON: successors: %bb.[[C2]]{{(\(.*)?$}}
; ON: bb.[[X]].inner (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_shared_inner.
define void @retry_shared_inner() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %inner.dispatch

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
  invoke void @bar() to label %retry2 unwind label %inner.dispatch

retry2:
  invoke void @bar() to label %exit unwind label %ehcleanup2

ehcleanup2:
  %c2 = cleanuppad within none []
  call void @mark(i32 68) [ "funclet"(token %c2) ]
  cleanupret from %c2 unwind label %ehcleanup

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %ehcleanup

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  call void @mark(i32 88) [ "funclet"(token %ip) ]
  catchret from %ip to label %exit

exit:
  ret void
}

; %inner is shared by %entry and %retry as above, but %retry lists a catch_all
; (%any, a catch that does not read the exception) before it. No exception from
; %retry gets to %inner. One from %entry does, and it has to go on to the
; catchpad when it has no C++ tag, so %inner is cloned first here too. %any is
; not cloned: it takes every exception.
; ASM-LABEL: retry_shared_inner_behind_catch_all:
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_shared_inner_behind_catch_all:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[X]].inner (landing-pad
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A:[0-9]+]]{{[^,]*}}, %bb.[[X2:[0-9]+]]{{[^,]*}}, %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[X2]].inner (landing-pad
; ON: bb.[[A]].any (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_shared_inner_behind_catch_all.
define void @retry_shared_inner_behind_catch_all() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %retry unwind label %inner.dispatch

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %catch.dispatch

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  call void @mark(i32 88) [ "funclet"(token %ip) ]
  catchret from %ip to label %exit

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %any.dispatch

any.dispatch:
  %as = catchswitch within none [label %any] unwind label %inner.dispatch

any:
  %ap = catchpad within %as [ptr null]
  call void @mark(i32 87) [ "funclet"(token %ap) ]
  catchret from %ap to label %retry

exit:
  ret void
}

; The same with a loop whose only entry is an EH pad, a cleanup. %retry's edge to
; the cleanup closes the loop, although no exception takes it.
; ASM-LABEL: loophdr_shared_inner_behind_catch_all:
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function loophdr_shared_inner_behind_catch_all:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[C:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[X]].inner (landing-pad
; ON: bb.[[C]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A:[0-9]+]]{{[^,]*}}, %bb.[[X2:[0-9]+]]{{[^,]*}}, %bb.[[C2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[C2]].ehcleanup (landing-pad
; ON: successors: %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[X2]].inner (landing-pad
; ON: bb.[[A]].any (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function loophdr_shared_inner_behind_catch_all.
define void @loophdr_shared_inner_behind_catch_all() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %inner.dispatch

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %ehcleanup

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  call void @mark(i32 88) [ "funclet"(token %ip) ]
  catchret from %ip to label %exit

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
  invoke void @bar() to label %exit unwind label %any.dispatch

any.dispatch:
  %as = catchswitch within none [label %any] unwind label %inner.dispatch

any:
  %ap = catchpad within %as [ptr null]
  call void @mark(i32 87) [ "funclet"(token %ap) ]
  catchret from %ap to label %exit

exit:
  ret void
}

; %inner cannot be cloned: its child catchpad %z returns into its EH scope. %z's
; catchswitch unwinds to the caller, which the IR verifier allows, so %inner is
; not in the loop. Both blocks that list %inner list the catch_all %any first,
; so no exception reaches %inner and its next unwind destination does not
; matter. It stays as it is, and the catchpad that heads the loop is cloned.
; This is not an error.
; ASM-LABEL: loophdr_shared_inner_not_reached:
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function loophdr_shared_inner_not_reached:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A:[0-9]+]]{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[A]].any (landing-pad
; ON: bb.[[X]].inner (landing-pad
; ON: bb.{{[0-9]+}}.z (landing-pad
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A]]{{[^,]*}}, %bb.[[X]]{{[^,]*}}, %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry2:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[Y2]]{{(\(.*)?$}}
; ON-NOT: (landing-pad
; ON: # End machine code for function loophdr_shared_inner_not_reached.
define void @loophdr_shared_inner_not_reached() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %any.dispatch

any.dispatch:
  %as = catchswitch within none [label %any] unwind label %inner.dispatch

any:
  %ap = catchpad within %as [ptr null]
  call void @mark(i32 87) [ "funclet"(token %ap) ]
  catchret from %ap to label %exit

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %catch.dispatch

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  invoke void @bar() [ "funclet"(token %ip) ]
          to label %inner.cont unwind label %z.dispatch

z.dispatch:
  %zs = catchswitch within %ip [label %z] unwind to caller

z:
  %zp = catchpad within %zs [ptr null]
  %ze = call ptr @llvm.wasm.get.exception(token %zp)
  catchret from %zp to label %inner.cont

inner.cont:
  catchret from %ip to label %exit

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %retry2 unwind label %any.dispatch

retry2:
  invoke void @bar() to label %exit unwind label %catch.dispatch

exit:
  ret void
}

; Two shared inner EH pads in an irreducible loop. %inner is as above: it cannot
; be cloned, and no exception reaches it. The next one, %mid, is reached from
; %entry2, which does not list %inner, and an exception without the C++ tag has
; to go on to the catchpad from there. So %inner is passed over, but %mid is
; still cloned before the catchpad.
; ASM-LABEL: retry_two_shared_inner:
; ASM-NOT: {{Invalid depth|mismatch|cannot target a loop}}
; ASM: end_function

; ON-LABEL: # Machine code for function retry_two_shared_inner:
; ON: bb.{{[0-9]+}}.entry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A:[0-9]+]]{{[^,]*}}, %bb.[[X:[0-9]+]]{{[^,]*}}, %bb.[[M:[0-9]+]]{{[^,]*}}, %bb.[[Y:[0-9]+]]{{(\(.*)?$}}
; ON: bb.{{[0-9]+}}.entry2:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[M]]{{[^,]*}}, %bb.[[Y]]{{(\(.*)?$}}
; ON: bb.[[A]].any (landing-pad
; ON: bb.[[X]].inner (landing-pad
; ON: bb.{{[0-9]+}}.z (landing-pad
; ON: bb.[[M]].mid (landing-pad
; ON: bb.[[Y]].catch.start (landing-pad
; ON: bb.{{[0-9]+}}.retry:
; ON: successors: %bb.{{[0-9]+}}{{[^,]*}}, %bb.[[A]]{{[^,]*}}, %bb.[[X]]{{[^,]*}}, %bb.[[M2:[0-9]+]]{{[^,]*}}, %bb.[[Y2:[0-9]+]]{{(\(.*)?$}}
; ON: bb.[[Y2]].catch.start (landing-pad
; ON: bb.[[M2]].mid (landing-pad
; ON-NOT: (landing-pad
; ON: # End machine code for function retry_two_shared_inner.
define void @retry_two_shared_inner() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %entry2 unwind label %any.dispatch

entry2:
  invoke void @foo() to label %retry unwind label %mid.dispatch

any.dispatch:
  %as = catchswitch within none [label %any] unwind label %inner.dispatch

any:
  %ap = catchpad within %as [ptr null]
  call void @mark(i32 87) [ "funclet"(token %ap) ]
  catchret from %ap to label %exit

inner.dispatch:
  %is = catchswitch within none [label %inner] unwind label %mid.dispatch

inner:
  %ip = catchpad within %is [ptr null]
  %ie = call ptr @llvm.wasm.get.exception(token %ip)
  invoke void @bar() [ "funclet"(token %ip) ]
          to label %inner.cont unwind label %z.dispatch

z.dispatch:
  %zs = catchswitch within %ip [label %z] unwind to caller

z:
  %zp = catchpad within %zs [ptr null]
  %ze = call ptr @llvm.wasm.get.exception(token %zp)
  catchret from %zp to label %inner.cont

inner.cont:
  catchret from %ip to label %exit

mid.dispatch:
  %ms = catchswitch within none [label %mid] unwind label %catch.dispatch

mid:
  %mp = catchpad within %ms [ptr null]
  %me = call ptr @llvm.wasm.get.exception(token %mp)
  call void @mark(i32 88) [ "funclet"(token %mp) ]
  catchret from %mp to label %exit

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 89) [ "funclet"(token %cp) ]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %any.dispatch

exit:
  ret void
}
