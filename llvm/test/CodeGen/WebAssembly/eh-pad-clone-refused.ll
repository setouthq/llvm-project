; RUN: rm -rf %t && split-file %s %t
; RUN: not llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_nested
; RUN: not llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_nested
; RUN: not llc < %t/nested-irr.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=irr_nested
; RUN: not llc < %t/nested-irr.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=irr_nested
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O2 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_child_catchret
; RUN: not llc < %t/inner-reached.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_shared_inner_reached
; RUN: not llc < %t/inner-reached.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_shared_inner_reached
; RUN: not llc < %t/inner-reached-hidden.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_shared_inner_reached_hidden
; RUN: not llc < %t/inner-reached-hidden.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERR -DFUNC=loophdr_shared_inner_reached_hidden
; RUN: llc < %t/nested.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -wasm-ehpad-clone=false -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=NESTED
; RUN: llc < %t/child-catchret.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -wasm-ehpad-clone=false -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=CHILD
; RUN: llc < %t/not-reached.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNREACHED
; RUN: llc < %t/not-reached-inner.ll -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=INNER

; Loops entered at an EH pad whose EH scope cannot be cloned on its own, because
; a child catchpad returns into it. CFGStackify cannot express such a loop, so
; FixIrreducibleControlFlow reports an error, whether the EH pad is the only
; entry of the loop or one of several. With the clone switched off, the pass
; leaves the EH pad as it is. Those runs stop before CFGStackify.
;
; It is the same error when the EH pad could be cloned, but an inner EH pad that
; has to be cloned first cannot.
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

;--- inner-reached.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)

; The catchpad that heads the loop can be cloned. %inner is listed before it, is
; shared by %entry and %retry, and cannot be cloned, since %z returns into it.
; %entry's exceptions reach %inner, and one without the C++ tag has to go on to
; the catchpad. %retry's do not: it lists the catch_all %any first.
define void @loophdr_shared_inner_reached() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %inner.dispatch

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

;--- inner-reached-hidden.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)

; The same without %retry2, so that no exception from inside the loop reaches the
; catchpad. The loop cannot be left as it is, because of %entry's exceptions:
; they went to the caller past the catchpad, with no error.
define void @loophdr_shared_inner_reached_hidden() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %inner.dispatch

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
  invoke void @bar() to label %exit unwind label %any.dispatch

exit:
  ret void
}

;--- not-reached-inner.ll
target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)

; Not an error, and nothing is cloned. %y, which cannot be cloned, heads the
; loop only through an unwind edge that no exception takes, as in
; loophdr_not_reached. %entry and %retry share the inner EH pad %x, and both
; list the catch_all %any before it. No exception reaches %x, so it is not
; cloned either.
; INNER-LABEL: # Machine code for function loophdr_not_reached_inner:
; INNER: .x (landing-pad
; INNER-NOT: {{[.](x|y)}} (landing-pad
; INNER: .y (landing-pad
; INNER-NOT: {{[.](x|y)}} (landing-pad
; INNER: # End machine code for function loophdr_not_reached_inner.
define void @loophdr_not_reached_inner() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %entry2 unwind label %any.dispatch

entry2:
  invoke void @foo() to label %exit unwind label %y.dispatch

any.dispatch:
  %as = catchswitch within none [label %any] unwind label %x.dispatch

any:
  %ap = catchpad within %as [ptr null]
  call void @mark(i32 87) [ "funclet"(token %ap) ]
  catchret from %ap to label %exit

x.dispatch:
  %xs = catchswitch within none [label %x] unwind label %y.dispatch

x:
  %xp = catchpad within %xs [ptr null]
  %xe = call ptr @llvm.wasm.get.exception(token %xp)
  call void @mark(i32 88) [ "funclet"(token %xp) ]
  catchret from %xp to label %exit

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
  invoke void @bar() to label %exit unwind label %any.dispatch

exit:
  ret void
}
