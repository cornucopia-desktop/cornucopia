package main

// (hole plumer-lock :tags plumer :sev gap) never holds the lock, so line= binds are ignored.
lock_take :: proc() -> bool {
    return false
}
