--- @class Scope: class
--- @field parent? Scope the parent scope
--- @field variables table<string, Type> a mapping of variables to their types
--- @field withVars string[]
--- @field canBreak boolean whether the scope can break from a loop
--- @field canContinue boolean whether the scope can continue from a loop
--- A scope represents all variables and information about the current AST block.
--- Scopes are mostly immuatable
local Scope = require("class"):extend("Scope")

function Scope:init(parent, canBreak, canContinue)
    self.parent = parent
    self.canBreak = canBreak
    self.canContinue = canContinue
    self.variables = {}
    self.withVars = {}
end

function Scope:addVariable(name, type)
    if self.variables[name] then
        error("Variable " .. name .. " already defined")
    end
    self.variables[name] = type
end

function Scope:getVariableType(name)
    return self.variables[name] or (self.parent and self.parent:getVariableType(name))
end

--- @param level integer the level of nesting within `with` blocks
function Scope:generateWithVar(level)
    return "__with_" .. level
end

function Scope:getWithVar()
    assert(#self.withVars > 0, "No with vars")
    return self.withVars[#self.withVars]
end
