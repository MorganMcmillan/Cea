--- @class Writer: class
--- @field buffer string[]
--- @field indent integer the current level of indentation
--- @field indentSting string the string to use as leading whitespace
local Writer = require("class"):extend("Writer")

--- @param indentString? string the whitespace sequence to use for indentation. Defaults to 4 spaces.
function Writer:init(indentString)
    self.buffer = {}
    self.indent = 0
    self.indentString = indentString or "    " -- 4 spaces
end

--- @param scope Scope
--- @param value string | ToC
function Writer:pushOne(scope, value)
    if type(value) == "table" then
        value:toC(self, scope)
    else
        local buffer = self.buffer
        buffer[#buffer + 1] = value --[[@as string]]
    end
end

--- Pushes a string onto the writer.
--- @param scope Scope
--- @param values (string | ToC)[]
function Writer:push(scope, values)
    for i = 1, #values do
        self:pushOne(scope, values[i])
    end
end

--- @param scope Scope
--- @param values (string | ToC)[]
function Writer:commaSeparated(scope, values)
    for i = 1, #values do
        self:pushOne(scope, values[i])
        self:pushOne(scope, ", ")
    end
    self:undo()
end

--- Conditionally pushes values.
--- @param cond any
--- @param values (string | ToC)[]
function Writer:ifPush(scope, cond, values)
    if cond then
        self:push(scope, values)
    end
end

local rep = string.rep

--- Adds a newline
function Writer:newline()
    local buffer = self.buffer
    buffer[#buffer + 1] = "\n"
    buffer[#buffer + 1] = rep(self.indentString, self.indent)
end

--- Adds a newline and decrements the current indentation.
function Writer:newlineIndent()
    self.indent = self.indent + 1
    self:newline()
end

--- Adds a newline and decrements the current indentation.
function Writer:newlineDedent()
    self.indent = self.indent - 1
    self:newline()
end

function Writer:undo()
    local buffer = self.buffer
    buffer[#buffer] = nil
end

local concat = table.concat

function Writer:output()
    return concat(self.buffer)
end
