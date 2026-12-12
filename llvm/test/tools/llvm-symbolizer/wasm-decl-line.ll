;; An address inside a function but before the first row its line table has
;; answers the function's declaration (DW_AT_decl_file and DW_AT_decl_line),
;; as a native function's entry address answers its opening line. On
;; WebAssembly that address is the function's own offset: its body starts with
;; the locals declaration, and the line table starts at the first instruction.

; REQUIRES: webassembly-registered-target

; RUN: llc -filetype=obj -o %t.o %s
; RUN: llvm-symbolizer --obj=%t.o --output-style=GNU --basenames \
; RUN:   0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 | FileCheck %s
; RUN: llvm-symbolizer --obj=%t.o --output-style=GNU --basenames --no-inlines \
; RUN:   0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 | FileCheck %s

;; No row has line 2, the declaration's line: only the addresses before the
;; first row answer it, then the instructions answer line 4.
; CHECK:      add
; CHECK-NEXT: wasm-decl-line.c:2
; CHECK:      add
; CHECK-NEXT: wasm-decl-line.c:4
; CHECK-NOT:  wasm-decl-line.c:2

;; The source the debug info describes:
;; // Line 1
;; int add(int a,
;;         int b) {
;;   return a + b;
;; }

target triple = "wasm32-unknown-unknown"

define i32 @add(i32 %a, i32 %b) !dbg !5 {
entry:
  %sum = add i32 %a, %b, !dbg !9
  ret i32 %sum, !dbg !10
}

!llvm.dbg.cu = !{!0}
!llvm.module.flags = !{!2, !3}

!0 = distinct !DICompileUnit(language: DW_LANG_C11, file: !1, producer: "llvm-symbolizer test", isOptimized: true, runtimeVersion: 0, emissionKind: FullDebug, splitDebugInlining: false, nameTableKind: None)
!1 = !DIFile(filename: "wasm-decl-line.c", directory: "/")
!2 = !{i32 7, !"Dwarf Version", i32 4}
!3 = !{i32 2, !"Debug Info Version", i32 3}
!5 = distinct !DISubprogram(name: "add", scope: !1, file: !1, line: 2, type: !6, scopeLine: 3, flags: DIFlagPrototyped, spFlags: DISPFlagDefinition | DISPFlagOptimized, unit: !0)
!6 = !DISubroutineType(types: !7)
!7 = !{!8, !8, !8}
!8 = !DIBasicType(name: "int", size: 32, encoding: DW_ATE_signed)
!9 = !DILocation(line: 4, column: 12, scope: !5)
!10 = !DILocation(line: 4, column: 3, scope: !5)
