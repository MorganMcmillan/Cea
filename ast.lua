local LuaAst = require("LuaAst")
local Scope = require("Scope")

local Ast = LuaAst.Ast
local expression = LuaAst.expression
local cmb = LuaAst.tokenCombinators
local literal = LuaAst.literal
local Deferred = LuaAst.Deferred

local block = cmb.braceBlock

--- @class CIdentifier: Identifier, Expression, ToC
local CIdentifier = literal.Identifier:extend("CIdentifier")

function CIdentifier:toC(writer, scope)
    writer:pushOne(scope, self.name)
end

--- @param scope Scope
function CIdentifier:getType(scope)
    return scope:getType(self.name)
end

--- @class CString: String, ToC
local CString = literal.String:extend("CString")

function CString:toC(writer, scope)
    writer:pushOne(scope, self.value)
end

--- @class CNumber: Number, ToC
local CNumber = literal.Number:extend("CNumber")

function CNumber:toC(writer, scope)
    writer:pushOne(scope, tostring(self.value))
end

function CNumber:getType(scope)
    return CIdentifier:new("int")
end

local TypeDeferred = Deferred:create() --[[@as Type]]

local ExpressionDeferred = Deferred:create() --[[@as Expression]]

--- @class WithType: Ast, ToC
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
    -- Note: a new scope must be created once `Function` is converted to C.
    writer:push(scope, {
        self.type,
        " ",
        scope:generateWithVar()
    })
end

--- @class Parameter: Ast, ToC
--- @field name CIdentifier
--- @field type Type
local Parameter = Ast:extend("Parameter")

Parameter.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
}

function Parameter:toC(writer, scope)
    scope:addVariable(self.name.value, self.type)
    writer:push(scope, {
        self.type,
        " ",
        self.name
    })
end

--- @class Variable: Ast, ToC
--- @field name CIdentifier
--- @field type? Type
--- @field value Expression
--- Represents a variable declaration.
local Variable = Ast:extend("Variable")

Variable.starter = "let"

Variable.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.ifAfter(":", TypeDeferred),
    "value",
    cmb.ifAfter("=", ExpressionDeferred),
}

function Variable:toC(writer, scope)
    scope:addVariable(self.name.value, self.type)

    local type = self.type
    if type == nil then
        assert(self.value, "Types cannot be inferred when a variable has no initial value.")
        type = self.value:getType(scope)
        assert(type, "Type cannot be inferred from expression.")
    end

    writer:push(scope, {
        type,
        " ",
        self.name
    })
    writer:ifPush(scope, self.value, {
        " = ",
        self.value
    })
    writer:pushOne(scope, ";")
    writer:newline()
end

--- @class Const: Ast, ToC
--- @field name CIdentifier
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
function Const:toC(writer, scope)
    scope:addVariable(self.name.value, self.type)
    writer:push(scope, {
        "const ",
        self.type,
        " ",
        self.name,
        " = ",
        self.value,
        ";"
    })
    writer:newline()
end

--- @class Assignment: Ast, ToC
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

function Assignment:toC(writer, scope)
    writer:push(scope, {
        self.name,
        " ",
        self.operator,
        " ",
        self.value,
        ";"
    })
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
local function arrayToC(writer, scope, array)
    writer:newlineIndent()
    for i = 1, #array do
        array[i]:toC(writer, scope)
    end
    writer:newlineDedent()
end

function Do:toC(writer, scope)
    writer:pushOne(scope, "do {")
    arrayToC(writer, scope, self.body)
    writer:pushOne(scope, "} while (0);")
    writer:newline()
end

--- @class ElseIf: Ast, ToC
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

function ElseIf:toC(writer, scope)
    writer:push(scope, {
        " else if (",
        self.condition,
        ") {"
    })
    arrayToC(writer, scope, self.body)
    writer:push(scope, { "}" })
end

--- @class Ternary: Ast, ToC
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

function Ternary:toC(writer, scope)
    writer:push(scope, {
        self.expression,
        " ? ",
        self.thenExpression,
        " : ",
        self.elseExpression,
    })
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

function If:toC(writer, scope)
    writer:push(scope, {
        "if (",
        self.condition,
        ") {"
    })
    arrayToC(writer, scope, self.thenBody)
    writer:pushOne(scope, "}")

    arrayToC(writer, scope, self.elseIfs)

    if self.elseBody then
        writer:pushOne(scope, "} else {")
        arrayToC(writer, scope, self.elseBody)
        writer:pushOne(scope, "}")
    end
    writer:newline()
