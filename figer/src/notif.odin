// :notif, what has arrived, from kippsrv's notif/<id> facts, newest last. Showing it marks all read;
// the query filters on the summary and the app. Open runs the notification's exec= and dismisses it.
package figer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"
import kipp "libs:libkipp/src"
import ui "libs:libsc2ui/src"

Notif :: struct {
    waiting:       string,
    notifications: Outline,
}

Notif_Item :: struct {
    body: string,
}

notif: Notif
notif_items: [dynamic]Notif_Item  // the outline's records, in its order
notif_topics: [dynamic]string     // each item's topic, in its order; the tick's
notif_marked: bool                // notif/request action=read went out

@(init)
notif_register :: proc "contextless" () {
    context = runtime.default_context()
    append(&homes, Home{"notif", paged(notif_page, &notif, notif_start, notif_fill, notif_act), false})
}

notif_start :: proc(figer: ^Figer) {
    notif.notifications.form = notif_item_page.controls
}

// kippsrv's facts change between ticks, so the items are made again each one.
notif_fill :: proc(figer: ^Figer, query: string) {
    if !notif_marked {
        notif_marked = kippsrv_publish("notif/request", "action=read")
    }
    clear(&notif.notifications.items)
    clear(&notif_items)
    clear(&notif_topics)
    wanted := strings.to_lower(query, context.temp_allocator)
    total := 0
    for topic, payload in kippsrv.facts {
        if !strings.has_prefix(topic, "notif/") {
            continue
        }
        total += 1
        haystack := strings.to_lower(strings.concatenate({kipp.value(payload, "summary"), "\n", kipp.value(payload, "app")}, context.temp_allocator), context.temp_allocator)
        if strings.contains(haystack, wanted) {
            append(&notif_topics, topic)
        }
    }
    switch {
    case total == 0:                     notif.waiting = "nothing"
    case len(notif_topics) == total:     notif.waiting = fmt.tprintf("%d", total)
    case:                                notif.waiting = fmt.tprintf("%d of %d match", len(notif_topics), total)
    }
    slice.sort_by(notif_topics[:], proc(first, second: string) -> bool { return notif_id(first) < notif_id(second) })
    for topic in notif_topics {
        append(&notif_items, Notif_Item{body = kipp.value(kippsrv.facts[topic], "body")})
    }
    // after the appends, which can move notif_items
    for &item, index in notif_items {
        payload := kippsrv.facts[notif_topics[index]]
        label := fmt.tprintf("%s · %s", kipp.value(payload, "app"), kipp.value(payload, "summary"))
        append(&notif.notifications.items, Outline_Item{key = notif_topics[index], label = label, record = &item})
    }
}

notif_id :: proc(topic: string) -> int {
    id, _ := strconv.parse_int(topic[len("notif/"):])
    return id
}

notif_act :: proc(figer: ^Figer, event: Event) {
    #partial switch event in event {
    case Pick:
        outline_flip(&notif.notifications, event.row)
    case Item_Press:
        topic := notif_topics[event.row]
        switch event.name {
        case "open":
            exec := kipp.value(kippsrv.facts[topic], "exec")
            if exec == "" {
                say(figer, "this notification has nothing to open")
                return
            }
            ui.shell_detach(exec)
            notif_dismiss(figer, topic)
            ui.quit(figer)
        case "dismiss":
            notif_dismiss(figer, topic)
        }
    }
}

notif_dismiss :: proc(figer: ^Figer, topic: string) {
    if !kippsrv_publish("notif/request", "action=close", fmt.tprintf("id=%s", topic[len("notif/"):])) {
        say(figer, "kippsrv is not running, so nothing was dismissed")
    }
}
