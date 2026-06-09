local LuaAst = require("LuaAst")

local Ast = LuaAst.Ast
local expression = LuaAst.expression
local cmb = LuaAst.tokenCombinators
local literal = LuaAst.literal
local Deferred = LuaAst.Deferred

local block = cmb.braceBlock

--- @class CIdentifier: Identifier, ToC
local CIdentifier = literal.Identifier:extend("CIdentifier")

--- @class CString: String, ToC
local CString = literal.String:extend("CString")

--- @class CNumber: Number, ToC
local CNumber = literal.Number:extend("CNumber")

local TypeDeferred = Deferred:create() --[[@as Type]]

local ExpressionDeferred = Deferred:create() --[[@as Expression]]

--- @class WithType: class, Ast, ToC
--- @field type Type
--- Used inside functions for pseudo-oop semantics.
--- Equivalent to `with argument { ... }` in Cea.
--- Not converted to C directly, rather, is used from anywhere a parameter is expected
local WithType = Ast:extend("WithType")

WithType.starter = "with"

WithType.schema = {
    "type",
    TypeDeferred
}

local function generateWithVar(scope)
    return "__with_" .. scope
end

function WithType:toC(writer, scope)
    writer:push {
        self.type,
        " ",
        generateWithVar(0)
    }
end

--- @class Parameter: class, Ast, ToC
--- @field name string
--- @field type Type
local Parameter = Ast:extend("Parameter")

Parameter.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
}

function Parameter:toC(writer)
    writer:push {
        self.type,
        " ",
        self.name
    }
end

--- @class Variable: class, Ast, ToC
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a variable declaration.
local Variable = Ast:extend("Variable")

Variable.starter = "let"

Variable.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.ifAfter("=", ExpressionDeferred),
}

function Variable:toC(writer)
    writer:push {
        self.type,
        " ",
        self.name
    }
    writer:ifPush(self.value, {
        " = ",
        self.value
    })
    writer:newline()
end

--- @class Const: class, Ast, ToC
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a constant declaration.
local Const = Ast:extend("Const")

Const.starter = "const"

Const.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.after("=", ExpressionDeferred),
}

-- Note: push will not work if all options do not implement `toC`
-- Perhaps I will need a way to create new identifier classes, among others

--- @param writer Writer
function Const:toC(writer)
    writer:push {
        "const ",
        self.type,
        " ",
        self.name,
        " = ",
        self.value
    }
    writer:newline()
end

--- @class Assignment: class, Ast, ToC
--- @field name Expression
--- @field operator string the kind of assignment this is, either plain "=" or operator-assignment ("+=", "-=", etc.)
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

--- @param writer Writer
function Assignment:toC(writer)
    writer:push {
        self.name,
        " ",
        self.operator,
        " ",
        self.value,
    }
    writer:newline()
end

local StatementDeferred = Deferred:create() --[[@as Statement]]

--- @class Do: Ast, ToC
--- @field body FunctionStatement[]
local Do = Ast:extend("Do")

Do.starter = "do"

Do.schema = {
    "body",
    block(StatementDeferred),
}

--- Indents, writes all items in the array, then dedents.
--- Used mainly for outputting blocks.
--- @param writer Writer
--- @param array ToC[]
local function arrayToC(writer, array)
    writer:newlineIndent()
    for i = 1, #array do
        array[i]:toC(writer)
    end
    writer:newlineDedent()
end

function Do:toC(writer)
    writer:push { "do {" }
    arrayToC(writer, self.body)
    writer:push { "} while (0);" }
    writer:newline()
end

--- @class ElseIf: class, Ast, ToC
--- @field condition Expression
--- @field body FunctionStatement
local ElseIf = Ast:extend("ElseIf")

ElseIf.starter = "elseif"

