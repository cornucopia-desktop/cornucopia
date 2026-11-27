package text

import "core:unicode/utf8"

// slopd's linear undo. Each edit records a reversible operation; single-character inserts in a
// row join one step, until whitespace, a bracket or quote, a caret move, or any other edit.

// Two offsets, one per direction, since a batch's edits move each other. Forward, [at, at +
// len(removed)) of the document before became inserted; back, [inverse_at, inverse_at +
// len(inserted)) of the document after becomes removed. Both strings owned.
Operation :: struct {
    at, inverse_at:    int,
    removed, inserted: string,
}

// The operations of one apply, one per cursor that changed something.
Batch :: struct {
    operations: [dynamic]Operation,
}

// Undo replays the inverses last to first and restores before; redo replays forward and
// restores after.
Undo_Step :: struct {
    batches:                       [dynamic]Batch,
    before, after:                 [dynamic]Cursor,
    before_primary, after_primary: int,
}

Undo :: struct {
    steps, redo: [dynamic]Undo_Step,
}

UNDO_MAX :: 1000  // the oldest steps drop off

undo_destroy :: proc(document: ^Document) {
    for &step in document.undo.steps {
        step_destroy(&step)
    }
    for &step in document.undo.redo {
        step_destroy(&step)
    }
    delete(document.undo.steps)
    delete(document.undo.redo)
    document.undo = {}
}

// Applies the edits and records them, joining the last step while typing runs on.
document_commit :: proc(document: ^Document, edits: []Edit) -> bool {
    before := cursors_clone(document.cursors[:])
    before_primary := document.primary
    changed, batch := apply(document, edits)
    if !changed {
        delete(before)
        batch_destroy(&batch)
        return false
    }
    redo_clear(document)
    after := cursors_clone(document.cursors[:])
    undo := &document.undo
    if joins(undo, &batch, before[:]) {
        top := &undo.steps[len(undo.steps) - 1]
        append(&top.batches, batch)
        delete(top.after)
        top.after, top.after_primary = after, document.primary
        delete(before)
    } else {
        step := Undo_Step{before = before, after = after, before_primary = before_primary, after_primary = document.primary}
        append(&step.batches, batch)
        append(&undo.steps, step)
    }
    for len(undo.steps) > UNDO_MAX {
        step_destroy(&undo.steps[0])
        ordered_remove(&undo.steps, 0)
    }
    return true
}

document_undo :: proc(document: ^Document) -> bool {
    undo := &document.undo
    if len(undo.steps) == 0 {
        return false
    }
    step := pop(&undo.steps)
    #reverse for batch in step.batches {
        edits := make([dynamic]Edit, 0, len(batch.operations), context.temp_allocator)
        for operation in batch.operations {
            append(&edits, Edit{operation.inverse_at, operation.inverse_at + len(operation.inserted), operation.removed, 0})
        }
        replay(document, edits[:])
    }
    cursors_set(document, step.before[:], step.before_primary)
    append(&undo.redo, step)
    return true
}

document_redo :: proc(document: ^Document) -> bool {
    undo := &document.undo
    if len(undo.redo) == 0 {
        return false
    }
    step := pop(&undo.redo)
    for batch in step.batches {
        edits := make([dynamic]Edit, 0, len(batch.operations), context.temp_allocator)
        for operation in batch.operations {
            append(&edits, Edit{operation.at, operation.at + len(operation.removed), operation.inserted, 0})
        }
        replay(document, edits[:])
    }
    cursors_set(document, step.after[:], step.after_primary)
    append(&undo.steps, step)
    return true
}

// A batch of single-character inserts, landing where the last step left the cursors, while that
// step's last character was not a break.
@(private = "file")
joins :: proc(undo: ^Undo, batch: ^Batch, before: []Cursor) -> bool {
    if len(batch.operations) == 0 || len(undo.steps) == 0 {
        return false
    }
    for operation in batch.operations {
        if operation.removed != "" || utf8.rune_count_in_string(operation.inserted) != 1 {
            return false
        }
    }
    top := &undo.steps[len(undo.steps) - 1]
    return cursors_match(top.after[:], before) && step_open(top)
}

@(private = "file")
step_open :: proc(step: ^Undo_Step) -> bool {
    if len(step.batches) == 0 {
        return false
    }
    batch := &step.batches[len(step.batches) - 1]
    if len(batch.operations) == 0 {
        return false
    }
    operation := batch.operations[len(batch.operations) - 1]
    if operation.removed != "" || operation.inserted == "" {
        return false
    }
    last, _ := utf8.decode_last_rune_in_string(operation.inserted)
    switch last {
    case ' ', '\t', '\n', '(', ')', '[', ']', '{', '}', '"', '\'', '`':
        return false
    }
    return true
}

// apply, its record dropped: the step replayed keeps its own.
@(private = "file")
replay :: proc(document: ^Document, edits: []Edit) {
    _, batch := apply(document, edits)
    batch_destroy(&batch)
}

@(private = "file")
cursors_clone :: proc(source: []Cursor) -> [dynamic]Cursor {
    cloned := make([dynamic]Cursor, len(source))
    copy(cloned[:], source)
    return cloned
}

@(private = "file")
cursors_set :: proc(document: ^Document, source: []Cursor, primary: int) {
    clear(&document.cursors)
    append(&document.cursors, ..source)
    document.primary = clamp(primary, 0, len(document.cursors) - 1)
}

@(private = "file")
cursors_match :: proc(first, second: []Cursor) -> bool {
    if len(first) != len(second) {
        return false
    }
    for cursor, index in first {
        if cursor.head != second[index].head || cursor.anchor != second[index].anchor {
            return false
        }
    }
    return true
}

@(private = "file")
redo_clear :: proc(document: ^Document) {
    for &step in document.undo.redo {
        step_destroy(&step)
    }
    clear(&document.undo.redo)
}

@(private = "file")
step_destroy :: proc(step: ^Undo_Step) {
    for &batch in step.batches {
        batch_destroy(&batch)
    }
    delete(step.batches)
    delete(step.before)
    delete(step.after)
}

@(private = "file")
batch_destroy :: proc(batch: ^Batch) {
    for operation in batch.operations {
        delete(operation.removed)
        delete(operation.inserted)
    }
    delete(batch.operations)
}
