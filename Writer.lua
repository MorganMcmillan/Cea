--- @class Writer
--- @field buffer string[]
--- @field indent integer the current level of indentation
local Writer = require("class"):extend("Writer")

--- @param methodName fun(Writer) the method name to be called when a class is pushed.
--- @param indentString? string the whitespace sequence to use for indentation. Defaults to 4 spaces.
function Writer:init(methodName, indentString)
  self.buffer = {}
  self.indent = 0
  self.indentString = indentString or "    " -- 4 spaces
end

--- Pushes a string onto the writer.
--- @param values (string | table)[]
function Writer:push(values)
  local buffer = self.buffer
  for i = 1, #values do
    local value = values[i]
    if type(value) == "table" then
      value[self.methodName](value, self)
    else
      buffer[#buffer + 1] = str
    end
  end
end

--- Conditionally pushes values.
--- @param cond boolean
--- @param values (string | table)[]
function Writer:ifPush(cond, values)
  if cond then
    self:push(values)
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
