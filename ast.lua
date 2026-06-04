local LuaAst = require("LuaAst")

local Ast = LuaAst.Ast
local expression = LuaAst.expression
local cmb = LuaAst.tokenCombinators
local Deferred = LuaAst.Deferred

local block = cmb.braceBlock

local TypeDeferred = Deferred:create() --[[@as Type]]

local ExpressionDeferred = Deferred:create() --[[@as Expression]]

--- @class WithType: class, Ast
--- @field type Type
--- Used inside functions for pseudo-oop semantics.
--- Equivalent to `with argument { ... }` in Cea.
local WithType = Ast:extend("WithType")

WithType.schema = {
    stater = "with",
    "type",
    TypeDeferred
}

--- @class Parameter: class, Ast
--- @field name string
--- @field type Type
local Parameter = Ast:extend("Parameter")

Parameter.schema = {
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
}

--- @class Variable: class, Ast
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a variable declaration.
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

--- @class Const: class, Ast
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a constant declaration.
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

--- @class Assignment: class, Ast
--- @field name Expression
--- @field operator Token the kind of assignment this is, either plain "=" or operator-assignment ("+=", "-=", etc.)
--- @field value Expression
--- Represents an assignment expression.
--- TODO: optimize parsing by reusing the left expression when parsing this fails.
local Assignment = Ast:extend("Assignment")

local function isAssignable(expr)
    -- Assignable expressions: identifier, dereference, index, member
    return expr.__name == "identifier" or
        expr.__name == "PrefixExpression" and expr.operator == "*" or
        expr.__name == "index" or
        expr.__name == "member"
end

Assignment.schema = {
    "name",
    cmb.verify(ExpressionDeferred, isAssignable),
    "operator",
    cmb.eitherToken {
        "=",
        "+=",
        "-=",
        "*=",
        "/=",
        "%=",
        "&=",
        "|=",
        "^=",
    },
    "value",
    ExpressionDeferred,
}

local StatementDeferred = Deferred:create() --[[@as Statement]]

--- @class Do: class, Ast
--- @field body Statement
local Do = Ast:extend("Do")

Do.schema = {
    starter = "do",
    "body",
    block(StatementDeferred),
}

--- @class ElseIf: class, Ast
--- @field condition Expression
--- @field body Statement
local ElseIf = Ast:extend("ElseIf")

ElseIf.schema = {
    starter = "elseif",
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

--- @class If: class, Ast
--- @field condition Expression
--- @field thenBody Statement
--- @field elseIfs ElseIf[]
--- @field elseBody Statement
local If = Ast:extend("If")

If.schema = {
    starter = "if",
    "condition",
    ExpressionDeferred,
    "thenBody",
    block(StatementDeferred),
    "elseIfs",
    cmb.optional(cmb.repeatedly(ElseIf)),
    "elseBody",
    cmb.ifAfter("else", block(StatementDeferred)),
}

--- Check if this if statement can be used as an expression, meaning it has an else body.
--- @return boolean
function If:isValidExpression()
    return not not self.elseBody
end

--- @class RepeatUntil: class, Ast
--- @field body Statement
--- @field condition Expression
local RepeatUntil = Ast:extend("RepeatUntil")

RepeatUntil.schema = {
    starter = "repeat",
    "body",
    block(StatementDeferred),
    "until",
    ExpressionDeferred,
}

--- @class While: class, Ast
--- @field body Statement
--- @field condition Expression
local While = Ast:extend("While")

While.schema = {
    starter = "while",
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

--- @class ForNumeric: class, Ast
--- @field body Statement
--- @field condition Expression
local ForNumeric = Ast:extend("ForNumeric")

ForNumeric.schema = {
    starter = "for",
    "variable",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
    "start",
    cmb.after("=", ExpressionDeferred),
    "step",
    cmb.after(",", ExpressionDeferred),
    "end",
    cmb.ifAfter(",", ExpressionDeferred),
    "body",
    block(StatementDeferred),
}

--- @class ForIn: class, Ast
--- @field variables Parameter[]
--- @field in Expression[]
--- @field body Statement[]
local ForIn = Ast:extend("ForIn")

ForIn.schema = {
    starter = "for",
    "variables",
    cmb.commaSeparated(Parameter),
    "in",
    cmb.after("=", cmb.commaSeparated(ExpressionDeferred)),
    "body",
    block(StatementDeferred),
}

--- @class Loop: class, Ast
--- @field body Statement[]
local Loop = Ast:extend("Loop")

Loop.schema = {
    starter = "loop",
    "body",
    block(StatementDeferred),
}

--- @class With: class, Ast
--- @field value Expression
--- @field body Statement[]
local With = Ast:extend("With")

With.schema = {
    starter = "with",
    "value",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}


--- @alias FunctionStatement Expression | Variable | Const | Assignment | Do | RepeatUntil | While | ForNumeric | ForIn | Loop | With
local FunctionStatement = cmb.either {
    ExpressionDeferred,
    Variable,
    Const,
    Assignment,
    Do,
    RepeatUntil,
    While,
    ForNumeric,
    ForIn,
    Loop,
    With
}

StatementDeferred:define(FunctionStatement)

--- @class Function: class, Ast
--- @field name string
--- @field params (WithType | Parameter)[]
--- @field returnType Type
--- @field body Statement[]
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
    "returnType",
    cmb.ifAfter(":", TypeDeferred),
    "body",
    block(FunctionStatement),
}

--- @class StructField: class, Ast
--- @field name string
--- @field type Type
local StructField = Ast:extend("StructField")

StructField.schema = {
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
}

--- @class Struct: class, Ast
--- @field fields StructField[]
--- Represents a struct definition.
local Struct = Ast:extend("Struct")

Struct.schema = {
    starter = "struct",
    "name",
    cmb.identifier,
    "fields",
    block(StructField)
}

--- @class EnumField: class, Ast
--- @field name string
--- @field value number
local EnumField = Ast:extend("EnumField")

EnumField.schema = {
    "name",
    cmb.identifier,
    "value",
    cmb.ifAfter("=", cmb.number),
}

--- @class Enum: class, Ast
--- @field fields EnumField[]
--- Represents an enum definition.
local Enum = Ast:extend("Enum")

Enum.schema = {
    starter = "enum",
    "name",
    cmb.identifier,
    "fields",
    block(EnumField)
}

--- @class Union: class, Ast
--- @field fields StructField[]
--- Represents a union definition.
local Union = Ast:extend("Union")

Union.schema = {
    starter = "union",
    "name",
    cmb.identifier,
    "fields",
    block(StructField)
}


--- @class TypeValue: class, Ast
--- @field name string
--- @field value Type
local TypeValue = Ast:extend("TypeValue")

TypeValue.schema = {
    "name",
    cmb.identifier,
    "value",
    cmb.after("=", TypeDeferred)
}

--- @class TypeDefinition: class, Ast
--- @field value TypeValue | Struct | Enum | Union
local TypeDefinition = Ast:extend("TypeDefinition")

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

--- @class UnsignedType: class, Ast
--- @field type Type
local UnsignedType = Ast:extend("UnsignedType")

UnsignedType.schema = {
    starter = "unsigned",
    "type",
    TypeDeferred,
}

--- @class SignedType: class, Ast
--- @field type Type
local SignedType = Ast:extend("SignedType")

SignedType.schema = {
    starter = "signed",
    "type",
    TypeDeferred,
}

--- @class StructType: class, Ast
--- @field name string
local StructType = Ast:extend("StructType")

StructType.schema = {
    starter = "struct",
    "name",
    cmb.identifier,
}

--- @class EnumType: class, Ast
--- @field name string
local EnumType = Ast:extend("EnumType")

EnumType.schema = {
    starter = "enum",
    "name",
    cmb.identifier,
}

--- @class UnionType: class, Ast
--- @field name string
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
} --[[@as Type]]

