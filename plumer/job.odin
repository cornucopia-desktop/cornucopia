package main

import "../vendor/cl"

// (hole plumer-jobs :tags plumer :sev blocker) no shell steps; every one fails.
job_start :: proc(step: cl.Step, feed: Maybe(string)) -> bool {
    return false
}
