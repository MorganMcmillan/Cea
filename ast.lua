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
--- Not converted to C directly, rather, is used from anywhere a parameter is expected
local WithType = Ast:extend("WithType")

WithType.starter = "with"

WithType.schema = {
    "type",
    TypeDeferred
}

function WithType:toC(writer, scope)
    writer:push{
        self.type,
        " ",
        generateWithVar(0)
    }
end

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

function Parameter:toC(writer)
    writer:push{
        self.type:toC(),
        " ",
        self.name
    }
end

--- @class Variable: class, Ast
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a variable declaration.
local Variable = Ast:extend("Variable")

Variable.starter = "let"

Variable.schema = {
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.ifAfter("=", ExpressionDeferred),
}

function Variable:toC(writer)
    writer:push{
        self.type,
        " ",
        self.name.value
    }
    writer:ifPush(self.value, {
        " = ",
        self.value
    })
    writer:newline()
end

--- @class Const: class, Ast
--- @field name string
--- @field type Type
--- @field value Expression
--- Represents a constant declaration.
local Const = Ast:extend("Const")

Const.starter = "const"

Const.schema = {
    "name",
    cmb.identifier,
    "type",
    cmb.after(":", TypeDeferred),
    "value",
    cmb.after("=", ExpressionDeferred),
}

-- Note: push will not work if all options do not implement `toC`
-- Perhaps I will need a way to create new identifier classes, among others

--- @param writer Writer
function Const:toC(writer)
    writer:push{
        "const ",
        self.type,
        " ",
        self.name.value,
        " = ",
        self.value
    }
    writer:newline()
end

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

--- @param writer Writer
function Assignment:toC(writer)
    writer:push{
        self.name,
        " ",
        self.operator,
        " ",
        self.value,
    }
    writer:newline()
end

local StatementDeferred = Deferred:create() --[[@as Statement]]

--- @class Do: class, Ast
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
--- @param array { toC: fun(Writer) }[]
local function arrayToC(writer, array)
    writer:newlineIndent()
    for i = 1, #array do
        array[i]:toC(writer)
    end
    writer:newlineDendent()
end

function Do:toC(writer)
    writer:push{"do {"}
    arrayToC(writer, self.body)
    writer:push{"} while (0);"}
    writer:newline()
end

--- @class ElseIf: class, Ast
--- @field condition Expression
--- @field body Statement
local ElseIf = Ast:extend("ElseIf")

ElseIf.starter = "elseif"