end

--- @class Case: Ast, ToC
--- @field value Expression
--- @field body FunctionStatement[]
local Case = Ast:extend("Case")

Case.starter = "case"

Case.schema = {
    "value",
    ExpressionDeferred
    "body",
    block(StatementDeferred),
}

function Case:toC(writer, scope)
    scope = Scope:new { parent = scope }
    writer:push(scope, { "case ", self.value, ":" })
    writer:newlineIndent()
    writer:push(scope, self.body)
    writer:pushOne(scope, "break;")
    writer:newlineDedent()
end

--- @class Default: Ast, ToC
--- @field body FunctionStatement[]
local Default = Ast:extend("Default")

Default.starter = "default"

Default.schema = {
    "body",
    block(StatementDeferred),
}

function Default:toC(writer, scope)
    scope = Scope:new { parent = scope }
    writer:push(scope, { "default:" })
    writer:newlineIndent()
    writer:push(scope, self.body)
    writer:pushOne(scope, "break;")
    writer:newlineDedent()
end

--- @class Switch: Ast, ToC
--- @field body (Case | Default)[]
--- @field condition Expression
local Switch = Ast:extend("Switch")

Switch.starter = "switch"

Switch.schema = {
    "condition",
    ExpressionDeferred,
    "body",
    block(cmb.either { Case, Default }),
}

--- @class RepeatUntil: Ast, ToC
--- @field body FunctionStatement[]
--- @field condition Expression
local RepeatUntil = Ast:extend("RepeatUntil")

RepeatUntil.starter = "repeat"

RepeatUntil.schema = {
    "body",
    block(StatementDeferred),
    "condition",
    ExpressionDeferred,
}

function RepeatUntil:toC(writer, scope)
    writer:push(scope, { "do {" })
    arrayToC(writer, scope, self.body)
    writer:push(scope, {
        "} while (!",
        self.condition,
        ");"
    })
    writer:newline()
end

--- @class While: Ast, ToC
--- @field body FunctionStatement[]
--- @field condition Expression
local While = Ast:extend("While")

While.starter = "while"

While.schema = {
    "condition",
    ExpressionDeferred,
    "body",
    block(StatementDeferred),
}

function While:toC(writer, scope)
    writer:push(scope, {
        "while (",
        self.condition,
        ") {"
    })

    local newScope = scope:new { parent = scope, canBreak = true, canContinue = true }

    arrayToC(writer, newScope, self.body)
    writer:pushOne(newScope, "}")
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

function ForNumeric:toC(writer, scope)
    local newScope = scope:new { parent = scope, canBreak = true, canContinue = true }
    newScope:addVariable(self.variable.value, self.type)

    writer:push(newScope, {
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
    })

    if self.step then
        writer:push(newScope, {
            self.variable,
            " += ",
            self.step
        })
    else
        writer:push(newScope, {
            self.variable,
            "++"
        })
    end

    writer:pushOne(newScope, ") {")
    arrayToC(writer, newScope, self.body)
    writer:pushOne(newScope, "}")
    writer:newline()
end

--- @class InferredParameter: Ast, ToC
--- @field name CIdentifier
--- @field type Type
local InferredParameter = Ast:extend("InferredParameter")

InferredParameter.schema = {
    "name",
    CIdentifier
    "type",
    cmb.ifAfter(":", TypeDeferred)
}

--- @class ForIn: Ast, ToC
--- @field variables InferredParameter[]
--- @field inExpressions Expression[]
--- @field body FunctionStatement[]
local ForIn = Ast:extend("ForIn")

ForIn.schema = {
    "variables",
    cmb.after("for", cmb.commaSeparated(InferredParameter)),
    "inExpressions",
    cmb.after("=", cmb.commaSeparated(ExpressionDeferred)),
    "body",
    block(StatementDeferred),
}

