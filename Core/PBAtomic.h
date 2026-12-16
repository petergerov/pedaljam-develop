// Lock-free 64-bit atomics for `Atomic` (Core/Atomic.swift): the compiler's __atomic builtins, available on every
// iOS and macOS version (the Synchronization framework's Atomic needs iOS 18 / macOS 15).
#pragma once
#include <stdint.h>
#include <stdbool.h>

static inline int64_t pb_atomic_load_relaxed(int64_t *p) { return __atomic_load_n(p, __ATOMIC_RELAXED); }
static inline int64_t pb_atomic_load_acquire(int64_t *p) { return __atomic_load_n(p, __ATOMIC_ACQUIRE); }
static inline int64_t pb_atomic_load_seq_cst(int64_t *p) { return __atomic_load_n(p, __ATOMIC_SEQ_CST); }

static inline void pb_atomic_store_relaxed(int64_t *p, int64_t v) { __atomic_store_n(p, v, __ATOMIC_RELAXED); }
static inline void pb_atomic_store_release(int64_t *p, int64_t v) { __atomic_store_n(p, v, __ATOMIC_RELEASE); }
static inline void pb_atomic_store_seq_cst(int64_t *p, int64_t v) { __atomic_store_n(p, v, __ATOMIC_SEQ_CST); }

/// Adds `v` and returns the old value.
static inline int64_t pb_atomic_add_relaxed(int64_t *p, int64_t v) { return __atomic_fetch_add(p, v, __ATOMIC_RELAXED); }
static inline int64_t pb_atomic_add_release(int64_t *p, int64_t v) { return __atomic_fetch_add(p, v, __ATOMIC_RELEASE); }
static inline int64_t pb_atomic_add_acq_rel(int64_t *p, int64_t v) { return __atomic_fetch_add(p, v, __ATOMIC_ACQ_REL); }

/// Sets `*p` to `desired` if it is `*expected`; else writes the current value to `*expected`. Strong, acq_rel.
static inline bool pb_atomic_cas_acq_rel(int64_t *p, int64_t *expected, int64_t desired) {
    return __atomic_compare_exchange_n(p, expected, desired, false, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
}
