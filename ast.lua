local LuaAst = require("LuaAst")

local Ast = LuaAst.Ast
local expression = LuaAst.expression
local cmb = LuaAst.tokenCombinators
local Deferred = LuaAst.Deferred

local block = cmb.braceBlock

local TypeDeferred = Deferred:create() --[[@as Type]]

local ExpressionDeferred = Deferred:create() --[[@as Expression]]

local WithType = Ast:extend("WithType")

WithType.schema = {
    stater = "with",
    "type",
    TypeDeferred
}

local Parameter = Ast:extend("Parameter")

Parameter.schema = {
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
}

local Variable = Ast:extend("Variable")

Variable.schema = {
    starter = "let",
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.ifAfter("=", ExpressionDeferred),
}

local Const = Ast:extend("Const")

Const.schema = {
    starter = "const",
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.after("=", ExpressionDeferred),
}

local Assignment = Ast:extend("Assignment")

local function isAssignable(expr)
    -- Assignable expressions: identifier, dereference, index, member
    return expr.name == "identifier" or
        expr.name == "PrefixExpression" and expr.operator == "*" or
        expr.name == "index" or
        expr.name == "member"
end

Assignment.schema = {
    "name",
    cmb.verify(ExpressionDeferred, isAssignable),
    "value",
    cmb.after("=", ExpressionDeferred),
}

local FunctionStatement = cmb.either {
    ExpressionDeferred,
    Variable,
    Const,
    Assignment,
}

local Function = Ast:extend("Function")

Function.schema = {
    starter = "fn",
    "name",
    cmb.identifier,
    "params",
    cmb.parenthesizedList(cmb.either {
        WithType,
        Parameter,
    }),
    "block"
    block(FunctionStatement),
}


local Struct = Ast:extend("Struct")

local Enum = Ast:extend("Enum")

local Union = Ast:extend("Union")

local TypeDefinition = Ast:extend("TypeDefinition")

local TypeValue = Ast:extend("TypeValue")

TypeValue.schema = {
    "name",
    cmb.identifier,
    "value",
    cmb.after("=", TypeDeferred)
}

TypeDefinition.schema = {
    starter = "type",
    "value",
    cmb.either {
        TypeValue,
        Struct,
        Enum,
        Union,
    },
}

-- Types

local UnsignedType = Ast:extend("UnsignedType")

UnsignedType.schema = {
    starter = "unsigned",
    "type",
    TypeDeferred,
}

local SignedType = Ast:extend("SignedType")

SignedType.schema = {
    starter = "signed",
    "type",
    TypeDeferred,
}

local StructType = Ast:extend("StructType")

StructType.schema = {
    starter = "struct",
    "name",
    cmb.identifier,
}

local EnumType = Ast:extend("EnumType")

EnumType.schema = {
    starter = "enum",
    "name",
    cmb.identifier,
}

local UnionType = Ast:extend("UnionType")

UnionType.schema = {
    starter = "union",
    "name",
    cmb.identifier,
}

--- @class Type: Ast
local Type = cmb.either {
    UnsignedType,
    SignedType,
    StructType,
    EnumType,
    UnionType,
    cmb.identifier
}

local PrimaryExpression = cmb.either {
    cmb.identifier,
    cmb.string,
    cmb.number,
    cmb.surrounded("(", ExpressionDeferred, ")"),
    cmb.after("{", cmb.commaSeparated(ExpressionDeferred, "]")), -- list
    cmb.after("{", cmb.commaSeparated(Field, "}", true)),        -- struct literal
}

local Expression = expression {
    literal = PrimaryExpression,
    { { 'or' },                             "binary",      "left" },
    { { 'and' },                            "binary",      "left" },
    { { '==', '~=', '<', '<=', '>', '>=' }, "binary",      "left" },
    { { '|' },                              "binary",      "left" },
    { { '&' },                              "binary",      "left" },
    { { '<<', '>>' },                       "binary",      "left" },
    { { '..' },                             "binary",      "right" },
    { { '+', '-' },                         "binary",      "left" },
    { { '*', '/', '%' },                    "binary",      "left" },
    { { '-', '#' },                         "prefix",      "left" },
    { { '^' },                              "binary",      "right" },
    { ['('] = FunctionCall,                 ['['] = Index, ['.'] = Member },
}

local PreprocessorSequence = cmb.either {
    Define,
    Include,
    IfDef,
    Ifndef,
    Else,
    EndIf,
    Error,
    Pragma,
}

local TopLevelStatement = cmb.either {
    Function,
    TypeDefinition,
    Struct,
    Enum,
    Union,
    Variable,
    PreprocessorSequence,
}

local TopLevel = cmb.repeatedUntil(TopLevelStatement, cmb.eof)

return TopLevel
