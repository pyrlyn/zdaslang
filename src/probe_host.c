#include <stdint.h>
#include <stdio.h>

extern uint32_t zdas_add_u32(uint32_t, uint32_t);

int main(void) {
    if (zdas_add_u32(40, 2) != 42 || zdas_add_u32(UINT32_MAX, 1) != 0 || zdas_add_u32(7, 13) != 20) {
        return 1;
    }
    puts("AOT object: 42, 0, 20 (PASS)");
    return 0;
}
