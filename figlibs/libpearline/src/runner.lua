-- The step runner, run once by pearline_open. Each line runs on its own coroutine.
local read, shorthands, piece_run, words_expand, say = ...

local inputs = setmetatable({}, { __mode = "k" })  -- each line's piped text, by its coroutine

function line_input()
    local input = inputs[coroutine.running()]
    if input == nil then
        error("nothing was piped in", 2)
    end
    return input
end

function line_piped()
    return inputs[coroutine.running()] ~= nil
end

local function quoted(value)
    return "'" .. value:gsub("'", [['\'']]) .. "'"
end

-- A string or a list of strings, as a list; what gave it is named in the error for anything else.
local function strings_of(value, giver)
    if type(value) == "string" then
        return { value }
    end
    local listed = type(value) == "table"
    for index = 1, listed and #value or 0 do
        listed = listed and type(value[index]) == "string"
    end
    if not listed then
        error(giver .. " gave a " .. type(value) .. ", not a string or a list of strings", 0)
    end
    return value
end

local function shorthand_words(name)
    return strings_of(shorthands[name](), "%" .. name)
end

local function quoted_text(words)
    local quoted_words = {}
    for index, word in ipairs(words) do
        quoted_words[index] = quoted(word)
    end
    return table.concat(quoted_words, " ")
end

local function piece_text(parts)
    local texts = {}
    for index, part in ipairs(parts) do
        texts[index] = type(part) == "string" and part or quoted_text(shorthand_words(part.shorthand))
    end
    return table.concat(texts)
end

-- The op step's words after its name, as bash would give them; bash runs only when a word needs it.
local function op_words(parts)
    local words, texts, bare = {}, {}, true
    for index, part in ipairs(parts) do
        if type(part) == "string" then
            local literal = index == 1 and part:gsub("^%S+", "", 1) or part
            bare = bare and literal:find("^[%w_%%%-%./=:@+,%s]*$") ~= nil
            for word in literal:gmatch("%S+") do
                words[#words + 1] = word
            end
            texts[index] = literal
        else
            local values = shorthand_words(part.shorthand)
            table.move(values, 1, #values, #words + 1, words)
            texts[index] = quoted_text(values)
        end
    end
    if bare then
        return words
    end
    return words_expand(table.concat(texts))
end

local function op_run(step, input)
    local name = step.parts[1]:match("^%S+")
    local words = op_words(step.parts)
    inputs[coroutine.running()] = input
    local output = pearline[name](table.unpack(words))
    if output == nil then
        return nil
    end
    return table.concat(strings_of(output, name), "\n")
end

-- Whether the step succeeded, and its output.
local function step_run(step, input)
    if step.kind == "op" then
        return true, op_run(step, input)
    end
    local output, status = piece_run(piece_text(step.parts), input or "")
    return status == 0, output
end

-- Gives the last step's output, when it ran and gave one.
local function run(text)
    local ran, succeeded, output = false, true, nil  -- the step before
    for _, step in ipairs(read(text)) do
        local opener = step.opener
        local runs = opener == "start" or opener == "always" or (opener == "and" and succeeded) or
            (opener == "or" and not succeeded) or (opener == "pipe" and ran and succeeded)
        if not runs then
            ran, output = false, nil
        elseif opener == "pipe" and output == nil then
            say("nothing to pipe: the step before gave no output")
            ran, succeeded, output = true, false, nil
        else
            local called, first, second = pcall(step_run, step, opener == "pipe" and output or nil)
            if called then
                succeeded, output = first, second
            else
                say(tostring(first))
                succeeded, output = false, nil
            end
            ran = true
        end
    end
    if ran and output ~= nil then
        return output
    end
end

-- A function that runs text, for a new coroutine.
return function(text)
    return function()
        return run(text)
    end
end