function ForIn:toC(writer, scope)
    local newScope = scope:new { parent = scope, canBreak = true, canContinue = true }
    local loopVariable = self.variables[1]
    newScope:addVariable(loopVariable.name.value, loopVariable.type)

    writer:push(newScope, {
        "for (",
        loopVariable,
        " = 0; ",
        loopVariable.name,
        " < ",
        self.inExpressions[1],
        "; ",
        loopVariable.name,
        "++) {"
    })

    -- For loop variables are assinged inside the body
    writer:newlineIndent()
    for i = 2, #self.variables do
        local variable, inExpression = self.variables[i], self.inExpressions[i]
        assert(variable, "Expected there to be as many variables as expressions.")
        assert(inExpression, "Expected there to be as many expressions as variables.")

        local type = variable.type
        if not type then
            type = assert(inExpression:getType(scope) --[[@as ArrayType]],
                "Expected to be able to infer the type of the loop variable '" .. variable.name.value .. "'.")
            assert(type.__name == "ArrayType",
                "Expected an array type for loop variable '" ..
                variable.name.value .. "', got " .. tostring(type) .. " instead.")
            type = type.type
        end
        newScope:addVariable(variable.name.value, type)

        writer:push(newScope, {
            type,
            " ",
            variable.name,
            " = ",
            inExpression,
            "[",
            loopVariable.name,
            "];"
        })
        writer:newline()
    end

    writer:push(scope, self.body)
    writer:newlineDedent()
    writer:pushOne(scope, "}")
    writer:newline()
end

--- @class Loop: Ast, ToC
--- @field body Statement[]
local Loop = Ast:extend("Loop")

Loop.starter = "loop"

Loop.schema = {
    "body",
    block(StatementDeferred),
}

function Loop:toC(writer, scope)
    local newScope = Scope:new { parent = scope, canBreak = true, canContinue = true }
    writer:pushOne(newScope, "for (;;) {")
    arrayToC(writer, newScope, self.body)
    writer:pushOne(newScope, "}")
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

function With:toC(writer, scope)
    writer:pushOne(scope, "do {")
    writer:newlineIndent()

    local newScope = Scope:new { parent = scope, canBreak = true, isWithBlock = true }

    writer:push(newScope, {
        self.value:getType(newScope),
        " ",
        newScope:generateWithVar(),
        " = ",
        self.value
    })

    for i, stmt in ipairs(self.body) do
        stmt:toC(writer, newScope)
    end

    writer:newlineDedent()
    writer:pushOne(newScope, "}")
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

--- @class Function: Ast, ToC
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

function Function:toC(writer, scope)
    local newScope = Scope:new { parent = scope }
    writer:push(newScope, {
        self.returnType or "void",
        " ",
        self.name,
        "("
    })

    for i, param in ipairs(self.params) do
        if param.__name == "WithType" then
            if newScope.isWithBlock then
                error("Multiple `with` parameters are not allowed.")
            end
            newScope.isWithBlock = true
            newScope.withLevel = newScope.withLevel + 1
            newScope:addVariable(newScope:getWithVar(), param.type)
        else
            newScope:addVariable(param.name.value, param.type)
        end
    end

    -- Note: calls `WithType:toC` which requires the withLevel to be set
    writer:commaSeparated(newScope, self.params)


    writer:pushOne(newScope, ") {")
    arrayToC(writer, newScope, self.body)
    writer:pushOne(newScope, "}")
    writer:newline()
end

--- @class StructField: Ast, ToC
--- @field name string
--- @field type Type
local StructField = Ast:extend("StructField")

StructField.schema = {
    "name",
    CIdentifier,
    "type",
    cmb.after(":", TypeDeferred),
}

function StructField:toC(writer, scope)
    writer:push(scope, {
        self.type,
        " ",
        self.name,
        ";"
    })
    writer:newline()
end

--- @class Struct: Ast, ToC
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

function Struct:toC(writer, scope)
    scope:addStruct(self.name, self)

    writer:push(scope, {
        "struct ",
        self.name,
        " {"
    })
    arrayToC(writer, scope, self.fields)
    writer:pushOne(scope, "}")
    writer:newline()
end

--- @return Type?, string?
function Struct:getFieldType(name)
    for _, field in ipairs(self.fields) do
        if field.name == name then
            return field.type
        end
    end
    return nil, "field '" .. name .. "' not found"
end

--- @class EnumField: Ast, ToC
--- @field name CIdentifier
--- @field value CNumber
local EnumField = Ast:extend("EnumField")

EnumField.schema = {
    "name",
    CIdentifier,
    "value",
    cmb.ifAfter("=", CNumber),
}

function EnumField:toC(writer, scope)
    writer:pushOne(scope, self.name)
    if self.value then
        writer:push(scope, {
            " = ",
            self.value
        })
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

function Enum:toC(writer, scope)
    scope:addEnum(self.name, self)

    writer:push(scope, {
        "enum ",
        self.name,
        " {"
    })

    writer:newlineIndent()
    local fields = self.fields
    for i = 1, #fields do
        local field = fields[i]
        writer:push(scope, {
            field,
            ","
        })
        writer:newline()
    end
    writer:undo() -- remove last comma
    writer:newlineDedent()
    writer:pushOne(scope, "}")
    writer:newline()