--- @class Field: Ast
--- @field name string
--- @field value Expression
local Field = Ast:extend("Field")

Field.schema = {
    "name",
    cmb.identifier,
    "value",
    cmb.after("=", ExpressionDeferred),
}

local PrimaryExpression = cmb.either {
    cmb.identifier,
    cmb.string,
    cmb.number,
    cmb.surrounded("(", ExpressionDeferred, ")"),
    cmb.after("[", cmb.commaSeparated(ExpressionDeferred, "]")), -- list
    cmb.after("{", cmb.commaSeparated(Field, "}", true)),        -- struct literal
    If,
}

--- @class AsType: class, Ast
--- @field expression Expression
--- @field type Type
--- Represents casting a value to a different type.
local AsType = Ast:extend("AsType")

AsType.schema = {
    starter = "as",
    "type",
    Type,
}

--- @class FunctionCall: class, Ast
--- @field expression Expression
--- @field args Expression[]
local FunctionCall = Ast:extend("FunctionCall")

FunctionCall.schema = {
    starter = "(",
    "args",
    cmb.parenthesizedList(ExpressionDeferred),
}

--- @class Index: class, Ast
--- @field expression Expression
--- @field index Expression
local Index = Ast:extend("Index")

Index.schema = {
    starter = "[",
    "index",
    cmb.before(ExpressionDeferred, "]"),
}

--- @class Member: class, Ast
--- @field expression Expression
--- @field member string
local Member = Ast:extend("Member")

Member.schema = {
    starter = ".",
    "member",
    cmb.identifier
}

--- @class Member: class, Ast
--- @field expression Expression
--- @field member string
local DerefMember = Ast:extend("DerefMember")

DerefMember.schema = {
    starter = "->",
    "member",
    cmb.identifier
}

--- @class Ternary: class, Ast
--- @field expression Expression the condition
--- @field thenExpression Expression
--- @field elseExpression Expression
--- Represents a ternary expression (condition ? thenExpression : elseExpression).
local Ternary = Ast:extend("Ternary")

function Ternary:new(thenExpression, elseExpression)
    self.thenExpression = thenExpression
    self.elseExpression = elseExpression
end

-- This definitely needs to be tested.
function Ternary:parse(parser, minBindingPower)
    parser:consume("?")
    local thenExpression = ExpressionDeferred:parse(parser)
    parser:consume(":")
    local elseExpression = ExpressionDeferred:parsePrecedence(parser, minBindingPower)
    return Ternary:new(thenExpression, elseExpression)
end

-- TODO: check C operators and their precedences
local Expression = expression {
    literal = PrimaryExpression,
    { { 'or' },                           "binary",             "left" },
    { { 'and' },                          "binary",             "left" },
    { { '|' },                            "binary",             "left" },
    { { '&' },                            "binary",             "left" },
    { { '==', '!=' },                     "binary",             "left" },
    { { '<', '<=', '>', '>=' },           "binary",             "left" },
    { { '^' },                            "binary",             "left" },
    { { '<<', '>>' },                     "binary",             "left" },
    { { '+', '-' },                       "binary",             "left" },
    { { '*', '/', '%' },                  "binary",             "left" },
    { { '+', '-', 'not', '~', "*", "&" }, "prefix",             "right" },
    { { '++', '--' },                     "prefix",             "left" },
    { { '++', '--' },                     "postfix",            "left" },
    { { ':>', ':>>' },                    "binary",             "left" },
    { as = AsType,                        ['('] = FunctionCall, ['['] = Index, ['.'] = Member, ['->'] = DerefMember, },
}

ExpressionDeferred:define(Expression)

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
