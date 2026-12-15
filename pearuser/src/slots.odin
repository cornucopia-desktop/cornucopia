package pearuser

JOBS_MAX :: 32  // runs, reads, extractions and builds off the frame, each kind

// Fixed room for jobs off the frame: a slot stays put while its thread holds it.
Slots :: struct($T: typeid, $N: int) {
    items: [N]T,
    used:  [N]bool,
}

// A zeroed free slot; none when every one is used.
slot_take :: proc(slots: ^Slots($T, $N)) -> (slot: ^T, ok: bool) {
    for &used, index in slots.used {
        if !used {
            used = true
            slots.items[index] = {}
            return &slots.items[index], true
        }
    }
    return nil, false
}

slot_give :: proc(slots: ^Slots($T, $N), slot: ^T) {
    slots.used[(uintptr(slot) - uintptr(&slots.items[0])) / size_of(T)] = false
}

// Temp-allocated.
slots_used :: proc(slots: ^Slots($T, $N)) -> []^T {
    used := make([dynamic]^T, context.temp_allocator)
    for &item, index in slots.items {
        if slots.used[index] {
            append(&used, &item)
        }
    }
    return used[:]
}
