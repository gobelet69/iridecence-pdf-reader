#if defined(__aarch64__)
.section __TEXT,__text,regular,pure_instructions

// -----------------------------------------------------------------------------
// int ir_is_ascii_arm64(const uint8_t *buf /*x0*/, size_t len /*x1*/)
// Returns 1 if buf is NULL, empty, or all bytes < 0x80; 0 otherwise.
// Leaf function using only caller-saved registers x0-x2, x9-x10, v0-v3.
// -----------------------------------------------------------------------------
.globl _ir_is_ascii_arm64
.p2align 4
_ir_is_ascii_arm64:
    .cfi_startproc
    cbz     x0, L_ascii_true
    cbz     x1, L_ascii_true

    cmp     x1, #64
    b.lo    L_ascii_16

L_ascii_64_loop:
    ldp     q0, q1, [x0]
    ldp     q2, q3, [x0, #32]
    add     x0, x0, #64
    sub     x1, x1, #64
    orr     v0.16b, v0.16b, v1.16b
    orr     v2.16b, v2.16b, v3.16b
    orr     v0.16b, v0.16b, v2.16b
    umaxv   b0, v0.16b
    fmov    w9, s0
    tbnz    w9, #7, L_ascii_false
    cmp     x1, #64
    b.hs    L_ascii_64_loop

L_ascii_16:
    cmp     x1, #16
    b.lo    L_ascii_tail

L_ascii_16_loop:
    ldr     q0, [x0], #16
    sub     x1, x1, #16
    umaxv   b0, v0.16b
    fmov    w9, s0
    tbnz    w9, #7, L_ascii_false
    cmp     x1, #16
    b.hs    L_ascii_16_loop

L_ascii_tail:
    cbz     x1, L_ascii_true
    mov     w10, #0

L_ascii_tail_loop:
    ldrb    w9, [x0], #1
    orr     w10, w10, w9
    subs    x1, x1, #1
    b.ne    L_ascii_tail_loop
    tbnz    w10, #7, L_ascii_false

L_ascii_true:
    mov     w0, #1
    ret

L_ascii_false:
    mov     w0, #0
    ret
    .cfi_endproc

// -----------------------------------------------------------------------------
// ssize_t ir_neon_find_ci_arm64(
//     const uint8_t *haystack     /*x0*/,
//     size_t         hlen         /*x1*/,
//     const uint8_t *needle_lower /*x2*/,
//     size_t         nlen         /*x3*/
// )
// Strictly bounded: never reads past haystack + hlen.
// Caller-saved only (x0-x15, v0-v7, v16-v20). Zero stack frame.
// -----------------------------------------------------------------------------
.globl _ir_neon_find_ci_arm64
.p2align 4
_ir_neon_find_ci_arm64:
    .cfi_startproc
    cbz     x0, L_find_miss
    cbz     x2, L_find_miss
    cbz     x3, L_find_miss
    cmp     x1, x3
    b.lo    L_find_miss

    // Vector constants for branchless ASCII lowercase:
    // lc = v | ((unsigned)(v - 'A') <= 25 ? 0x20 : 0)
    mov     w9, #65                 // 'A'
    dup     v16.16b, w9
    mov     w9, #25
    dup     v17.16b, w9
    mov     w9, #0x20
    dup     v18.16b, w9

    ldrb    w4, [x2]                // first = needle_lower[0]
    dup     v19.16b, w4             // vfirst
    sub     x5, x3, #1              // nlen_m1 = nlen - 1
    ldrb    w6, [x2, x5]            // last = needle_lower[nlen - 1]
    dup     v20.16b, w6             // vlast

    sub     x7, x1, x3              // limit = hlen - nlen (last valid start index)
    mov     x8, #0                  // i = 0

    cmp     x3, #1
    b.eq    L_nlen1_check32

    // --- nlen >= 2: 32-byte unrolled NEON scan (2 x 16B per iteration) ---
    cmp     x7, #31
    b.lo    L_find_check16
    sub     x15, x7, #31            // i <= limit - 31 guarantees i + nlen_m1 + 32 <= hlen

L_find_loop32:
    add     x9, x0, x8
    ldp     q0, q1, [x9]            // haystack[i .. i+31]
    add     x10, x9, x5
    ldp     q2, q3, [x10]           // haystack[i+nlen-1 .. i+nlen-1+31]

    // Lowercase first half (q0, q2)
    sub     v4.16b, v0.16b, v16.16b
    sub     v5.16b, v2.16b, v16.16b
    cmhs    v4.16b, v17.16b, v4.16b
    cmhs    v5.16b, v17.16b, v5.16b
    and     v4.16b, v4.16b, v18.16b
    and     v5.16b, v5.16b, v18.16b
    orr     v0.16b, v0.16b, v4.16b
    orr     v2.16b, v2.16b, v5.16b
    cmeq    v0.16b, v0.16b, v19.16b
    cmeq    v2.16b, v2.16b, v20.16b
    and     v0.16b, v0.16b, v2.16b  // eq0

    // Lowercase second half (q1, q3)
    sub     v6.16b, v1.16b, v16.16b
    sub     v7.16b, v3.16b, v16.16b
    cmhs    v6.16b, v17.16b, v6.16b
    cmhs    v7.16b, v17.16b, v7.16b
    and     v6.16b, v6.16b, v18.16b
    and     v7.16b, v7.16b, v18.16b
    orr     v1.16b, v1.16b, v6.16b
    orr     v3.16b, v3.16b, v7.16b
    cmeq    v1.16b, v1.16b, v19.16b
    cmeq    v3.16b, v3.16b, v20.16b
    and     v1.16b, v1.16b, v3.16b  // eq1

    // Single reduction across 32 candidates
    orr     v4.16b, v0.16b, v1.16b
    umaxv   b4, v4.16b
    fmov    w9, s4
    cbnz    w9, L_find_hit32

    add     x8, x8, #32
    cmp     x8, x15
    b.ls    L_find_loop32

L_find_check16:
    cmp     x7, #15
    b.lo    L_find_scalar
    sub     x15, x7, #15            // i <= limit - 15 guarantees i + nlen_m1 + 16 <= hlen
    cmp     x8, x15
    b.hi    L_find_scalar

L_find_loop16:
    add     x9, x0, x8
    ldr     q0, [x9]
    ldr     q2, [x9, x5]

    sub     v4.16b, v0.16b, v16.16b
    sub     v5.16b, v2.16b, v16.16b
    cmhs    v4.16b, v17.16b, v4.16b
    cmhs    v5.16b, v17.16b, v5.16b
    and     v4.16b, v4.16b, v18.16b
    and     v5.16b, v5.16b, v18.16b
    orr     v0.16b, v0.16b, v4.16b
    orr     v2.16b, v2.16b, v5.16b
    cmeq    v0.16b, v0.16b, v19.16b
    cmeq    v2.16b, v2.16b, v20.16b
    and     v0.16b, v0.16b, v2.16b

    umaxv   b4, v0.16b
    fmov    w9, s4
    cbnz    w9, L_find_hit16

    add     x8, x8, #16
    cmp     x8, x15
    b.ls    L_find_loop16

L_find_scalar:
    cmp     x8, x7
    b.hi    L_find_miss

L_find_scalar_loop:
    ldrb    w9, [x0, x8]
    sub     w10, w9, #65
    cmp     w10, #25
    orr     w11, w9, #0x20
    csel    w9, w11, w9, ls
    cmp     w9, w4
    b.ne    L_find_scalar_next

    add     x12, x8, x5
    ldrb    w9, [x0, x12]
    sub     w10, w9, #65
    cmp     w10, #25
    orr     w11, w9, #0x20
    csel    w9, w11, w9, ls
    cmp     w9, w6
    b.ne    L_find_scalar_next

    // Verify interior j = 1 .. nlen - 2
    mov     x12, #1
    cmp     x12, x5
    b.hs    L_find_ret_x8
    add     x13, x0, x8
L_scalar_inner:
    ldrb    w9, [x13, x12]
    sub     w10, w9, #65
    cmp     w10, #25
    orr     w11, w9, #0x20
    csel    w9, w11, w9, ls
    ldrb    w14, [x2, x12]
    cmp     w9, w14
    b.ne    L_find_scalar_next
    add     x12, x12, #1
    cmp     x12, x5
    b.lo    L_scalar_inner

L_find_ret_x8:
    mov     x0, x8
    ret

L_find_scalar_next:
    add     x8, x8, #1
    cmp     x8, x7
    b.ls    L_find_scalar_loop
    b       L_find_miss

// --- Candidate verification from 32-byte hit (eq0 in v0, eq1 in v1) ---
L_find_hit32:
    shrn    v4.8b, v0.8h, #4
    fmov    x9, d4
    cbz     x9, L_find_hit32_hi

L_hit32_lo_loop:
    rbit    x10, x9
    clz     x10, x10
    lsr     x11, x10, #2
    add     x11, x8, x11            // pos = i + (tz >> 2)
    // Verify interior j = 1 .. nlen - 2
    mov     x12, #1
    cmp     x12, x5
    b.hs    L_find_ret_x11
    add     x13, x0, x11
L_hit32_lo_inner:
    ldrb    w14, [x13, x12]
    sub     w10, w14, #65
    cmp     w10, #25
    orr     w10, w14, #0x20
    csel    w14, w10, w14, ls
    ldrb    w10, [x2, x12]
    cmp     w14, w10
    b.ne    L_hit32_lo_clear
    add     x12, x12, #1
    cmp     x12, x5
    b.lo    L_hit32_lo_inner
L_find_ret_x11:
    mov     x0, x11
    ret

L_hit32_lo_clear:
    rbit    x10, x9
    clz     x10, x10
    and     x10, x10, #~3
    mov     x12, #0xF
    lsl     x12, x12, x10
    bic     x9, x9, x12
    cbnz    x9, L_hit32_lo_loop

L_find_hit32_hi:
    shrn    v4.8b, v1.8h, #4
    fmov    x9, d4
    cbz     x9, L_find_hit32_resume
    add     x14, x8, #16
L_hit32_hi_loop:
    rbit    x10, x9
    clz     x10, x10
    lsr     x11, x10, #2
    add     x11, x14, x11           // pos = i + 16 + (tz >> 2)
    mov     x12, #1
    cmp     x12, x5
    b.hs    L_find_ret_x11
    add     x13, x0, x11
L_hit32_hi_inner:
    ldrb    w15, [x13, x12]
    sub     w10, w15, #65
    cmp     w10, #25
    orr     w10, w15, #0x20
    csel    w15, w10, w15, ls
    ldrb    w10, [x2, x12]
    cmp     w15, w10
    b.ne    L_hit32_hi_clear
    add     x12, x12, #1
    cmp     x12, x5
    b.lo    L_hit32_hi_inner
    mov     x0, x11
    ret

L_hit32_hi_clear:
    rbit    x10, x9
    clz     x10, x10
    and     x10, x10, #~3
    mov     x12, #0xF
    lsl     x12, x12, x10
    bic     x9, x9, x12
    cbnz    x9, L_hit32_hi_loop

L_find_hit32_resume:
    add     x8, x8, #32
    sub     x15, x7, #31
    cmp     x8, x15
    b.ls    L_find_loop32
    b       L_find_check16

// --- Candidate verification from 16-byte hit (eq in v0) ---
L_find_hit16:
    shrn    v4.8b, v0.8h, #4
    fmov    x9, d4
    cbz     x9, L_find_hit16_resume

L_hit16_loop:
    rbit    x10, x9
    clz     x10, x10
    lsr     x11, x10, #2
    add     x11, x8, x11
    mov     x12, #1
    cmp     x12, x5
    b.hs    L_find_ret_x11
    add     x13, x0, x11
L_hit16_inner:
    ldrb    w14, [x13, x12]
    sub     w10, w14, #65
    cmp     w10, #25
    orr     w10, w14, #0x20
    csel    w14, w10, w14, ls
    ldrb    w10, [x2, x12]
    cmp     w14, w10
    b.ne    L_hit16_clear
    add     x12, x12, #1
    cmp     x12, x5
    b.lo    L_hit16_inner
    mov     x0, x11
    ret

L_hit16_clear:
    rbit    x10, x9
    clz     x10, x10
    and     x10, x10, #~3
    mov     x12, #0xF
    lsl     x12, x12, x10
    bic     x9, x9, x12
    cbnz    x9, L_hit16_loop

L_find_hit16_resume:
    add     x8, x8, #16
    cmp     x8, x15
    b.ls    L_find_loop16
    b       L_find_scalar

// --- nlen == 1 fast path ---
L_nlen1_check32:
    add     x9, x8, #32
    cmp     x9, x1
    b.hi    L_nlen1_check16
L_nlen1_loop32:
    add     x9, x0, x8
    ldp     q0, q1, [x9]
    sub     v4.16b, v0.16b, v16.16b
    sub     v5.16b, v1.16b, v16.16b
    cmhs    v4.16b, v17.16b, v4.16b
    cmhs    v5.16b, v17.16b, v5.16b
    and     v4.16b, v4.16b, v18.16b
    and     v5.16b, v5.16b, v18.16b
    orr     v0.16b, v0.16b, v4.16b
    orr     v1.16b, v1.16b, v5.16b
    cmeq    v0.16b, v0.16b, v19.16b
    cmeq    v1.16b, v1.16b, v19.16b
    orr     v4.16b, v0.16b, v1.16b
    umaxv   b4, v4.16b
    fmov    w9, s4
    cbnz    w9, L_nlen1_hit32
    add     x8, x8, #32
    add     x9, x8, #32
    cmp     x9, x1
    b.ls    L_nlen1_loop32

L_nlen1_check16:
    add     x9, x8, #16
    cmp     x9, x1
    b.hi    L_nlen1_scalar
L_nlen1_loop16:
    ldr     q0, [x0, x8]
    sub     v4.16b, v0.16b, v16.16b
    cmhs    v4.16b, v17.16b, v4.16b
    and     v4.16b, v4.16b, v18.16b
    orr     v0.16b, v0.16b, v4.16b
    cmeq    v0.16b, v0.16b, v19.16b
    umaxv   b4, v0.16b
    fmov    w9, s4
    cbnz    w9, L_nlen1_hit16
    add     x8, x8, #16
    add     x9, x8, #16
    cmp     x9, x1
    b.ls    L_nlen1_loop16

L_nlen1_scalar:
    cmp     x8, x1
    b.hs    L_find_miss
L_nlen1_scalar_loop:
    ldrb    w9, [x0, x8]
    sub     w10, w9, #65
    cmp     w10, #25
    orr     w11, w9, #0x20
    csel    w9, w11, w9, ls
    cmp     w9, w4
    b.eq    L_find_ret_x8
    add     x8, x8, #1
    cmp     x8, x1
    b.lo    L_nlen1_scalar_loop
    b       L_find_miss

L_nlen1_hit32:
    shrn    v4.8b, v0.8h, #4
    fmov    x9, d4
    cbz     x9, L_nlen1_hit32_hi
    rbit    x10, x9
    clz     x10, x10
    lsr     x10, x10, #2
    add     x0, x8, x10
    ret
L_nlen1_hit32_hi:
    shrn    v4.8b, v1.8h, #4
    fmov    x9, d4
    cbz     x9, L_find_miss
    rbit    x10, x9
    clz     x10, x10
    lsr     x10, x10, #2
    add     x8, x8, #16
    add     x0, x8, x10
    ret

L_nlen1_hit16:
    shrn    v4.8b, v0.8h, #4
    fmov    x9, d4
    cbz     x9, L_find_miss
    rbit    x10, x9
    clz     x10, x10
    lsr     x10, x10, #2
    add     x0, x8, x10
    ret

L_find_miss:
    mov     x0, #-1
    ret
    .cfi_endproc
#endif
