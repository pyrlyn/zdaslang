/* Test-executable-only allocator interposer. No environment variables,
 * persistent settings, or process-wide real memory exhaustion. In the
 * current test thread, deny exactly one matching malloc during an armed
 * RC allocation window; all other calls use the real system allocator. */
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#if !defined(__APPLE__)
#error "Darwin controlled allocator edge only"
#endif
static _Thread_local size_t bytes;
static _Thread_local unsigned hits;
void zdas_fault_arm(size_t n) { bytes = n; hits = 0; }
unsigned zdas_fault_disarm(void) { bytes = 0; return hits; }
static void *probe_malloc(size_t n) {
    if (bytes && n == bytes && !hits) { ++hits; return NULL; }
    return malloc(n);
}
__attribute__((used)) static struct { const void *replace, *original; } pair
    __attribute__((section("__DATA,__interpose"))) = {
        (const void *)(uintptr_t)&probe_malloc,
        (const void *)(uintptr_t)&malloc
    };