end

--- @class Union: Ast, ToC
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

function Union:toC(writer, scope)
    scope:addUnion(self.name, self)

    writer:push(scope, {
        "union ",
        self.name,
        " {"
    })

    arrayToC(writer, scope, self.fields)
    writer:pushOne(scope, "}")
    writer:newline()
end

--- @class TypeValue: Ast, ToC
--- @field name CIdentifier
--- @field value Type
local TypeValue = Ast:extend("TypeValue")

TypeValue.schema = {
    "name",
    CIdentifier,
    "value",
    cmb.after("=", TypeDeferred)
}

--- @class TypeDefinition: Ast, ToC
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

function TypeDefinition:toC(writer, scope)
    writer:pushOne(scope, "typedef ")

    local typeValue = self.value
    local typeName = typeValue.__name
    if typeName == "TypeValue" then
        writer:push(scope, {
            typeValue.value,
            " ",
            typeValue.name,
            ";"
        })
    elseif typeName == "Struct" then
        writer:pushOne(scope, "struct {")
        arrayToC(writer, scope, typeValue.fields)
        writer:push(scope, {
            "} ",
            typeValue.name,
            ";"
        })
    elseif typeName == "Enum" then
        writer:pushOne(scope, "enum {")
        writer:newlineIndent()

        local fields = typeValue.fields
        for i = 1, #fields do
            local field = fields[i]
            writer:push(scope, {
                field,
                ","
            })
            writer:newline()
        end

        writer:newlineDedent()
        writer:push(scope, {
            "} ",
            typeValue.name,
            ";"
        })
    elseif typeName == "Union" then
        writer:pushOne(scope, "union {")
        arrayToC(writer, scope, typeValue.fields)
        writer:push(scope, {
            "} ",
            typeValue.name,
            ";"
        })
    else
        error("Expected valid typedef type, got " .. typeName .. ".")
    end

    scope:addNamedType(typeValue.name.value, typeValue.value)

    writer:newline()
end

-- Types

--- @class UnsignedType: Ast, ToC
--- @field type Type
local UnsignedType = Ast:extend("UnsignedType")

UnsignedType.starter = "unsigned"

UnsignedType.schema = {
    "type",
    TypeDeferred,
}

function UnsignedType:toC(writer, scope)
    writer:push(scope, {
        "unsigned ",
        self.type
    })
end

--- @class SignedType: Ast, ToC
--- @field type Type
local SignedType = Ast:extend("SignedType")

SignedType.starter = "signed"

SignedType.schema = {
    "type",
    TypeDeferred,
}

function SignedType:toC(writer, scope)
    writer:push(scope, {
        "signed ",
        self.type
    })
end

--- @class StructType: Ast, ToC
--- @field name string
local StructType = Ast:extend("StructType")

StructType.starter = "struct"

StructType.schema = {
    "name",
    CIdentifier,
}

function StructType:toC(writer, scope)
    writer:push(scope, {
        "struct ",
        self.name
    })
end

--- @class EnumType: Ast, ToC
--- @field name string
local EnumType = Ast:extend("EnumType")

EnumType.starter = "enum"

EnumType.schema = {
    "name",
    CIdentifier,
}

function EnumType:toC(writer, scope)
    writer:push(scope, {
        "enum ",
        self.name
    })
end

--- @class UnionType: Ast, ToC
--- @field name string
local UnionType = Ast:extend("UnionType")

UnionType.starter = "union"

UnionType.schema = {
    "name",
    CIdentifier,
}

function UnionType:toC(writer, scope)
    writer:push(scope, {
        "union ",
        self.name
    })
end

--- @class PointerType: Ast, ToC
--- @field type Type
local PointerType = Ast:extend("PointerType")

PointerType.starter = "*"

PointerType.schema = {
    "type",
    TypeDeferred,
}

function PointerType:toC(writer, scope)
    writer:push(scope, {
        self.type,
        "*"
    })
end

function CString:getType(scope)
    return PointerType:new(CIdentifier:new("char"))
end

--- @class FunctionType: Ast, ToC
--- @field returnType Type
--- @field args Type[]
local FunctionType = Ast:extend("FunctionType")

FunctionType.schema = {
    "args",
    cmb.commaSeparated(TypeDeferred, ")"),
    "returnType",
    cmb.ifAfter(":", TypeDeferred),
}

function FunctionType:init(args, returnType)
    self.args = args
    self.returnType = returnType
