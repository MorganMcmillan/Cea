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

local operatorsWithEquals = makeCharSet"*&|%!<>="
local singleCharTokens = makeCharSet"()[]{}:,~"

---@class Lexer: class
---@field input string the input source code
---@field pos integer the current input position
local Lexer = require("class"):extend("Lexer")

---@param input string
function Lexer:init(input)
    self.input = input
    self.pos = 1
end

function Lexer:peek()
    return sub(self.input, self.pos, self.pos)
end

function Lexer:next()
    local char = sub(self.input, self.pos, self.pos)
    self.pos = self.pos + 1
    return char
end

---Skips the current character
function Lexer:skip()
    self.pos = self.pos + 1
end

---Takes characters while they are in a set
---@param set { [string]: true } the set of characters
---@return string
function Lexer:takeWhile(set)
    local start = self.pos
    while set[self:peek()] do
        self:skip()
    end
    self.pos = self.pos - 1
    return sub(self.input, start, self.pos)
end

---Lexes a list of tokens
function Lexer:lex()
    local tokens = {}
    while self:notEof() do
        tokens[#tokens+1] = self:lexToken()
    end
    return tokens
end

function Lexer:notEof()
    return self.pos <= #self.input
end

---Lexes a single token
---@return string token
function Lexer:lexToken()
    -- Skip whitespace
    self:takeWhile(whitespace)

    local c = self:peek()

    -- Lex token
    if identStarter[c] then
        -- Lex identifier
        -- Note: keywords and identifiers are lexed the same
        token = self:takeWhile(ident)
    elseif digitStarter[c] then
        -- Lex number
        token = self:takeWhile(digit)
    elseif c == '0' then
        -- Lex number with base or 0
        if self:peek() == 'x' then
            self:skip()
            self:skip()

            local hexDigits = takeWhile(source, i + 2, hexDigit)
            if #hexDigits == 0 then
                error("Expected a hex digit sequence, got empty.")
            end

            return "0x" .. hexDigits
        else
            token = "0"
        end
    elseif c == '"' or c == '\'' then
        -- Lex string
        return self:lexString(c)
    end
    -- Lex punctuation characters

    elseif c == '/' then
        self:skip()
        local next = self:peek()
        if next == '/' then
            -- Skip single line comment
        elseif next == '*' then
            -- Skip multi line comment
            -- TODO: take until newline sequence
            return self:lexToken()
        elseif next == '=' then
            self:skip()
            return "/="
        else
            return "/"
        end
    elseif c == '+' then
        self:skip()
        local next = self:peek()
        if next == '+' then
            self:skip()
            return "++"
        elseif next == '=' then
            self:skip()
            return '+='
        else
            return '+'
        end
    elseif c == '-' then
        self:skip()
        local next = self:peek()
        if next == '-' then
            self:skip()
            return "--"
        elseif next == '=' then
            self:skip()
            return '-='
        else
            return '-'
        end
    elseif c == '.' then
        self:skip()
        if self:peek() == '.' then
            self:skip()
            if self:peek() == '.' then
                self:skip()
                return '...'
            else
                return '..'
            end
        else
            return c
        end
    elseif operatorsWithEquals[c] then
        self:skip()
        if self:peek() == '=' then
            self:skip()
            return c .. '='
        else
            return c
        end
    elseif singleCharTokens[c] then
        self:skip()
        return c
    end
end