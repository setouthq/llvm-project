; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O0 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O2 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | FileCheck %s

; A reducible loop whose only entry is an EH pad: the block after the pad's
; catchret unwinds back into it. The edge into the pad from inside the loop is
; a backedge, and CFGStackify opens the pad's try_table (legacy: try) before the
; pad, so a call after the pad cannot be inside it: the mismatch fix then
; branches to a trampoline that is not in scope ("Branch destination should be
; in scope" with assertions; an out-of-range depth or a type error without).
; FixIrreducibleControlFlow gives each such backedge a clone of the pad, so the
; loop is entered at a normal block.

target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @baz()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)
declare i32 @work()

; The catchpad %y heads the loop {%y, %retry}; %retry unwinds to it.
; CHECK-LABEL: loophdr_direct:
; CHECK-NOT: Invalid depth
define void @loophdr_direct() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind to caller

y:
  %yp = catchpad within %ys [ptr null]
  %ye = call ptr @llvm.wasm.get.exception(token %yp)
  call void @mark(i32 89) [ "funclet"(token %yp) ]
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %y.dispatch

exit:
  ret void
}

; %y is also the next unwind destination of the catchpad %x, which %retry, in
; %y's loop, unwinds to: no block order puts %x before %y.
; CHECK-LABEL: loophdr:
; CHECK-NOT: Invalid depth
define void @loophdr() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind to caller

y:
  %yp = catchpad within %ys [ptr null]
  %ye = call ptr @llvm.wasm.get.exception(token %yp)
  call void @mark(i32 89) [ "funclet"(token %yp) ]
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %x.dispatch

x.dispatch:
  %xs = catchswitch within none [label %x] unwind label %y.dispatch

x:
  %xp = catchpad within %xs [ptr null]
  %xe = call ptr @llvm.wasm.get.exception(token %xp)
  call void @mark(i32 88) [ "funclet"(token %xp) ]
  catchret from %xp to label %exit

exit:
  ret void
}

; The same with an enclosing cleanup.
; CHECK-LABEL: loophdr_outer:
; CHECK-NOT: Invalid depth
define void @loophdr_outer() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %y.dispatch

y.dispatch:
  %ys = catchswitch within none [label %y] unwind label %cleanup.outer

y:
  %yp = catchpad within %ys [ptr null]
  %ye = call ptr @llvm.wasm.get.exception(token %yp)
  call void @mark(i32 89) [ "funclet"(token %yp) ]
  catchret from %yp to label %retry

retry:
  invoke void @bar() to label %exit unwind label %x.dispatch

x.dispatch:
  %xs = catchswitch within none [label %x] unwind label %y.dispatch

x:
  %xp = catchpad within %xs [ptr null]
  %xe = call ptr @llvm.wasm.get.exception(token %xp)
  call void @mark(i32 88) [ "funclet"(token %xp) ]
  catchret from %xp to label %exit

exit:
  invoke void @baz() to label %ret unwind label %cleanup.outer

ret:
  ret void

cleanup.outer:
  %clo = cleanuppad within none []
  call void @mark(i32 65) [ "funclet"(token %clo) ]
  cleanupret from %clo unwind to caller
}

; A retry loop entered at a normal block is not changed.
; CHECK-LABEL: retry_normal:
; CHECK-NOT: Invalid depth
define i32 @retry_normal() personality ptr @__gxx_wasm_personality_v0 {
entry:
  br label %head

head:
  %v = invoke i32 @work() to label %ok unwind label %dispatch

dispatch:
  %cs = catchswitch within none [label %catch] unwind to caller

catch:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 69) [ "funclet"(token %cp) ]
  catchret from %cp to label %head

ok:
  ret i32 %v
}
