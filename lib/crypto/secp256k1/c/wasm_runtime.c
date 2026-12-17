/*
 * Minimal freestanding runtime for the libsecp256k1 wasm32 object.
 *
 * The wasm object is linked into an Odin js_wasm32 module, which already
 * provides memcpy, memset and memmove from its base runtime. This file adds
 * only what libsecp256k1 (and c/shim.c) need on top of that:
 *
 *   - malloc/free from a small static heap (the context and the ECDSA
 *     verification scratch buffer are the only allocations; frees return
 *     blocks to a first-fit free list with coalescing);
 *   - memcmp (the verification scratch magic check uses it);
 *   - the two default callbacks libsecp256k1 installs before c/shim.c
 *     replaces them with silent ones. We build upstream with
 *     USE_EXTERNAL_DEFAULT_CALLBACKS=1 so no stdio/abort symbols are pulled
 *     in; the callbacks trap, matching upstream's abort-on-inconsistency.
 *
 * Nothing here touches Odin's allocator or memory; the heap is wasm linear
 * memory owned by this object. See build_lib.sh (wasm mode).
 */
#include <stddef.h>
#include <stdint.h>

#define HEAP_BYTES (128u * 1024u)
#define HEAP_ALIGN 16u

typedef struct __attribute__((aligned(HEAP_ALIGN))) block_header {
    size_t size; /* payload bytes, excludes header */
    struct block_header *next;
    int free;
} block_header;

static unsigned char wasm_heap[HEAP_BYTES] __attribute__((aligned(HEAP_ALIGN)));
static block_header *free_list;
static unsigned char *heap_end = wasm_heap;

static size_t align_up(size_t n, size_t a)
{
    return (n + (a - 1u)) & ~(a - 1u);
}

void *malloc(size_t size)
{
    if (size == 0)
        size = 1;
    if (size > HEAP_BYTES)
        return NULL;
    size = align_up(size, HEAP_ALIGN);

    /* First-fit over the address-ordered free list. */
    block_header *prev = NULL;
    block_header *it = free_list;
    while (it != NULL && it->size < size) {
        prev = it;
        it = it->next;
    }
    if (it != NULL) {
        if (it->size >= size + sizeof(block_header) + HEAP_ALIGN) {
            block_header *rest = (block_header *)((unsigned char *)it + sizeof(block_header) + size);
            rest->size = it->size - size - sizeof(block_header);
            rest->next = it->next;
            rest->free = 1;
            if (prev != NULL)
                prev->next = rest;
            else
                free_list = rest;
            it->size = size;
        } else if (prev != NULL) {
            prev->next = it->next;
        } else {
            free_list = it->next;
        }
        it->free = 0;
        it->next = NULL;
        return (unsigned char *)it + sizeof(block_header);
    }

    /* Fresh blocks come from the bump end of the static heap. */
    size_t need = sizeof(block_header) + size;
    if ((size_t)(heap_end - wasm_heap) + need > HEAP_BYTES)
        return NULL;
    block_header *blk = (block_header *)heap_end;
    heap_end += need;
    blk->size = size;
    blk->next = NULL;
    blk->free = 0;
    return (unsigned char *)blk + sizeof(block_header);
}

void free(void *ptr)
{
    if (ptr == NULL)
        return;
    block_header *blk = (block_header *)((unsigned char *)ptr - sizeof(block_header));
    if (blk->free)
        return;

    /* Keep the free list ordered by address so adjacent blocks coalesce. */
    block_header *prev = NULL;
    block_header *it = free_list;
    while (it != NULL && it < blk) {
        prev = it;
        it = it->next;
    }

    blk->free = 1;
    blk->next = it;
    if (prev != NULL)
        prev->next = blk;
    else
        free_list = blk;

    if (it != NULL &&
        (unsigned char *)blk + sizeof(block_header) + blk->size == (unsigned char *)it) {
        blk->size += sizeof(block_header) + it->size;
        blk->next = it->next;
    }
    if (prev != NULL &&
        (unsigned char *)prev + sizeof(block_header) + prev->size == (unsigned char *)blk) {
        prev->size += sizeof(block_header) + blk->size;
        prev->next = blk->next;
    }
}

int memcmp(const void *lhs, const void *rhs, size_t n)
{
    const unsigned char *a = (const unsigned char *)lhs;
    const unsigned char *b = (const unsigned char *)rhs;
    for (size_t i = 0; i < n; i++) {
        if (a[i] != b[i])
            return (int)a[i] - (int)b[i];
    }
    return 0;
}

void secp256k1_default_illegal_callback_fn(const char *str, void *data)
{
    (void)str;
    (void)data;
    __builtin_trap();
}

void secp256k1_default_error_callback_fn(const char *str, void *data)
{
    (void)str;
    (void)data;
    __builtin_trap();
}
