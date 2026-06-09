--- @class Types
--- @field named table<string, Type | Struct | Enum | Union> the types of named `typedef`
--- @field struct table<string, Struct> the types of named structs
--- @field enum table<string, Enum> the types of named enums
--- @field union table<string, Union> the types of named unions

--- @class Scope: class
--- @field parent? Scope the parent scope
--- @field variables table<string, Type> a mapping of variables to their types
--- @field isConstant Set<string> the set of constant variables
--- @field withLevel integer the level of nesting within `with` blocks
--- @field canBreak boolean whether the scope can break from a loop
--- @field canContinue boolean whether the scope can continue from a loop
--- @field types Types the types of named, struct, enum, and union variables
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
    self.types = (options.parent and options.parent.types) or {
        named = {},
        struct = {},
        enum = {},
        union = {},
    }
end

--- @param name string
--- @param type Type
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

--- @param name string
--- @param type Type | Struct | Enum | Union
function Scope:addNamedType(name, type)
    self.types.named[name] = type
end

--- @param name string
--- @param struct Struct
function Scope:addStruct(name, struct)
    self.types.struct[name] = struct
end

--- @param name string
--- @param enum Enum
function Scope:addEnum(name, enum)
    self.types.enum[name] = enum
end

--- @param name string
--- @param union Union
function Scope:addUnion(name, union)
    self.types.union[name] = union
end

--- Resolves a type into its bare type information
--- @param type Type | Struct | Enum | Union the type name to resolve
--- @return Struct | Enum | Union | nil the resolved type
function Scope:resolveType(type)
    local typeName = type.__name
    -- May happen when called with the resolved value of `self.types.named`
    if typeName == "Struct" or typeName == "Enum" or typeName == "Union" then
        return type --[[@as Struct | Enum | Union]]
    elseif typeName == "CIdentifier" then
        return self:resolveType(self.types.named[type.name])
    elseif typeName == "StructType" then
        return self.types.struct[type.name]
    elseif typeName == "EnumType" then
        return self.types.enum[type.name]
    elseif typeName == "UnionType" then
        return self.types.union[type.name]
    end
    return nil
end

function Scope:getType(name)
    return self.variables[name] or (self.parent and self.parent:getType(name))
end

function Scope:generateWithVar()
    return "__with_" .. self.withLevel
end

function Scope:getWithVar()
    assert(#self.withLevel > 0, "No with vars")
    return self:generateWithVar()
end
