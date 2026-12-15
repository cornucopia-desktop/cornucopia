-- pome's ops, after the host's. Its one text is number 1.

-- Save the text, formatted first when its language says so.
function pearline.save()
    helpers.save(1, pome.text.save)
end

-- Find in the text: a popup on the right, all then each match.
function pearline.find()
    pome.find.open(1)
end
