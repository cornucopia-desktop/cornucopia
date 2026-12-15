-- pome's ops, after the host's.

-- Save the shown document, formatted first when its language says so.
function pearline.save()
    helpers.save(host.shown(), pome.text.save)
end

-- Show the editor, files or the terminal, each as it was left.
function pearline.show_kind(view)
    pome.views.show(view)
end

-- Find in the shown document: a popup on the right, all then each match.
function pearline.find()
    pome.find.open(host.shown())
end

-- Show each PATH, or each line of the input; PATH:LINE and PATH:LINE:COLUMN put the caret there.
function pearline.open(...)
    helpers.open_each(pome.documents.open, pome.documents.open_at, ...)
end

-- Where the shown document was before it was shown.
function pearline.back()
    if not pome.history.back() then host.say("nothing to go back to") end
end

function pearline.forward()
    if not pome.history.forward() then host.say("nothing to go forward to") end
end

-- Light the nearest link that way, left, right, up or down, while alt is held.
function pearline.light_link(direction)
    pome.links.light(direction)
end

function helpers.follow(target, kind)
    if kind == "url" then
        host.say("a URL does nothing yet")
    else
        pearline.open(target)
    end
end

-- Follow the lit link, else the one under the caret.
function pearline.follow_link()
    local target, kind = pome.links.lit()
    if not target then target, kind = pome.links.at_caret() end
    if not target then
        host.say("no link here")
        return
    end
    helpers.follow(target, kind)
end

-- Follow the link under the caret, else a new line.
function pearline.enter()
    local target, kind = pome.links.at_caret()
    if target then
        helpers.follow(target, kind)
    else
        pearline.new_line()
    end
end
