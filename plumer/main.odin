package main

import "core:os"

// (hole plumer-loop :tags plumer :sev blocker :needs (plumer-manager plumer-jobs plumer-line)) no poll loop; plumer exits at once.
main :: proc() {
    os.exit(1)
}
