package.path = "./LuaAst/?.lua;" .. package.path

local LuaAst = require("LuaAst")
local ast = require("ast")
local pprint = require("pprint")

local charCombinators = LuaAst.charCombinators

local function readFile(path)
    local file = io.open(path, "r")
    if not file then return nil end
    local content = file:read("*a")
    file:close()
    return content
end

local tokens = {
    -- operators
    "+",
    "+=",
    "++",
    "-",
    "-=",
    "--",
    "*",
    "*=",
    "/",
    "/=",
    "%",
    "%=",
    "|",
    "|=",
    "&",
    "&=",
    "^",
    "^=",
    "~", -- unary bitwise not
    "<",
    ">",
    "=",
    "==",
    "!=",
    "<=",
    ">=",
    ":",
    "?",
    ":>",
    ":>>",
    -- keywords
    -- expression keywords
    "as",
    "and",
    "or",
    "not",
    "do",
    "if",
    "else",
    "elseif",
    "switch",
    "case",
    "default",
    "for",
    "in",
    "while",
    "loop",
    "with",
    "return",
    "break",
    "continue",
    "true",
    "false",
    -- C type keywords
    "unsigned",
    "signed",
    -- statement keywords
    "pub",
    "fn",
    "type",
    "struct",
    "enum",
    "union",
    "let",
    "const",
    "static",
    -- misc punctuation
    "(",
    ")",
    "[",
    "]",
    "{",
    "}",
    ".",
    ",",
    "->",
    ["'"] = charCombinators.singleCharString("'"),
    ["\""] = charCombinators.string("\""),
}

pprint(LuaAst.parse(assert(readFile("test.cea")), tokens, ast.TopLevel))