end

function FunctionType:toC(writer, scope)
    writer:push(scope, {
        self.returnType,
        " (*)(",
    })
    writer:commaSeparated(scope, self.args)
    writer:pushOne(scope, ")")
end

--- @class ArrayType: Ast, ToC
--- @field type Type
--- @field size CNumber
local ArrayType = Ast:extend("ArrayType")

ArrayType.schema = {
    "type",
    TypeDeferred,
    "size",
    cmb.surrounded("[", CNumber, "]"),
}

function ArrayType:init(type, size)
    self.type = type
    self.size = size
end

function ArrayType:toC(writer, scope)
    writer:push(scope, {
        self.type,
        "[",
        self.size,
        "]",
    })
end

--- @alias Type UnsignedType | SignedType | StructType | EnumType | UnionType | PointerType | ArrayType | FunctionType | CIdentifier
local Type = cmb.either {
    UnsignedType,
    SignedType,
    StructType,
    EnumType,
    UnionType,
    PointerType,
    FunctionType,
    ArrayType,
    CIdentifier,
}

---@diagnostic disable-next-line: undefined-field, param-type-mismatch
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

function Field:toC(writer, scope)
    writer:push(scope, {
        ".",
        self.name,
        " = ",
        self.value
    })
end

--- @class Parenthesized: Ast, ToC
--- @field inner Expression
local Parenthesized = Ast:extend("Parenthesized")

Parenthesized.starter = "("

Parenthesized.schema = {
    "inner",
    cmb.before(ExpressionDeferred, ")")
}

function Parenthesized:toC(writer, scope)
    writer:push(scope, {
        "(",
        self.inner,
        ")"
    })
end

--- @class List: Ast, ToC
--- @field values Expression[]
local List = Ast:extend("List")

List.starter = "["

List.schema = {
    "values",
    cmb.commaSeparated(ExpressionDeferred, "]")
}

function List:toC(writer, scope)
    writer:pushOne(scope, "{ ")

    local values = self.values
    for i = 1, #values do
        local value = values[i]
        writer:push(scope, {
            value,
            ", "
        })
    end
    writer:undo() -- remove last comma
    writer:pushOne(scope, " }")
end

--- @class StructLiteral: Ast, ToC
--- @field fields Field[]
local StructLiteral = Ast:extend("StructLiteral")

StructLiteral.starter = "{"

StructLiteral.schema = {
    "fields",
    cmb.commaSeparated(Field, "}", true)
}

function StructLiteral:toC(writer, scope)
    writer:pushOne(scope, "{ ")

    local fields = self.fields
    for i = 1, #fields do
        local field = fields[i]
        writer:push(scope, {
            field,
            ", "
        })
    end
    writer:undo() -- remove last comma
    writer:pushOne(scope, " }")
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

--- @class AsType: Expression, ToC
--- @field expression Expression
--- @field type Type
--- Represents casting a value to a different type.
local AsType = Ast:extend("AsType")

AsType.starter = "as"

AsType.schema = {
    "type",
    Type,
}

function AsType:toC(writer, scope)
    writer:push(scope, {
        "((",
        self.type,
        ") ",
        self.expression,
        ")"
    })
end

function AsType:getType()
    return self.type
end

--- @class FunctionCall: Expression, ToC
--- @field expression Expression
--- @field args Expression[]
local FunctionCall = Ast:extend("FunctionCall")

FunctionCall.starter = "("

FunctionCall.schema = {
    "args",
    cmb.parenthesizedList(ExpressionDeferred),
}

function FunctionCall:toC(writer, scope)
    writer:push(scope, {
        self.expression,
        "("
    })
    writer:commaSeparated(scope, self.args)
    writer:pushOne(scope, ")")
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

function FunctionCall:getType(scope)
    local functionType = self.expression:getType(scope)
    assert(functionType.__name == "FunctionType", "FunctionCall expression must be a function")
    return functionType.returnType
end

--- @class Index: Ast, ToC
--- @field expression Expression
--- @field index Expression
local Index = Ast:extend("Index")

Index.starter = "["

Index.schema = {
    "index",
    cmb.before(ExpressionDeferred, "]"),
}

function Index:toC(writer, scope)
    writer:push(scope, {
        self.expression,
        "[",
        self.index,
        "]"
    })
end

function Index:getType(scope)
    local expressionType = self.expression:getType(scope)
    assert(expressionType.__name == "ArrayType", "Index expression must be an array")
    return expressionType.type
end

