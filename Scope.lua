--- @class Scope: class
--- @field parent? Scope the parent scope
--- @field variables table<string, Type> a mapping of variables to their types
--- @field isConstant Set<string> the set of constant variables
--- @field withLevel integer the level of nesting within `with` blocks
--- @field canBreak boolean whether the scope can break from a loop
--- @field canContinue boolean whether the scope can continue from a loop
--- A scope represents all variables and information about the current AST block.
--- Scopes are mostly immuatable
local Scope = require("class"):extend("Scope")

--- @class ScopeOptions
--- @field parent? Scope the parent scope
--- @field canBreak? boolean whether the scope can break from a loop
--- @field canContinue? boolean whether the scope can continue from a loop
--- @field isWithBlock? boolean whether the scope is within a `with` block

--- @param options ScopeOptions the options for the scope
function Scope:init(options)
    self.variables = {}
    self.isConstant = {}
    self.parent = options.parent
    self.canBreak = options.canBreak
    self.canContinue = options.canContinue
    self.withLevel = (self.parent and self.parent.withLevel or 0) + (options.isWithBlock and 1 or 0)
end

function Scope:addVariable(name, type)
    if self.variables[name] then
        error("Variable " .. name .. " already defined")
    end
    self.variables[name] = type
end

function Scope:addConstant(name, type)
    if self.variables[name] then
        error("Variable " .. name .. " already defined")
    end
    self.variables[name] = type
    self.isConstant[name] = true
end

function Scope:getVariableType(name)
    return self.variables[name] or (self.parent and self.parent:getVariableType(name))
end

function Scope:generateWithVar()
    return "__with_" .. self.withLevel
end

function Scope:getWithVar()
    assert(#self.withLevel > 0, "No with vars")
    return self:generateWithVar()
end
