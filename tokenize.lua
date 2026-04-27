local sub = string.sub

---Gets the character at the position `i`
---@param s string
---@param i integer
---@return string
local function getChar(s, i)
    return sub(s, i, i)
end

-- Character sets

local function makeCharSet(s)
    local set = {}
    for i = 1, #s do
        set[getChar(s, i)] = true
    end
    return set
end

local whitespace = makeCharSet" \t\r\n"

local sIdentStarter = "aAbBcCdDeEfFgGhHiIjJkKlLmMnNoOpPqQrRsStTuUvVwWxXyYzZ_"
local identStarter = makeCharSet(sIdentStarter)
local ident = makeCharSet(sIdentStarter .. "1234567890")

local digitStarter = makeCharSet"123456789"
local digit = makeCharSet"0123456789"
local hexDigit = makeCharSet"0123456789aAbBcCdDeEfF"

local operatorsWithEquals = makeCharSet"*&%!<>="

---Takes characters while they are in a set
---@param s string
---@param i integer the current position
---@param set { [string]: true }
---@return string substr, integer i
local function takeWhile(s, i, set)
    local start = i
    while set[getChar(s, i)] do
        i = i + 1
    end
    i = i - 1
    return sub(s, start, i), i
end

---Lexes a single token from the current input position
---@param source string
---@param i integer
---@return string token, integer i
local function lexToken(source, i)
    local token
    local c = getChar(source, i)

    -- Skip whitespace
    while whitespace[getChar(source, i)] do
        i = i + 1
    end

    -- Lex token
    if identStarter[c] then
        -- Lex identifier
        -- Note: keywords and identifiers are lexed the same
        token, i = takeWhile(source, i, ident)
    elseif digitStarter[c] then
        -- Lex number
        token, i = takeWhile(source, i, digit)
    elseif c == '0' then
        -- Lex number with base or 0
        if getChar(source, i + 1) == 'x' then
            local _, nextI = takeWhile(source, i + 2, hexDigit)
            token = sub(source, i, nextI - 1)
            i = nextI
        else
            token = "0"
        end
    elseif c == '/' then
        local next = getChar(source, i + 1)
        if next == '/' then
            -- Skip single line comment
        elseif next == '*' then
            -- Skip multi line comment
            -- TODO: take until newline sequence
            return lexToken(source, i)
        elseif next == '=' then
            token = "/="
            i = i + 1
        else
            token = "/"
        end
    elseif c == '+' then
        local next = getChar(source, i + 1)
        if next == '+' then
            token = "++"
            i = i + 1
        elseif next == '=' then
            token = '+='
            i = i + 1
        else
            token = '+'
        end
    elseif c == '-' then
        local next = getChar(source, i + 1)
        if next == '-' then
            token = "--"
            i = i + 1
        elseif next == '=' then
            token = '-='
            i = i + 1
        else
            token = '-'
        end
    elseif operatorsWithEquals[c] then
        token, i = lexOperatorWithEquals(source, i, c)
    elseif c == ':' then
        token = ':'
    end
    i = i + 1
    return token, i
end

---Converts the input source code into a list of tokens, skipping whitespace and comments
---@param source string
---@return string[] tokens
local function tokenize(source)
    local tokens = {}
    local i = 1
    local len = #source
    while i <= len do
        tokens[#tokens+1], i = lexToken(source, i)
    end
    return tokens
end

return tokenize