#include <stdint.h>
#include <stdio.h>

extern uint32_t zdas_add_u32(uint32_t, uint32_t);
extern uint32_t zdas_affine_u32(uint32_t, uint32_t);
extern uint32_t zdas_branch_u32(uint32_t, uint32_t);

int main(void) {
    if (zdas_add_u32(40, 2) != 42 || zdas_add_u32(UINT32_MAX, 1) != 0 || zdas_add_u32(7, 13) != 20) {
        return 1;
    }
    if (zdas_affine_u32(40, 2) != 124 || zdas_affine_u32(UINT32_MAX, 1) != UINT32_MAX || zdas_affine_u32(7, 13) != 47) {
        return 1;
    }
    const uint32_t edges[] = {0, 1, 2, 0x7fffffffU, 0x80000000U, 0xfffffffeU, UINT32_MAX};
    for (unsigned i = 0; i < sizeof(edges) / sizeof(edges[0]); ++i) {
        for (unsigned j = 0; j < sizeof(edges) / sizeof(edges[0]); ++j) {
            const uint32_t a = edges[i], b = edges[j];
            if (zdas_add_u32(a, b) != a + b || zdas_affine_u32(a, b) != (a + b) * 3U - b) return 1;
            if (zdas_branch_u32(a, b) != (a < b ? a + b : a - b)) return 1;
        }
    }
    puts("AOT object: add 42, 0, 20; affine 124, 4294967295, 47; 49 boundary pairs each (V1 add/affine, V2 conditional) (PASS)");
    return 0;
}