--- @class Member: Ast, ToC
--- @field expression Expression
--- @field member string
local Member = Ast:extend("Member")

Member.starter = "."

Member.schema = {
    "member",
    CIdentifier
}

function Member:toC(writer, scope)
    writer:push(scope, {
        self.expression,
        ".",
        self.member
    })
end

function Member:getType(scope)
    local expressionType = self.expression:getType(scope)
    assert(expressionType.__name == "Struct", "Member expression must be a struct")
    local structInfo = scope:resolveType(expressionType)
    assert(structInfo, "Struct type not found")
    assert(structInfo.__name ~= "Enum", "Expected operand to be a Struct or Union when using binary . operator")
    return structInfo:getFieldType(self.member)
end

--- @class DerefMember: Ast, ToC
--- @field expression Expression
--- @field member string
local DerefMember = Ast:extend("DerefMember")

DerefMember.starter = "->"

DerefMember.schema = {
    "member",
    CIdentifier
}

function DerefMember:toC(writer, scope)
    writer:push(scope, {
        self.expression,
        "->",
        self.member
    })
end

function DerefMember:getType(scope)
    local pointerType = self.expression:getType(scope) --[[@as PointerType]]
    assert(pointerType.__name == "PointerType", "DerefMember expression must be a pointer to a struct.")
    -- TODO: I just realized that pointerType's type is either gonna be "struct id", "id", or something else.
    -- I'll have to record every struct, enum, and union type
    -- Maybe this is just too much
    local structType = pointerType.type --[[@as Struct]]
    assert(structType.__name == "Struct", "DerefMember expression must be a pointer to a struct.")
    return structType:getFieldType(self.member)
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

--- @class Expression: Ast, ToC
--- @field getType fun(self: Expression, scope: Scope): Type

ExpressionDeferred:define(Expression)

--- @class PrefixExpression: Expression

--- @class BinaryExpression: Expression

--- @class PostfixExpression: Expression

function PrefixExpression:toC(writer, scope)
    local operator = self.operator
    if operator == "." then
        writer:push(scope, {
            operator,
            self.operand
        })
    elseif operator == "not" then
        operator = "!"
    end

    writer:push(scope, {
        operator,
        self.operand
    })
end

--- @param scope Scope
--- @return Type
function PrefixExpression:getType(scope)
    if self.operator == "." then
        local innerType = scope:getType(scope:getWithVar())
        local structInfo = assert(scope:resolveType(innerType), "Expected operand to be a Struct when using . operator") --[[@as Struct]]
        assert(structInfo.__name ~= "Enum", "Expected operand to be a Struct or Union when using unary . operator")
        return assert(structInfo:getFieldType(self.operand))
    elseif self.operator == "*" then
        local innerType = self.operand:getType(scope)
        assert(innerType.__name == "PointerType", "Expected operand to be a PointerType when using * operator")
        return innerType.type
    elseif self.operator == "&" then
        return PointerType:new(self.operand:getType(scope))
    else
        return self.operand:getType(scope)
    end
end

function BinaryExpression:toC(writer, scope)
    local operator = self.operator
    if operator == ":>" then
        assert(self.right.__name == "FunctionCall", "Expected right side to be a FunctionCall when using :> operator")
        -- Push left side into first argument of function call
        local functionCall = (self.right --[[@as FunctionCall]]):clone()
        table.insert(functionCall.args, 1, self.left)
        functionCall:toC(writer, scope)
        return
    elseif operator == ":>>" then
        assert(self.right.__name == "FunctionCall", "Expected right side to be a FunctionCall when using :>> operator")
        -- Push left side into last argument of function call
        local functionCall = (self.right --[[@as FunctionCall]]):clone()
        table.insert(functionCall.args, self.left)
        functionCall:toC(writer, scope)
        return
    elseif operator == "and" then
        operator = "&&"
    elseif operator == "or" then
        operator = "||"
    end

    writer:push(scope, {
        self.left,
        " ",
        operator,
        " ",
        self.right,
    })
end

function BinaryExpression:getType(scope)
    local operator = self.operator
    if operator == "&&" or operator == "||" then
        return self.left:getType(scope)
    elseif operator == "==" or operator == "!=" or operator == "<" or operator == ">" or operator == "<=" or operator == ">=" then
        return CIdentifier:new("bool")
    else
        return self.right:getType(scope)
    end
end

function PostfixExpression:toC(writer, scope)
    writer:push(scope, {
        self.operand,
        self.operator
    })
end

function PostfixExpression:getType(scope)
    return self.operand:getType(scope)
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
