; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O0 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=LEGACY
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=true -O2 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=LEGACY
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=EXN
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O2 -print-after=wasm-late-eh-prepare -stop-after=wasm-late-eh-prepare -o /dev/null 2>&1 | FileCheck %s --check-prefix=EXN
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=ON
; RUN: llc < %s -mtriple=wasm32-unknown-unknown -wasm-enable-eh -exception-model=wasm -mattr=+exception-handling -wasm-use-legacy-eh=false -O0 -wasm-ehpad-clone=false -print-after=wasm-fix-irreducible-control-flow -stop-after=wasm-fix-irreducible-control-flow -o /dev/null 2>&1 | FileCheck %s --check-prefix=OFF

; A cleanuppad that heads a loop: its cleanupret unwinds to a catchpad, the
; catchpad's catchret goes to %retry, and %retry unwinds back into the
; cleanuppad. FixIrreducibleControlFlow gives %retry a clone of the cleanup's
; EH scope. The clone's cleanupret must rethrow the exception the clone caught,
; not the original's: LateEHPrepare turns each cleanupret into a RETHROW of the
; EH pad it names (legacy), and with exnref into a THROW_REF of that EH pad's
; CATCH_ALL_REF, so each cleanup copy needs its own CATCH_ALL_REF.
;
; Checks are on the MIR after LateEHPrepare, where each rethrow's EH pad is
; settled. The catchpad that %retry's loop is left with has the cloned cleanup
; as an in-loop predecessor, a shape the clone rule leaves alone.

target triple = "wasm32-unknown-unknown"

declare void @foo()
declare void @bar()
declare void @mark(i32) nounwind
declare i32 @__gxx_wasm_personality_v0(...)

; The cleanupret is in the EH pad's own block.
; LEGACY-LABEL: # Machine code for function loophdr_cleanup:
; LEGACY: bb.[[A:[0-9]+]].ehcleanup (landing-pad
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[A]]{{,|$}}
; LEGACY: bb.[[B:[0-9]+]].ehcleanup (landing-pad
; LEGACY-NOT: {{^bb\.}}
; LEGACY: RETHROW %bb.[[B]]{{,|$}}
; LEGACY: # End machine code for function loophdr_cleanup.

; EXN-LABEL: # Machine code for function loophdr_cleanup:
; EXN-COUNT-2: = CATCH_ALL_REF
; EXN-NOT: CATCH_ALL_REF
; EXN: # End machine code for function loophdr_cleanup.

; ON-LABEL: # Machine code for function loophdr_cleanup:
; ON: .ehcleanup (landing-pad
; ON: .ehcleanup (landing-pad
; ON: # End machine code for function loophdr_cleanup.

; OFF-LABEL: # Machine code for function loophdr_cleanup:
; OFF: .ehcleanup (landing-pad
; OFF-NOT: .ehcleanup (landing-pad
; OFF: # End machine code for function loophdr_cleanup.
define void @loophdr_cleanup() personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %ehcleanup

ehcleanup:
  %c = cleanuppad within none []
  call void @mark(i32 67) [ "funclet"(token %c) ]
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

; The cleanup spans three blocks and its cleanupret is in the last one, so the
; clone has to take the whole EH scope along, not only the EH pad.
; LEGACY-LABEL: # Machine code for function loophdr_cleanup_blocks:
; LEGACY: bb.[[A:[0-9]+]].ehcleanup (landing-pad
; LEGACY-NOT: (landing-pad
; LEGACY: RETHROW %bb.[[A]]{{,|$}}
; LEGACY: bb.[[B:[0-9]+]].ehcleanup (landing-pad
; LEGACY-NOT: (landing-pad
; LEGACY: RETHROW %bb.[[B]]{{,|$}}
; LEGACY: # End machine code for function loophdr_cleanup_blocks.

; EXN-LABEL: # Machine code for function loophdr_cleanup_blocks:
; EXN-COUNT-2: = CATCH_ALL_REF
; EXN-NOT: CATCH_ALL_REF
; EXN: # End machine code for function loophdr_cleanup_blocks.

; ON-LABEL: # Machine code for function loophdr_cleanup_blocks:
; ON: .ehcleanup (landing-pad
; ON: .ehcleanup (landing-pad
; ON: # End machine code for function loophdr_cleanup_blocks.

; OFF-LABEL: # Machine code for function loophdr_cleanup_blocks:
; OFF: .ehcleanup (landing-pad
; OFF-NOT: .ehcleanup (landing-pad
; OFF: # End machine code for function loophdr_cleanup_blocks.
define void @loophdr_cleanup_blocks(i1 %flag) personality ptr @__gxx_wasm_personality_v0 {
entry:
  invoke void @foo() to label %exit unwind label %ehcleanup

ehcleanup:
  %c = cleanuppad within none []
  br i1 %flag, label %cleanup.mark, label %cleanup.ret

cleanup.mark:
  call void @mark(i32 67) [ "funclet"(token %c) ]
  br label %cleanup.ret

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

; The catchpad %y heads the loop {%y, %y.cont, %retry, %z}, and its child
; catchpad %z returns into %y's EH scope (%y.cont). That scope is entered from
; outside it, so it cannot be cloned on its own, and the loop is left as it
; was, with or without the switch.
; ON-LABEL: # Machine code for function loophdr_nested:
; ON: .y (landing-pad
; ON-NOT: .y (landing-pad
; ON: # End machine code for function loophdr_nested.

; OFF-LABEL: # Machine code for function loophdr_nested:
; OFF: .y (landing-pad
; OFF-NOT: .y (landing-pad
; OFF: # End machine code for function loophdr_nested.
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