ElseIf.schema = {
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

function ElseIf:toC(writer)
    writer:push{
        " else if (",
        self.condition,
        ") {"
    }
    arrayToC(writer, self.body)
    writer:push{ "}" }
end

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

--- @class If: class, Ast
--- @field condition Expression
--- @field thenBody Statement
--- @field elseIfs ElseIf[]
--- @field elseBody Statement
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
        writer:push{ "} else {"}
        arrayToC(writer, self.elseBody)
        writer:push{ "}" }
    end
    writer:newline()
end

--- @class RepeatUntil: class, Ast
--- @field body Statement
--- @field condition Expression
local RepeatUntil = Ast:extend("RepeatUntil")

RepeatUntil.starter = "repeat"

RepeatUntil.schema = {
    "body",
    block(StatementDeferred),
    "until",
    ExpressionDeferred,
}

function RepeatUntil:toC(writer)
    writer:push{"do {"}
    arrayToC(writer, self.body)
    writer:push{
      "} while (!",
      self.until,
      ");"
    }
    writer:newline()
end


--- @class While: class, Ast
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
    writer:push{
      "while (",
      self.condition,
      ") {"
   }
    arrayToC(writer, self.body)
    writer:push{"}"}
    writer:newline()
end

-- TODO: fix `either` to correctly parse options with the same starter

--- @class ForNumeric: class, Ast
--- @field body Statement
--- @field condition Expression
local ForNumeric = Ast:extend("ForNumeric")

ForNumeric.schema = {
    "variable",
    cmb.after("for", cmb.identifier),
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
    writer:push{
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
      writer:push{
        self.variable,
        " += ",
        self.step
      }
    else
      writer:push{
        self.variable,
        "++"
      }
    end

    writer:push{") {"}
    arrayToC(writer, self.body)
    writer:push{"}"}
    writer:newline()
end

--- @class ForIn: class, Ast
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
    writer:push{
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
        
        writer:push{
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
    writer:newlineDendent()
    writer:push{ "}" }
    writer:newline()
end

--- @class Loop: class, Ast
--- @field body Statement[]
local Loop = Ast:extend("Loop")

Loop.starter = "loop"

Loop.schema = {
    "body",
    block(StatementDeferred),
}

function Loop:toC(writer)
    writer:push{ "for (;;) {" }
    arrayToC(writer, self.body)
    writer:push{ "}" }
    writer:newline()
end

--- @class With: class, Ast
--- @field value Expression
--- @field body Statement[]
local With = Ast:extend("With")

With.starter = "with"

With.schema = {
    "value",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

-- TODO: figurr out how to pass variable info

--- @param nesting? integer the level of nested "with" blocks
function With:toC(writer, nesting)
    nesting = nesting or 1
    writer:push{ "do {" }
    writer:newlineIndent()

    self:defineWithVar(writer, nesting)

    for i, stmt in ipairs(self.body) do
        stmt:toC(writer, nesting)
    end

    writer:newlineDendent()
    writer:push{ "} "}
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

--- @class Function: class, Ast
--- @field name string
--- @field params (WithType | Parameter)[]
--- @field returnType Type
--- @field body Statement[]
local Function = Ast:extend("Function")

Function.starter = "fn"

Function.schema = {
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

function Function:toC(writer)
    writer:push{
        self.returnType or "void",
        " ",
        self.name,
        "("
    }
    writer:commaSeparated(self.params)
    writer:push{ ") {" }
    arrayToC(writer, self.body)
    writer:push{ "}" }
    writer:newline()
end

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

function StructField:toC(writer)
    writer:push{
        self.type,
        " ",
        self.name,
        ";"
    }
    writer:newline()
end

--- @class Struct: class, Ast
--- @field fields StructField[]
--- Represents a struct definition.
local Struct = Ast:extend("Struct")

Struct.starter = "struct"

Struct.schema = {
    "name",
    cmb.identifier,
    "fields",
    block(StructField)
}

function Struct:toC(writer)
    writer:push{
        "struct ",
        self.name,
        " {"
    }
    arrayToC(writer, self.fields)
    writer:push{ "}" }
    writer:newline()
end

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

Enum.starter = "enum"

Enum.schema = {
    "name",
    cmb.identifier,
    "fields",
    block(EnumField)
}

--- @class Union: class, Ast
--- @field fields StructField[]
--- Represents a union definition.
local Union = Ast:extend("Union")

Union.starter = "union"

Union.schema = {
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

-- Types

--- @class UnsignedType: class, Ast
--- @field type Type
local UnsignedType = Ast:extend("UnsignedType")

UnsignedType.starter = "unsigned"

UnsignedType.schema = {
    "type",
    TypeDeferred,
}

--- @class SignedType: class, Ast
--- @field type Type
local SignedType = Ast:extend("SignedType")

SignedType.starter = "signed"

SignedType.schema = {
    "type",
    TypeDeferred,
}

--- @class StructType: class, Ast
--- @field name string
local StructType = Ast:extend("StructType")

StructType.starter = "struct"

StructType.schema = {
    "name",
    cmb.identifier,
}

--- @class EnumType: class, Ast
--- @field name string
local EnumType = Ast:extend("EnumType")

EnumType.starter = "enum"

EnumType.schema = {
    "name",
    cmb.identifier,
}

--- @class UnionType: class, Ast
--- @field name string
local UnionType = Ast:extend("UnionType")

UnionType.starter = "union"

UnionType.schema = {
    "name",
    cmb.identifier,
}

--- @class PointerType: class, Ast
--- @field type Type
local PointerType = Ast:extend("PointerType")

PointerType.starter = "*"

PointerType.schema = {
    "type",
    TypeDeferred,
}

--- @alias Type UnsignedType | SignedType | StructType | EnumType | UnionType | PointerType | Identifier
local Type = cmb.either {
    UnsignedType,
    SignedType,
    StructType,
    EnumType,
    UnionType,
    PointerType,
    cmb.identifier
}

TypeDeferred:define(Type)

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

AsType.starter = "as"

AsType.schema = {
    "type",
    Type,
}

--- @class FunctionCall: class, Ast
--- @field expression Expression
--- @field args Expression[]
local FunctionCall = Ast:extend("FunctionCall")

FunctionCall.starter = "("

FunctionCall.schema = {
    "args",
    cmb.parenthesizedList(ExpressionDeferred),
}

--- @class Index: class, Ast
--- @field expression Expression
--- @field index Expression
local Index = Ast:extend("Index")

Index.starter = "["

Index.schema = {
    "index",
    cmb.before(ExpressionDeferred, "]"),
}

--- @class Member: class, Ast
--- @field expression Expression
--- @field member string
local Member = Ast:extend("Member")

Member.starter = "."

Member.schema = {
    "member",
    cmb.identifier
}

--- @class DerefMember: class, Ast
--- @field expression Expression
--- @field member string
local DerefMember = Ast:extend("DerefMember")

DerefMember.starter = "->"

DerefMember.schema = {
    "member",
    cmb.identifier
}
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
