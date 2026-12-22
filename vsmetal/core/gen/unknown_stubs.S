// Generated from the list of GL functions the game and its mods call, and OpenTK's list of GL names.
// One 8-byte trampoline per GL name outside the inventory. Each loads its index and jumps to the common
// part, which reports the call (vsm_unknown_called logs the name once and sets GL_INVALID_OPERATION) and
// returns zero in x0 and d0. Arguments are ignored; on arm64 the caller owns the stack, so any signature is safe.
    .text
    .p2align 2
    .private_extern _vsm_unknown_stub_base
_vsm_unknown_stub_base:
    .set i, 0
    .rept 2608
    movz w16, #i
    b Lvsm_unknown_common
    .set i, i + 1
    .endr

Lvsm_unknown_common:
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov w0, w16
    bl _vsm_unknown_called
    mov x0, #0
    fmov d0, xzr
    ldp x29, x30, [sp], #16
    ret

    .section __DATA,__const
    .p2align 2
    .private_extern _vsm_unknown_stub_count
_vsm_unknown_stub_count:
    .long 2608
