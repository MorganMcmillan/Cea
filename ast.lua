--- The Cea grammar. Parsing only: `check.lua` gives each node its meaning.
local LuaAst = require("LuaAst")
local types = require("types")

local Ast = LuaAst.Ast
local cmb = LuaAst.tokenCombinators
local rawString = LuaAst.charCombinators.rawString

local ast = {}

ast.tokens = {
    -- operators
    "+", "+=", "++", "-", "-=", "--", "*", "*=", "/", "/=", "%", "%=",
    "|", "|=", "&", "&=", "^", "^=", "~", "<<", "<<=", ">>", ">>=",
    "<", ">", "=", "==", "!=", "<=", ">=",
    ":", "?", ":>", ":>>", "@", "\\",
    -- expression keywords
    "as", "and", "or", "not", "do", "if", "else", "elseif", "switch", "case", "default",
    "for", "in", "while", "loop", "repeat", "until", "with", "return", "break", "continue",
    "true", "false",
    -- C type keywords
    "unsigned", "signed",
    -- statement keywords
    "include", "pub", "fn", "type", "struct", "enum", "union", "let", "const", "static",
    -- misc punctuation
    "(", ")", "[", "]", "{", "}", ".", ",", "->",
    ["'"] = rawString("'"),
    ["\""] = rawString("\""),
}

ast.options = { indent = true, lineComment = "#", blockComment = "###" }

local function node(name)
    local class = Ast:extend(name)
    ast[name] = class
    return class
end

local Expression

--- @param parser Parser
local function expr(parser)
    return Expression:parsePrecedence(parser, 0)
end

local Statement

--- @param parser Parser
local function block(parser)
    return cmb.indentedBlock(Statement)(parser)
end

local function position(parser)
    return parser:line(), parser.cols[parser.pos]
end

--- Creates a node positioned at the current token.
local function at(parser, class, fields)
    fields = fields or {}
    fields.line, fields.col = position(parser)
    return class:create(fields)
end

--- Any word, keywords included: C structs have fields called `type`.
--- @param parser Parser
local function word(parser)
    local token, tokenType = parser:peek()
    if tokenType ~= "identifier" and tokenType ~= "keyword" then
        parser:fail("Expected a name, got " .. parser.describe(token) .. ".")
    end
    parser:skip()
    return token
end

-- Words C keeps for itself, minus those Cea already treats as keywords
local reserved = {}
for name in ([[auto char double float goto inline int long register restrict short sizeof
    typedef void volatile _Bool _Complex _Imaginary]]):gmatch("%S+") do
    reserved[name] = true
end

--- A name being declared.
--- @param parser Parser
local function name(parser)
    local token, tokenType = parser:peek()
    if reserved[token] then
        parser:fail("'" .. token .. "' is a reserved word in C.")
    end
    if tokenType ~= "identifier" then
        parser:fail("Expected a name, got " .. parser.describe(token) .. ".")
    end
    parser:skip()
    return token
end

local function typed(parser)
    parser:consume(":")
    return types.parse(parser)
end

local function optionalType(parser)
    if parser:isNext(":") then return types.parse(parser) end
end

