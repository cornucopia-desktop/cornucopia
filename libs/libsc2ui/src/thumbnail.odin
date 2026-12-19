package ui

import "core:sync"
import "core:thread"
import raster "libs:libraster/src"

// Thumbnails are read from the shared cache, or made, off the frame, newest asked first: rows just
// scrolled to come before rows scrolled past. Each answer wakes a tick, which takes it.
THUMBNAIL_WORKERS :: 4
THUMBNAIL_QUEUE :: 256  // past it the oldest request goes, the last to be started anyway

Thumbnails :: struct {
    mutex:    sync.Mutex,
    asked:    sync.Cond,  // a request was added, or closing was set
    requests: [THUMBNAIL_QUEUE]Thumbnail_Request,  // a ring of those not started
    oldest:   int,  // index in requests
    requested: int,
    answers:  [dynamic]Thumbnail_Answer,
    closing:  bool,
    workers:  [THUMBNAIL_WORKERS]^thread.Thread,  // started at the first request
}

Thumbnail_Request :: struct {
    path: Path,
    size: i32,
}

Thumbnail_Answer :: struct {
    request: Thumbnail_Request,
    image:   Maybe(raster.Image),  // nil when the file has none
}

thumbnail_ask :: proc(thumbnails: ^Thumbnails, path: string, size: i32) {
    sync.guard(&thumbnails.mutex)
    if thumbnails.workers[0] == nil {
        for &worker in thumbnails.workers {
            worker = thread.create_and_start_with_poly_data(thumbnails, thumbnail_work)
        }
    }
    if thumbnails.requested == THUMBNAIL_QUEUE {
        thumbnails.oldest = (thumbnails.oldest + 1) % THUMBNAIL_QUEUE
        thumbnails.requested -= 1
    }
    thumbnails.requests[(thumbnails.oldest + thumbnails.requested) % THUMBNAIL_QUEUE] = {path_of(path), size}
    thumbnails.requested += 1
    sync.cond_signal(&thumbnails.asked)
}

// The answers so far, the caller's to free with thumbnail_answer_free.
thumbnail_answers_take :: proc(thumbnails: ^Thumbnails) -> [dynamic]Thumbnail_Answer {
    sync.guard(&thumbnails.mutex)
    taken := thumbnails.answers
    thumbnails.answers = {}
    return taken
}

thumbnail_answer_free :: proc(answer: ^Thumbnail_Answer) {
    if image, has_image := &answer.image.?; has_image {
        raster.free(image)
    }
}

// Requests not started are dropped; the ones being worked on still answer.
thumbnail_requests_drop :: proc(thumbnails: ^Thumbnails) {
    sync.guard(&thumbnails.mutex)
    thumbnails.requested = 0
}

// Waits for the workers to finish the thumbnail each is on.
thumbnails_close :: proc(thumbnails: ^Thumbnails) {
    if thumbnails.workers[0] == nil {
        return
    }
    sync.mutex_lock(&thumbnails.mutex)
    thumbnails.closing = true
    sync.cond_broadcast(&thumbnails.asked)
    sync.mutex_unlock(&thumbnails.mutex)
    for worker in thumbnails.workers {
        thread.join(worker)
        thread.destroy(worker)
    }
    thumbnail_requests_drop(thumbnails)
    for &answer in thumbnails.answers {
        thumbnail_answer_free(&answer)
    }
    delete(thumbnails.answers)
}

@(private = "file")
thumbnail_work :: proc(thumbnails: ^Thumbnails) {
    for {
        sync.mutex_lock(&thumbnails.mutex)
        for thumbnails.requested == 0 && !thumbnails.closing {
            sync.cond_wait(&thumbnails.asked, &thumbnails.mutex)
        }
        if thumbnails.closing {
            sync.mutex_unlock(&thumbnails.mutex)
            return
        }
        thumbnails.requested -= 1
        answer := Thumbnail_Answer{request = thumbnails.requests[(thumbnails.oldest + thumbnails.requested) % THUMBNAIL_QUEUE]}
        sync.mutex_unlock(&thumbnails.mutex)

        image: raster.Image
        if raster.thumbnail(path_cstring(&answer.request.path), answer.request.size, &image) {
            answer.image = image
        }
        sync.mutex_lock(&thumbnails.mutex)
        append(&thumbnails.answers, answer)
        sync.mutex_unlock(&thumbnails.mutex)
        wake()
    }
}