ElseIf.schema = {
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

function ElseIf:toC(writer)
    writer:push {
        " else if (",
        self.condition,
        ") {"
    }
    arrayToC(writer, self.body)
    writer:push { "}" }
end

--- @class Ternary: class, Ast, ToC
--- @field expression Expression the condition
--- @field thenExpression Expression
--- @field elseExpression Expression
--- Represents a ternary expression (condition ? thenExpression : elseExpression).
local Ternary = Ast:extend("Ternary")

function Ternary:init(thenExpression, elseExpression)
    self.thenExpression = thenExpression
    self.elseExpression = elseExpression
end

-- This definitely needs to be tested.
function Ternary:parse(parser, minBindingPower)
    parser:consume("?")
    local thenExpression = ExpressionDeferred.inner:parse(parser)
    parser:consume(":")
    local elseExpression = (ExpressionDeferred.inner --[[@as Expression]]):parsePrecedence(parser, minBindingPower)
    return Ternary:new(thenExpression, elseExpression)
end

--- @class If: Ast, ToC
--- @field condition Expression
--- @field thenBody FunctionStatement
--- @field elseIfs ElseIf[]
--- @field elseBody FunctionStatement
local If = Ast:extend("If")

If.starter = "if"

If.schema = {
    "condition",
    ExpressionDeferred,
    "thenBody",
    block(StatementDeferred),
    "elseIfs",
    cmb.repeatedly(ElseIf),
    "elseBody",
    cmb.ifAfter("else", block(StatementDeferred)),
}

--- Check if this if statement can be used as an expression, meaning it has an else body.
--- @return boolean
function If:isValidExpression()
    return not not self.elseBody
end

local function isExpression(node)
    local name = node.__name
    return name == "PrefixExpression" or name == "BinaryExpression" or name == "PostfixExpression"
        or name == "FunctionCall" or name == "Index" or name == "Member" or name == "DerefMember"
        or (name == "If" and node:isValidExpression())
end

function If:isTernaryEquiv()
    return #self.elseIfs == 0 and
        #self.thenBody == 1 and isExpression(self.thenBody[1]) and
        self.elseBody and #self.elseBody == 1 and isExpression(self.elseBody[1])
end

function If:asTernary()
    if not self:isTernaryEquiv() then
        return
    end

    local ternary = Ternary:new(self.thenBody[1], self.elseBody)
    ternary.expression = self.condition
    return ternary
end

function If:toC(writer)
    writer:push {
        "if (",
        self.condition,
        ") {"
    }
    arrayToC(writer, self.thenBody)
    writer:push({ "}" })

    arrayToC(writer, self.elseIfs)

    if self.elseBody then
        writer:push { "} else {" }
        arrayToC(writer, self.elseBody)
        writer:push { "}" }
    end
    writer:newline()
end

--- @class RepeatUntil: class, Ast, ToC
--- @field body Statement
--- @field condition Expression
local RepeatUntil = Ast:extend("RepeatUntil")

RepeatUntil.starter = "repeat"

RepeatUntil.schema = {
    "body",
    block(StatementDeferred),
    "condition",
    ExpressionDeferred,
}

function RepeatUntil:toC(writer)
    writer:push { "do {" }
    arrayToC(writer, self.body)
    writer:push {
        "} while (!",
        self.condition,
        ");"
    }
    writer:newline()
end

--- @class While: class, Ast, ToC
--- @field body Statement
--- @field condition Expression
local While = Ast:extend("While")

While.starter = "while"

While.schema = {
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

function While:toC(writer)
    writer:push {
        "while (",
        self.condition,
        ") {"
    }
    arrayToC(writer, self.body)
    writer:push { "}" }
    writer:newline()
end

-- TODO: fix `either` to correctly parse options with the same starter

--- @class ForNumeric: Ast, ToC
--- @field variable CIdentifier
--- @field type Type
--- @field first Expression
--- @field last Expression
--- @field step? Expression
--- @field body Body
local ForNumeric = Ast:extend("ForNumeric")

ForNumeric.schema = {
    "variable",
    cmb.after("for", CIdentifier),
    "type",
    cmb.after(":", TypeDeferred),
    "first",
    cmb.after("=", ExpressionDeferred),
    "last",
    cmb.after(",", ExpressionDeferred),
    "step",
    cmb.ifAfter(",", ExpressionDeferred),
    "body",
    block(StatementDeferred),
}

function ForNumeric:toC(writer)
    writer:push {
        "for (",
        self.type,
        " ",
        self.variable,
        " = ",
        self.first,
        "; ",
        self.variable,
        " < ",
        self.last,
        "; "
    }

    if self.step then
        writer:push {
            self.variable,
            " += ",
            self.step
        }
    else
        writer:push {
            self.variable,
            "++"
        }
    end

    writer:push { ") {" }
    arrayToC(writer, self.body)
    writer:push { "}" }
    writer:newline()
end

--- @class ForIn: class, Ast, ToC
--- @field variables Parameter[]
--- @field inExpressions Expression[]
--- @field body Statement[]
local ForIn = Ast:extend("ForIn")

ForIn.schema = {
    "variables",
    cmb.after("for", cmb.commaSeparated(Parameter)),
    "inExpressions",
    cmb.after("=", cmb.commaSeparated(ExpressionDeferred)),
    "body",
    block(StatementDeferred),
}

function ForIn:toC(writer)
    local loopVariable = self.variables[1]
    writer:push {
        "for (",
        loopVariable,
        " = 0; ",
        loopVariable.name,
        " < ",
        self.inExpressions[1],
        "; ",
        loopVariable.name,
        "++) {"
    }

    -- For loop variables are assinged inside the body
    writer:newlineIndent()
    for i = 2, #self.variables do
        local variable, inExpression = self.variables[i], self.inExpressions[i]
        assert(variable, "Expected there to be as many variables as expressions.")
        assert(inExpression, "Expected there to be as many expressions as variables.")

        writer:push {
            variable,
            " = ",
            inExpression,
            "[",
            loopVariable.name,
            "];"
        }
        writer:newline()
    end

    writer:push(self.body)
    writer:newlineDedent()
    writer:push { "}" }
    writer:newline()
end

--- @class Loop: class, Ast, ToC
--- @field body Statement[]
local Loop = Ast:extend("Loop")

Loop.starter = "loop"

Loop.schema = {
    "body",
    block(StatementDeferred),
}

function Loop:toC(writer)
    writer:push { "for (;;) {" }
    arrayToC(writer, self.body)
    writer:push { "}" }
    writer:newline()
end

--- @class With: Ast, ToC
--- @field value Expression
--- @field body FunctionStatement[]
local With = Ast:extend("With")

With.starter = "with"

With.schema = {
    "value",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

-- TODO: figure out how to pass variable info

function With:getExpressionType()
    -- TODO: scope, variable and type information is going to have to be passed down the AST.
    return "auto"
end

--- @param nesting? integer the level of nested "with" blocks
function With:toC(writer, nesting)
    nesting = nesting or 1
    writer:push { "do {" }
    writer:newlineIndent()

    writer:push {
        self:getExpressionType(),
        " ",
        generateWithVar(nesting),
        " = ",
        self.value
    }

    for i, stmt in ipairs(self.body) do
        ---@diagnostic disable-next-line: param-type-mismatch
        stmt:toC(writer, nesting)
    end

    writer:newlineDedent()
    writer:push { "} " }
    writer:newline()
end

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

--- @class Function: class, Ast, ToC
--- @field name string
--- @field params (WithType | Parameter)[]
--- @field returnType Type
--- @field body Statement[]
local Function = Ast:extend("Function")

Function.starter = "fn"

Function.schema = {
    "name",
    CIdentifier,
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

function Function:toC(writer)
    writer:push {
        self.returnType or "void",
        " ",
        self.name,
        "("
    }
    writer:commaSeparated(self.params)
    writer:push { ") {" }
    arrayToC(writer, self.body)
    writer:push { "}" }
    writer:newline()
end

--- @class StructField: class, Ast, ToC
--- @field name string
--- @field type Type
local StructField = Ast:extend("StructField")

StructField.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
}

function StructField:toC(writer)
    writer:push {
        self.type,
        " ",
        self.name,
        ";"
    }
    writer:newline()
end

--- @class Struct: class, Ast, ToC
--- @field fields StructField[]
--- Represents a struct definition.
local Struct = Ast:extend("Struct")

Struct.starter = "struct"

Struct.schema = {
    "name",
    CIdentifier,
    "fields",
    block(StructField)
}

function Struct:toC(writer)
    writer:push {
        "struct ",
        self.name,
        " {"
    }
    arrayToC(writer, self.fields)
    writer:push { "}" }
    writer:newline()
end

--- @class EnumField: class, Ast, ToC
--- @field name CIdentifier
--- @field value CNumber
local EnumField = Ast:extend("EnumField")

EnumField.schema = {
    "name",
    CIdentifier,
    "value",
    cmb.ifAfter("=", CNumber),
}

function EnumField:toC(writer)
    writer:push { self.name }
    if self.value then
        writer:push {
            " = ",
            self.value
        }
    end
end

--- @class Enum: Ast, ToC
--- @field fields EnumField[]
--- Represents an enum definition.
local Enum = Ast:extend("Enum")

Enum.starter = "enum"

Enum.schema = {
    "name",
    CIdentifier,
    "fields",
    block(EnumField)
}

function Enum:toC(writer)
    writer:push {
        "enum ",
        self.name,
        " {"
    }

    writer:newlineIndent()
    local fields = self.fields
    for i = 1, #fields do
        local field = fields[i]
        writer:push {
            field,
            ","
        }
        writer:newline()
    end
    writer:undo() -- remove last comma
    writer:newlineDedent()
    writer:push { "}" }
    writer:newline()
end

--- @class Union: class, Ast, ToC
--- @field fields StructField[]
--- Represents a union definition.
local Union = Ast:extend("Union")

Union.starter = "union"

Union.schema = {
    "name",
    CIdentifier,
    "fields",
    block(StructField)
}

function Union:toC(writer)
    writer:push {
        "union ",
        self.name,
        " {"
    }

    arrayToC(writer, self.fields)
    writer:push { "}" }
    writer:newline()
end

--- @class TypeValue: class, Ast, ToC
--- @field name string
--- @field value Type
local TypeValue = Ast:extend("TypeValue")

TypeValue.schema = {
    "name",
    CIdentifier,
    "value",
    cmb.after("=", TypeDeferred)
}

--- @class TypeDefinition: class, Ast, ToC
--- @field value TypeValue | Struct | Enum | Union
local TypeDefinition = Ast:extend("TypeDefinition")

TypeDefinition.starter = "type"

TypeDefinition.schema = {
    "value",
    cmb.either {
        TypeValue,
        Struct,
        Enum,
        Union,
    },
}

function TypeDefinition:toC(writer)
    writer:push { "typedef " }

    local typeValue = self.value
    local typeName = typeValue.__name
    if typeName == "typeValue" then
        writer:push {
            typeValue.value,
            " ",
            typeValue.name,
            ";"
        }
    elseif typeName == "Struct" then
        writer:push { "struct {" }
        arrayToC(writer, typeValue.fields)
        writer:push {
            "} ",
            typeValue.name,
            ";"
        }
    elseif typeName == "Enum" then
        writer:push { "enum {" }
        writer:newlineIndent()

        local fields = typeValue.fields
        for i = 1, #fields do
            local field = fields[i]
            writer:push {
                field,
                ","
            }
            writer:newline()
        end

        writer:newlineDedent()
        writer:push {
            "} ",
            typeValue.name,
            ";"
        }
    elseif typeName == "Union" then
        writer:push { "union {" }
        arrayToC(writer, typeValue.fields)
        writer:push {
            "} ",
            typeValue.name,
            ";"
        }
    else
        error("Expected valid typedef type, got " .. typeName .. ".")
    end
    writer:newline()
end

-- Types

--- @class UnsignedType: class, Ast, ToC
--- @field type Type
local UnsignedType = Ast:extend("UnsignedType")

UnsignedType.starter = "unsigned"

UnsignedType.schema = {
    "type",
    TypeDeferred,
}

function UnsignedType:toC(writer)
    writer:push {
        "unsigned ",
        self.type
    }
end

--- @class SignedType: class, Ast, ToC
--- @field type Type
local SignedType = Ast:extend("SignedType")

SignedType.starter = "signed"

SignedType.schema = {
    "type",
    TypeDeferred,
}

function SignedType:toC(writer)
    writer:push {
        "signed ",
        self.type
    }
end

--- @class StructType: class, Ast, ToC
--- @field name string
local StructType = Ast:extend("StructType")

StructType.starter = "struct"

StructType.schema = {
    "name",
    CIdentifier,
}

function StructType:toC(writer)
    writer:push {
        "struct ",
        self.name
    }
end

--- @class EnumType: class, Ast, ToC
--- @field name string
local EnumType = Ast:extend("EnumType")

EnumType.starter = "enum"

EnumType.schema = {
    "name",
    CIdentifier,
}

function EnumType:toC(writer)
    writer:push {
        "enum ",
        self.name
    }
end

--- @class UnionType: class, Ast, ToC
--- @field name string
local UnionType = Ast:extend("UnionType")

UnionType.starter = "union"

UnionType.schema = {
    "name",
    CIdentifier,
}

function UnionType:toC(writer)
    writer:push {
        "union ",
        self.name
    }
end

--- @class PointerType: class, Ast, ToC
--- @field type Type
local PointerType = Ast:extend("PointerType")

PointerType.starter = "*"

PointerType.schema = {
    "type",
    TypeDeferred,
}

function PointerType:toC(writer)
    writer:push {
        self.type,
        "*"
    }
end

--- @alias Type UnsignedType | SignedType | StructType | EnumType | UnionType | PointerType | CIdentifier
local Type = cmb.either {
    UnsignedType,
    SignedType,
    StructType,
    EnumType,
    UnionType,
    PointerType,
    CIdentifier,
}

---@diagnostic disable-next-line: undefined-field
TypeDeferred:define(Type)

--- @class Field: Ast, ToC
--- @field name string
--- @field value Expression
local Field = Ast:extend("Field")

Field.schema = {
    "name",
    CIdentifier,
    "value",
    cmb.after("=", ExpressionDeferred),
}

function Field:toC(writer)
    writer:push {
        ".",
        self.name,
        " = ",
        self.value
    }
end

--- @class Parenthesized: class, Ast, ToC
--- @field inner Expression
local Parenthesized = Ast:extend("Parenthesized")

Parenthesized.starter = "("

Parenthesized.schema = {
    "inner",
    cmb.before(ExpressionDeferred, ")")
}

function Parenthesized:toC(writer)
    writer:push {
        "(",
        self.inner,
        ")"
    }
end

--- @class List: class, Ast, ToC
--- @field values Expression[]
local List = Ast:extend("List")

List.starter = "["

List.schema = {
    "values",
    cmb.commaSeparated(ExpressionDeferred, "]")
}

function List:toC(writer)
    writer:push { "{ " }

    local values = self.values
    for i = 1, #values do
        local value = values[i]
        writer:push {
            value,
            ", "
        }
    end
    writer:undo() -- remove last comma
    writer:push { " }" }
end

--- @class StructLiteral: class, Ast, ToC
--- @field fields Field[]
local StructLiteral = Ast:extend("StructLiteral")

StructLiteral.starter = "{"

StructLiteral.schema = {
    "fields",
    cmb.commaSeparated(Field, "}", true)
}

function StructLiteral:toC(writer)
    writer:push { "{ " }

    local fields = self.fields
    for i = 1, #fields do
        local field = fields[i]
        writer:push {
            field,
            ", "
        }
    end
    writer:undo() -- remove last comma
    writer:push { " }" }
end

local PrimaryExpression = cmb.either {
    CIdentifier,
    CString,
    CNumber,
    Parenthesized,
    List,
    StructLiteral,
    If,
}

--- @class AsType: class, Ast, ToC
--- @field expression Expression
--- @field type Type
--- Represents casting a value to a different type.
local AsType = Ast:extend("AsType")

AsType.starter = "as"

AsType.schema = {
    "type",
    Type,
}

function AsType:toC(writer)
    writer:push {
        "((",
        self.type,
        ") ",
        self.expression,
        ")"
    }
end

--- @class FunctionCall: class, Ast, ToC
--- @field expression Expression
--- @field args Expression[]
local FunctionCall = Ast:extend("FunctionCall")

FunctionCall.starter = "("

FunctionCall.schema = {
    "args",
    cmb.parenthesizedList(ExpressionDeferred),
}

function FunctionCall:toC(writer)
    writer:push {
        self.expression,
        "("
    }
    writer:commaSeparated(self.args)
    writer:pushOne(")")
end

--- Clones this function call.
--- @return FunctionCall
function FunctionCall:clone()
    local args = {}
    for i, arg in ipairs(self.args) do
        args[i] = arg
    end

    return FunctionCall:create {
        expression = self.expression,
        args = args,
    }
end

--- @class Index: class, Ast, ToC
--- @field expression Expression
--- @field index Expression
local Index = Ast:extend("Index")

Index.starter = "["

Index.schema = {
    "index",
    cmb.before(ExpressionDeferred, "]"),
}

function Index:toC(writer)
    writer:push {
        self.expression,
        "[",
        self.index,
        "]"
    }
end

--- @class Member: class, Ast, ToC
--- @field expression Expression
--- @field member string
local Member = Ast:extend("Member")

Member.starter = "."

Member.schema = {
    "member",
    CIdentifier
}

function Member:toC(writer)
    writer:push {
        self.expression,
        ".",
        self.member
    }
end

--- @class DerefMember: class, Ast, ToC
--- @field expression Expression
--- @field member string
local DerefMember = Ast:extend("DerefMember")

DerefMember.starter = "->"

DerefMember.schema = {
    "member",
    CIdentifier
}

function DerefMember:toC(writer)
    writer:push {
        self.expression,
        "->",
        self.member
    }
end

-- TODO: check C operators and their precedences
local Expression, PrefixExpression, BinaryExpression, PostfixExpression = expression {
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
    { { '.' },                            "prefix",             "left" }, -- Used for `with` blocks
    { as = AsType,                        ['('] = FunctionCall, ['['] = Index, ['.'] = Member, ['->'] = DerefMember, },
}

ExpressionDeferred:define(Expression)

--- @class PrefixExpression: class, Ast, ToC

--- @class BinaryExpression: class, Ast, ToC

--- @class PostfixExpression: class, Ast, ToC

function PrefixExpression:toC(writer)
    local operator = self.operator
    if operator == "not" then
        operator = "!"
    end

    writer:push {
        operator,
        self.operand
    }
end

function BinaryExpression:toC(writer)
    local operator = self.operator
    if operator == ":>" then
        assert(self.right.__name == "FunctionCall", "Expected right side to be a FunctionCall when using :> operator")
        -- Push left side into first argument of function call
        local functionCall = (self.right --[[@as FunctionCall]]):clone()
        table.insert(functionCall.args, 1, self.left)
        functionCall:toC(writer)
        return
    elseif operator == ":>>" then
        assert(self.right.__name == "FunctionCall", "Expected right side to be a FunctionCall when using :>> operator")
        -- Push left side into last argument of function call
        local functionCall = (self.right --[[@as FunctionCall]]):clone()
        table.insert(functionCall.args, self.left)
        functionCall:toC(writer)
        return
    elseif operator == "and" then
        operator = "&&"
    elseif operator == "or" then
        operator = "||"
    end

    writer:push {
        self.left,
        " ",
        operator,
        " ",
        self.right,
    }
end

function PostfixExpression:toC(writer)
    writer:push {
        self.operand,
        self.operator
    }
end

-- TODO: maybe just move preprocessor directives into separate logic that correctly inserts them before converting Ast nodes

local TopLevelStatement = cmb.errContext(cmb.either {
    Function,
    TypeDefinition,
    Struct,
    Enum,
    Union,
    Variable,
}, "Failed to parse top level statement.")

local TopLevel = cmb.repeatedUntil(TopLevelStatement, cmb.eof)

return {
    TopLevel = TopLevel,
    TopLevelStatement = TopLevelStatement,
    Expression = Expression,
    Function = Function,
    FunctionCall = FunctionCall,
    TypeDefinition = TypeDefinition,
    Struct = Struct,
    Enum = Enum,
    Union = Union,
}
