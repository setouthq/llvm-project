; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O0 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -verify-machineinstrs -O2 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 | FileCheck %s
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 | FileCheck %s

; An irreducible loop with an EH pad among its entries: control enters the
; loop {%loop, %catch.start} at %loop (normal edge from %entry) and at
; %catch.start (unwind edge from %entry). Routing the unwind edge through the
; dispatch block made an explicit branch to an EH pad ("Explicit branch to an
; EH pad!" with assertions; a br_table whose label types differ without). The
; EH pad is cloned for its in-loop predecessor instead.

target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)
declare ptr @llvm.wasm.get.exception(token)

; A catch_all handler.
; CHECK-LABEL: irr_catch_all:
; CHECK-NOT: Invalid depth
define void @irr_catch_all() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo()
          to label %loop unwind label %catch.dispatch

loop:
  invoke void @foo()
          to label %loop unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  catchret from %cp to label %loop
}

; The handler reads the exception (catch __cpp_exception), as Rust's
; catch_unwind lowers.
; CHECK-LABEL: irr_catch_cpp:
; CHECK-NOT: Invalid depth
define void @irr_catch_cpp() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo()
          to label %loop unwind label %catch.dispatch

loop:
  invoke void @foo()
          to label %loop unwind label %catch.dispatch

catch.dispatch:
  %cs = catchswitch within none [label %catch.start] unwind to caller

catch.start:
  %cp = catchpad within %cs [ptr null]
  %e = call ptr @llvm.wasm.get.exception(token %cp)
  call void @mark(i32 67) [ "funclet"(token %cp) ]
  catchret from %cp to label %loop
}
