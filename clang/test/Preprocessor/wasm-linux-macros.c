// The OS macros of the WebAssembly Linux triples. Both define the usual Linux
// and Unix macros; only WALI's own environment defines __wali__.

// RUN: %clang_cc1 -E -dM -ffreestanding -triple wasm32-unknown-linux-musl < /dev/null \
// RUN:   | FileCheck -match-full-lines -check-prefix=LINUX %s
// RUN: %clang_cc1 -E -dM -ffreestanding -triple wasm32-unknown-linux-musl < /dev/null \
// RUN:   | FileCheck -check-prefix=NOWALI %s
// RUN: %clang_cc1 -E -dM -ffreestanding -triple wasm32-linux-muslwali < /dev/null \
// RUN:   | FileCheck -match-full-lines -check-prefixes=LINUX,WALI %s

// LINUX-DAG: #define __linux 1
// LINUX-DAG: #define __linux__ 1
// LINUX-DAG: #define __unix 1
// LINUX-DAG: #define __unix__ 1
// LINUX-DAG: #define __wasm32__ 1
// NOWALI-NOT: __wali__
// WALI-DAG: #define __wali__ 1

// The type layout of wasm32-unknown-linux-musl is wasm32's (32-bit long,
// size_t unsigned long); WALI's has a 64-bit long.

// RUN: %clang_cc1 -E -dM -ffreestanding -triple wasm32-unknown-linux-musl < /dev/null \
// RUN:   | FileCheck -match-full-lines -check-prefix=MUSL-TYPES %s
// MUSL-TYPES-DAG: #define __SIZEOF_LONG__ 4
// MUSL-TYPES-DAG: #define __SIZE_TYPE__ long unsigned int
// RUN: %clang_cc1 -E -dM -ffreestanding -triple wasm32-linux-muslwali < /dev/null \
// RUN:   | FileCheck -match-full-lines -check-prefix=WALI-TYPES %s
// WALI-TYPES-DAG: #define __SIZEOF_LONG__ 8
