; RUN: rm -rf %t && split-file %s %t
; RUN: not llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_nested
; RUN: not llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_nested
; RUN: not llc < %t/nested-irr.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=irr_nested
; RUN: not llc < %t/nested-irr.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=irr_nested
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O2 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -wasm-ehpad-clone=false -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=NESTED
; RUN: llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -wasm-ehpad-clone=false -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=CHILD
; RUN: llc < %t/not-reached.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNREACHED

; Loops entered at an EH pad whose EH scope cannot be cloned on its own, because
; a child catchpad returns into it. CFGStackify cannot express such a loop, so
; FixIrreducibleControlFlow reports an error, whether the EH pad is the only
; entry of the loop or one of several. With the clone switched off, the pass
; leaves the EH pad as it is. Those runs stop before CFGStackify.
;
; The error ends the llc run, so each function is in a file of its own.

; ERR: LLVM ERROR: in function [[FUNC]]: a loop entered at an EH pad whose EH scope cannot be cloned on its own is not supported

;--- nested.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)

; The catchpad %y heads the loop {%y, %y.cont, %retry, %z}, and its child
; catchpad %z returns into %y's EH scope (%y.cont). That scope is entered from
; outside it, so it cannot be cloned on its own.
; NESTED-LABEL: # Machine code for function loophdr_nested:
; NESTED: .y (landing-pad
; NESTED-NOT: .y (landing-pad
; NESTED: # End machine code for function loophdr_nested.
define void @loophdr_nested() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind to caller

y:
  %yp = catchpad within %ys [ptr null]
  invoke void @bar() [ "funclet"(token %yp) ]
          to label %y.cont unwind label %z.dispatch

z.dispatch:
  %zs = catchswitch within %yp [label %z] unwind to caller

z:
  %zp = catchpad within %zs [ptr null]
  catchret from %zp to label %y.cont

y.cont:
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %y.dispatch

exit:
  ret void
}

;--- nested-irr.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)

; The same with a second entry: %entry goes to %retry too.
define void @irr_nested() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %retry unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind to caller

y:
  %yp = catchpad within %ys [ptr null]
  invoke void @bar() [ "funclet"(token %yp) ]
          to label %y.cont unwind label %z.dispatch

z.dispatch:
  %zs = catchswitch within %yp [label %z] unwind to caller

z:
  %zp = catchpad within %zs [ptr null]
  catchret from %zp to label %y.cont

y.cont:
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %y.dispatch

exit:
  ret void
}

;--- child-catchret.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)

; The cleanup's invoke unwinds to a child catchpad %z, and %z's catchret
; returns to %cleanup.ret, which no normal edge from the cleanup reaches. The
; catchret names the cleanup's EH pad as the scope it returns to, so the scope
; cannot be cloned on its own (a clone would leave %cleanup.ret, and its
; cleanupret of the original EH pad, shared).
; CHILD-LABEL: # Machine code for function loophdr_child_catchret:
; CHILD: .ehcleanup (landing-pad
; CHILD-NOT: .ehcleanup (landing-pad
; CHILD: # End machine code for function loophdr_child_catchret.
define void @loophdr_child_catchret() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %ehcleanup

ehcleanup:
  %c = cleanuppad within none []
  invoke void @foo() [ "funclet"(token %c) ]
          to label %cleanup.unreach unwind label %z.dispatch

cleanup.unreach:
  unreachable

z.dispatch:
  %zs = catchswitch within %c [label %z] unwind label %catch.dispatch

z:
  %zp = catchpad within %zs [ptr null]
  catchret from %zp to label %cleanup.ret

cleanup.ret:
  call void @mark(i32 68) [ "funclet"(token %c) ]
  cleanupret from %c unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  catchret from %cp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %ehcleanup

exit:
  ret void
}

;--- not-reached.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)

; Not an error. %y heads the loop only through an unwind edge that no exception
; takes: %retry lists %x before %y, and %x does not read the exception, so it
; is a catch_all. The loop is left as it is.
; UNREACHED-LABEL: # Machine code for function loophdr_not_reached:
; UNREACHED: .y (landing-pad
; UNREACHED-NOT: .y (landing-pad
; UNREACHED: # End machine code for function loophdr_not_reached.
define void @loophdr_not_reached() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind to caller

y:
  %yp = catchpad within %ys [ptr null]
  invoke void @bar() [ "funclet"(token %yp) ]
          to label %y.cont unwind label %z.dispatch

z.dispatch:
  %zs = catchswitch within %yp [label %z] unwind to caller

z:
  %zp = catchpad within %zs [ptr null]
  catchret from %zp to label %y.cont

y.cont:
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %x.dispatch

x.dispatch:
  %xs = catchswitch within none [label %x] unwind label %y.dispatch

x:
  %xp = catchpad within %xs [ptr null]
  catchret from %xp to label %exit

exit:
  ret void
}