local function commaList(parser, closing, item)
    local list = {}
    while not parser:isNext(closing) do
        list[#list + 1] = item(parser)
        if not parser:isNext(",") then
            parser:consume(closing)
            break
        end
    end
    return list
end

-- Literals and primary expressions

local Identifier = node("Identifier")
local Number = node("Number")
local String = node("String")
local Boolean = node("Boolean")
local Self = node("Self")
local SelfMember = node("SelfMember")
local WithField = node("WithField")

local Parenthesized = node("Parenthesized")
Parenthesized.starter = "("
Parenthesized.schema = { "inner", cmb.before(expr, ")") }

local ListLiteral = node("ListLiteral")
ListLiteral.starter = "["
ListLiteral.schema = {
    "values",
    function(parser) return commaList(parser, "]", expr) end,
}

local function braceField(parser)
    local field = word(parser)
    parser:consume("=")
    return { name = field, value = expr(parser) }
end

local BraceLiteral = node("BraceLiteral")
BraceLiteral.starter = "{"
BraceLiteral.schema = {
    "fields",
    function(parser) return commaList(parser, "}", braceField) end,
}

local SizeOf = node("SizeOf")

--- `sizeof(x)` can be a type or a value; which one depends on what `x` is, so keep both readings.
--- @param parser Parser
function SizeOf:parse(parser)
    local result = at(parser, SizeOf)
    parser:skip()
    if not parser:isNext("(") then
        -- Binds tighter than any operator but still takes `.`, `[]` and `->`
        result.value = Expression:parsePrecedence(parser, 26)
        return result
    end
    local start, furthest = parser.pos, parser.furthest
    local isValue, value = parser:try(cmb.before(expr, ")"))
    local after = parser.pos
    parser.pos = start
    local isType, sizeType = parser:try(cmb.before(types.parse, ")"))
    if isType then after = parser.pos end
    parser.pos, parser.furthest = after, furthest
    if not isValue and not isType then
        parser:fail("Expected a value or a type after 'sizeof'.")
    end
    result.value = isValue and value or nil
    result.type = isType and sizeType or nil
    return result
end

local ElseIf = node("ElseIf")
ElseIf.starter = "elseif"
ElseIf.schema = { "condition", expr, "body", block }

local If = node("If")
If.starter = "if"
If.schema = {
    "condition",
    expr,
    "body",
    block,
    "elseIfs",
    -- `elseif` and `else` sit on their own lines, after the block before them
    function(parser)
        local list = {}
        while parser:check("<newline>") and parser:peek(1) == "elseif" do
            parser:skip()
            list[#list + 1] = ElseIf:parse(parser)
        end
        return list
    end,
    "elseBody",
    function(parser)
        if parser:check("<newline>") and parser:peek(1) == "else" then
            parser:skip()
            parser:skip()
            return block(parser)
        end
    end,
}

node("Case")

local function case(parser)
    local result = at(parser, ast.Case)
    if not parser:isNext("default") then
        parser:consume("case")
        result.values = cmb.commaSeparated(expr)(parser)
    end
    result.body = block(parser)
    return result
end

local Switch = node("Switch")
Switch.starter = "switch"
Switch.schema = { "value", expr, "cases", cmb.indentedBlock(case) }

local Do = node("Do")
Do.starter = "do"
Do.schema = { "body", block }

local With = node("With")
With.starter = "with"
With.schema = { "value", expr, "body", block }

--- Nodes that are a block and can also be used as a value.
ast.blocks = { If = true, Switch = true, Do = true, With = true }

local blockParsers = { ["if"] = If, switch = Switch, ["do"] = Do, with = With }

--- @param parser Parser
local function primary(parser)
    local token, tokenType = parser:peek()

    if tokenType == "identifier" then
        if token == "sizeof" then return SizeOf:parse(parser) end
        local result = at(parser, Identifier, { value = token })
        parser:skip()
        return result
    elseif tokenType == "number" then
        local result = at(parser, Number, { lexeme = token })
        parser:skip()
        return result
    elseif tokenType == "string" then
        local result = at(parser, String, { value = token })
        parser:skip()
        return result
    elseif token == "true" or token == "false" then
        local result = at(parser, Boolean, { value = token })
        parser:skip()
        return result
    elseif token == "(" then
        return Parenthesized:parse(parser)
    elseif token == "[" then
        return ListLiteral:parse(parser)
    elseif token == "{" then
        return BraceLiteral:parse(parser)
    elseif token == "@" then
        parser:skip()
        local _, nextType = parser:peek()
        if (nextType == "identifier" or nextType == "keyword") and not parser:spacedBefore() then
            return at(parser, SelfMember, { member = word(parser) })
        end
        return at(parser, Self)
    elseif token == "." then
        parser:skip()
        return at(parser, WithField, { member = word(parser) })
    elseif blockParsers[token] then
        return blockParsers[token]:parse(parser)
    end
    parser:fail("Expected an expression, got " .. parser.describe(token) .. ".")
end

-- Operators that take an expression on their left

local Call = node("Call")
Call.starter = "("
Call.schema = { "args", function(parser) return commaList(parser, ")", expr) end }

--- `Vec2{x = 1}` is a call with a brace literal, like `Vec2 {x = 1}`.
local Braced = {}
function Braced:parse(parser)
    local result = at(parser, Call)
    result.args = { BraceLiteral:parse(parser) }
    return result
end

local Index = node("Index")
Index.starter = "["
Index.schema = { "index", cmb.before(expr, "]") }

local Member = node("Member")
Member.starter = "."
Member.schema = { "member", word }

local DerefMember = node("DerefMember")
DerefMember.starter = "->"
DerefMember.schema = { "member", word }

local MethodRef = node("MethodRef")
MethodRef.starter = "\\"
MethodRef.schema = { "member", word }

local Cast = node("Cast")
Cast.starter = "as"
Cast.schema = { "type", types.parse }

local Ternary = node("Ternary")
Ternary.starter = "?"
Ternary.schema = {
    "thenValue",
    cmb.before(function(parser) return Expression:parsePrecedence(parser, 2) end, ":"),
    "elseValue",
    function(parser) return Expression:parsePrecedence(parser, 3) end,
}

-- Calls without parentheses

--- Pipes bind loosest, so arguments of a call without parentheses stop before them.
local ABOVE_PIPES = 2

local callable = {
    Identifier = true, Member = true, DerefMember = true, Index = true,
    MethodRef = true, SelfMember = true, WithField = true,
}
local alwaysStartsArgument = {
    ["("] = true, ["["] = true, ["{"] = true, ["not"] = true, ["true"] = true, ["false"] = true,
    ["~"] = true, ["@"] = true, ["if"] = true, ["switch"] = true, ["do"] = true, ["with"] = true,
}
--- These are arguments only when nothing separates them from their operand: `f -1`, not `f - 1`.
local unaryOrBinary = {
    ["-"] = true, ["+"] = true, ["*"] = true, ["&"] = true, ["++"] = true, ["--"] = true, ["."] = true,
}

local function arguments(parser)
    local list = {}
    repeat
        list[#list + 1] = Expression:parsePrecedence(parser, ABOVE_PIPES)
        -- In `{a = f x, b = 1}` the comma ends the field, not an argument of `f`
    until parser:peek(2) == "=" or not parser:isNext(",")
    return list
end

--- A call without parentheses: `f a, b`.
--- @param parser Parser
local function juxtapose(parser, callee)
    if not callable[callee.__name] or not parser:spacedBefore() then return end

    local token, tokenType = parser:peek()
    if token == "(" and parser:peek(1) == ")" then return end

    local startsArgument = tokenType == "identifier" or tokenType == "number" or tokenType == "string"
        or alwaysStartsArgument[token]
        or unaryOrBinary[token] and not parser:spacedBefore(1)
    if not startsArgument then return end

    local result = at(parser, Call, { operand = callee })
    result.args = arguments(parser)
    return result
end

local Prefix, Binary, Postfix

-- Lowest precedence first, matching C so the output means what the source says
Expression, Prefix, Binary, Postfix = LuaAst.expression {
    literal = primary,
    juxtapose = juxtapose,
    { { ':>', ':>>' },                    "binary",             "left" },
    { ['?'] = Ternary },
    { { 'or' },                           "binary",             "left" },
    { { 'and' },                          "binary",             "left" },
    { { '|' },                            "binary",             "left" },
    { { '^' },                            "binary",             "left" },
    { { '&' },                            "binary",             "left" },
    { { '==', '!=' },                     "binary",             "left" },
    { { '<', '<=', '>', '>=' },           "binary",             "left" },
    { { '<<', '>>' },                     "binary",             "left" },
    { { '+', '-' },                       "binary",             "left" },
    { { '*', '/', '%' },                  "binary",             "left" },
    { as = Cast },
    { { '+', '-', 'not', '~', "*", "&" }, "prefix",             "right" },
    { { '++', '--' },                     "prefix",             "left" },
    { { '++', '--' },                     "postfix",            "left" },
    { ['('] = Call, ['{'] = Braced, ['['] = Index, ['.'] = Member, ['->'] = DerefMember, ['\\'] = MethodRef },
}
ast.Prefix, ast.Binary, ast.Postfix = Prefix, Binary, Postfix

-- Statements

local Variable = node("Variable")
Variable.schema = {
    "name",
    name,
    "type",
    optionalType,
    "value",
    function(parser)
        if parser:isNext("=") then return expr(parser) end
    end,
}

--- `let`, `const` and `static` declare one name or a whole block of them.
local Declarations = node("Declarations")

function Declarations:parse(parser)
    local result = at(parser, Declarations)
    result.kind = word(parser)
    local function variable(p)
        return Variable:parse(p)
    end
    result.list = parser:check("<indent>") and cmb.indentedBlock(variable)(parser) or { variable(parser) }
    return result
end

local ExpressionStatement = node("ExpressionStatement")
local Assignment = node("Assignment")
local Return = node("Return")
node("Break")
node("Continue")

local While = node("While")
While.starter = "while"
While.schema = { "condition", expr, "body", block }

local Loop = node("Loop")
Loop.starter = "loop"
Loop.schema = { "body", block }

local Repeat = node("Repeat")
Repeat.starter = "repeat"
Repeat.schema = {
    "body",
    block,
    "condition",
    function(parser)
        parser:consume("<newline>")
        parser:consume("until")
        return expr(parser)
    end,
}

local ForNumeric = node("ForNumeric")
local ForIn = node("ForIn")

--- @param parser Parser
local function forLoop(parser)
    local line, col = position(parser)
    parser:consume("for")
    local first = name(parser)
    local varType = optionalType(parser)
    local result
    if parser:isNext("=") then
        result = ForNumeric:create { name = first, type = varType, first = expr(parser) }
        parser:consume(",")
        result.last = expr(parser)
        if parser:isNext(",") then result.step = expr(parser) end
    else
        result = ForIn:create { name = first }
        if parser:isNext(",") then
            result.index, result.name = first, name(parser)
        end
        parser:consume("in")
        result.iterable = expr(parser)
    end
    result.line, result.col = line, col
    result.body = block(parser)
    return result
end

local assignmentOperators = {
    ["="] = true, ["+="] = true, ["-="] = true, ["*="] = true, ["/="] = true, ["%="] = true,
    ["&="] = true, ["|="] = true, ["^="] = true, ["<<="] = true, [">>="] = true,
}

local statements = {
    let = Declarations,
    const = Declarations,
    static = Declarations,
    ["if"] = If,
    switch = Switch,
    ["do"] = Do,
    with = With,
    ["while"] = While,
    loop = Loop,
    ["repeat"] = Repeat,
}

--- A statement inside a function.
--- @param parser Parser
function Statement(parser)
    local token = parser:peek()

    if statements[token] then
        return statements[token]:parse(parser)
    elseif token == "for" then
        return forLoop(parser)
    elseif token == "return" then
        local result = at(parser, Return)
        parser:skip()
        local following = parser:peek()
        if following ~= "<newline>" and following ~= "<dedent>" and following ~= "eof" then
            result.value = expr(parser)
        end
        return result
    elseif token == "break" or token == "continue" then
        local result = at(parser, token == "break" and ast.Break or ast.Continue)
        parser:skip()
        return result
    elseif token == "fn" or token == "type" or token == "include" or token == "pub" then
        parser:fail("'" .. token .. "' belongs at the top level of a file.")
    end

    local result = at(parser, ExpressionStatement)
    result.value = expr(parser)
    local operator = parser:peek()
    if assignmentOperators[operator] then
        parser:skip()
        result = Assignment:create {
            target = result.value, operator = operator, value = expr(parser),
            line = result.line, col = result.col,
        }
    end
    return result
end

-- Declarations

local Include = node("Include")

function Include:parse(parser)
    local result = at(parser, Include)
    parser:consume("include")
    local token, tokenType = parser:peek()
    if tokenType == "string" then
        parser:skip()
        result.path = token
        return result
    end

    parser:consume("<")
    local parts = {}
    while not parser:check(">") and not parser:check("<newline>") and not parser:check("eof") do
        parts[#parts + 1] = parser:next()
    end
    parser:consume(">")
    result.path = "<" .. table.concat(parts) .. ">"
    return result
end

--- A parameter. `with` makes its fields readable as `.field`, and its name optional.
local function parameter(parser)
    local result = {}
    if parser:isNext("with") then
        result.with = true
        if parser:peek(1) == ":" then
            result.name = name(parser)
            result.type = typed(parser)
        else
            result.type = types.parse(parser)
        end
    else
        result.name = name(parser)
        result.type = typed(parser)
    end
    return result
end

local Function = node("Function")

--- @param parser Parser
--- @param isMethod boolean? method names are prefixed in C, so may be C keywords
function Function:parse(parser, isMethod)
    local result = at(parser, Function)
    parser:consume("fn")
    result.name = isMethod and word(parser) or name(parser)
    parser:consume("(")
    result.params = commaList(parser, ")", parameter)
    result.returnType = optionalType(parser)
    if parser:check("=") then
        local body = at(parser, ExpressionStatement)
        parser:skip()
        body.value = expr(parser)
        result.body, result.isExpression = { body }, true
    else
        result.body = block(parser)
    end
    return result
end

local Struct = node("Struct")
local Enum = node("Enum")
local TypeAlias = node("TypeAlias")

local function structMember(parser)
    if parser:check("fn") then
        return Function:parse(parser, true)
    end
    local line, col = position(parser)
    return { name = word(parser), type = typed(parser), line = line, col = col }
end

local function enumMember(parser)
    local line, col = position(parser)
    local result = { name = name(parser), line = line, col = col }
    if parser:isNext("=") then result.value = expr(parser) end
    return result
end

local function typeDefinition(parser)
    local line, col = position(parser)
    parser:consume("type")
    local token = parser:peek()
    local result
    if token == "struct" or token == "union" then
        parser:skip()
        result = Struct:create { keyword = token, name = name(parser), fields = {}, methods = {} }
        for _, member in ipairs(cmb.indentedBlock(structMember)(parser)) do
            local list = member.__name == "Function" and result.methods or result.fields
            list[#list + 1] = member
        end
    elseif token == "enum" then
        parser:skip()
        result = Enum:create { name = name(parser), fields = cmb.indentedBlock(enumMember)(parser) }
    else
        result = TypeAlias:create { name = name(parser) }
        parser:consume("=")
        result.value = types.parse(parser)
    end
    result.line, result.col = line, col
    return result
end

--- @param parser Parser
local function declaration(parser)
    if parser:check("include") then
        return Include:parse(parser)
    end

    local public = parser:isNext("pub")
    local token = parser:peek()
    local result
    if token == "fn" then
        result = Function:parse(parser)
    elseif token == "type" then
        result = typeDefinition(parser)
    elseif token == "let" or token == "const" then
        result = Declarations:parse(parser)
    elseif token == "static" then
        parser:fail("Top-level names are already 'static' unless marked 'pub'.")
    else
        parser:fail("Expected a declaration, got " .. parser.describe(token) .. ".")
    end
    result.public = public
    return result
end

--- A whole file.
--- @param parser Parser
function ast.TopLevel(parser)
    local list = {}
    if not parser:isEof() then
        repeat
            list[#list + 1] = declaration(parser)
        until not parser:isNext("<newline>")
    end
    if not parser:isEof() then
        parser:fail("Expected the end of the line, got " .. parser.describe(parser:peek()) .. ".")
    end
    return list
end

return ast
