--- Reads C headers, so Cea knows the types of what they declare.
---
--- The C preprocessor expands the headers and lists the macros; a parser built on LuaAst then
--- reads the declarations. Function bodies, initialisers and compiler extensions are skipped.
local LuaAst = require("LuaAst")
local Lexer = require("Lexer")
local Parser = require("Parser")
local types = require("types")
local shell = require("shell")

local rawString = LuaAst.charCombinators.rawString

local punctuation = {
    "{", "}", "(", ")", "[", "]", ";", ",", ":", "...", ".", "->", "?", "#", "##",
    "*", "=", "+", "-", "/", "%", "&", "|", "^", "~", "!", "<", ">", "<<", ">>",
    "<=", ">=", "==", "!=", "&&", "||", "++", "--",
    "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>=",
    ["'"] = rawString("'"),
    ['"'] = rawString('"'),
}

local function set(words)
    local result = {}
    for word in words:gmatch("%S+") do result[word] = true end
    return result
end

-- Extensions that change nothing Cea cares about
local dropped = set [[__extension__ __restrict __restrict__ restrict __inline __inline__ inline volatile
    __volatile__ register auto _Noreturn extern _Thread_local __thread __cdecl __stdcall]]
local droppedWithParentheses = set [[__attribute__ __attribute __asm__ __asm asm __declspec _Alignas
    _Static_assert __nonnull]]
local renamed = { __const = "const", __signed__ = "signed", __signed = "signed" }

local builtinWords = set [[void char short int long float double signed unsigned _Bool _Complex __int128
    _Float16 _Float32 _Float64 _Float128 _Float32x _Float64x __float128 __float80 _Decimal32 _Decimal64
    _Decimal128 __builtin_va_list __bf16 __fp16 __ibm128]]

local opening, closing = set "( [ {", set ") ] }"

--- @return Parser over the tokens of some C, without the extensions Cea skips
local function tokenize(source)
    local lexer = Lexer:new(punctuation, { ppNumbers = true })
    local tokens, tokenTypes = lexer:lex(source)
    local out, outTypes, n = {}, {}, 0
    local i = 1
    while i <= #tokens do
        local token = tokens[i]
        if droppedWithParentheses[token] and tokens[i + 1] == "(" then
            local depth = 0
            repeat
                i = i + 1
                if tokens[i] == "(" then depth = depth + 1 end
                if tokens[i] == ")" then depth = depth - 1 end
            until depth == 0 or tokenTypes[i] == "eof"
        elseif not dropped[token] then
            n = n + 1
            out[n], outTypes[n] = renamed[token] or token, tokenTypes[i]
        end
        i = i + 1
    end
    return Parser:new(out, outTypes)
end

local function skipGroup(parser)
    local depth = 0
    repeat
        local token, tokenType = parser:next()
        if tokenType == "eof" then parser:fail("Unbalanced brackets.") end
        if opening[token] then
            depth = depth + 1
        elseif closing[token] then
            depth = depth - 1
        end
    until depth <= 0
end

--- Skips up to one of the `stops`, stepping over bracketed groups.
local function skipUntil(parser, stops)
    while not stops[parser:peek()] and not parser:isEof() do
        if opening[parser:peek()] then
            skipGroup(parser)
        else
            parser:skip()
        end
    end
end

local function identifier(parser)
    local token, tokenType = parser:peek()
    if tokenType == "identifier" then
        parser:skip()
        return token
    end
end

local specifiers, declarator

local function canonical(words)
    local count = {}
    for _, word in ipairs(words) do count[word] = (count[word] or 0) + 1 end
    local sign = count.unsigned and "unsigned " or ""
    if count.char then
        return (count.signed and "signed " or sign) .. "char"
    elseif count.double then
        return count.long and "long double" or "double"
    elseif count.short then
        return sign .. "short"
    elseif count.long then
        return sign .. (count.long > 1 and "long long" or "long")
    elseif count.__int128 then
        return sign .. "__int128"
    elseif count.int or count.signed or count.unsigned then
        return sign .. "int"
    end
    return table.concat(words, " ")
end

local function newName(env)
    env.anonymous = env.anonymous + 1
    return "?" .. env.anonymous
end

--- `struct` or `union`, after the keyword.
local function structure(parser, env, keyword)
    local tag = identifier(parser)
    if not parser:isNext("{") then
        local name = keyword .. " " .. (tag or newName(env))
        if not env.types[name] then env.types[name] = { struct = { name = name } } end
        return types.named(name)
    end

    local name = tag and keyword .. " " .. tag or newName(env)
    local record = { name = name, fields = {} }
    env.types[name] = { struct = record }
    while not parser:isNext("}") do
        if not parser:isNext(";") then
            local spec = specifiers(parser, env)
            if parser:check(";") then
                -- The fields of an anonymous member belong to the struct around it
                local inner = spec.base.name and spec.base.name:sub(1, 1) == "?" and env.types[spec.base.name]
                for _, field in ipairs(inner and inner.struct and inner.struct.fields or {}) do
                    record.fields[#record.fields + 1] = field
                end
            else
                repeat
                    local fieldName, fieldType = declarator(parser, env, spec.base)
                    if parser:isNext(":") then skipUntil(parser, set ", ; }") end
                    if fieldName then
                        record.fields[#record.fields + 1] = { name = fieldName, type = fieldType }
                    end
                until not parser:isNext(",")
            end
            parser:consume(";")
        end
    end
    return types.named(name)
end

local function enumeration(parser, env)
    local tag = identifier(parser)
    local name = tag and "enum " .. tag or newName(env)
    env.types[name] = { enum = true }
    if parser:isNext("{") then
        while not parser:isNext("}") do
            local value = identifier(parser) or parser:fail("Expected an enum value.")
            env.values[value] = { cname = value, type = types.named("int"), constant = true }
            if parser:isNext("=") then skipUntil(parser, set ", }") end
            parser:isNext(",")
        end
    end
    return types.named(name)
end

--- The words before a declarator: `typedef const unsigned long`.
--- @return { typedef: boolean, base: table }
function specifiers(parser, env)
    local words, base, typedef, const = {}, nil, false, false
    while true do
        local token, tokenType = parser:peek()
        if token == "typedef" then
            typedef = true
            parser:skip()
        elseif token == "static" or token == "_Atomic" then
            parser:skip()
        elseif token == "const" then
            const = true
            parser:skip()
        elseif builtinWords[token] then
            words[#words + 1] = token
            parser:skip()
        elseif token == "struct" or token == "union" then
            parser:skip()
            base = structure(parser, env, token)
        elseif token == "enum" then
            parser:skip()
            base = enumeration(parser, env)
        elseif token == "__typeof__" or token == "typeof" then
            parser:skip()
            skipGroup(parser)
            base = types.named(newName(env))
        elseif tokenType == "identifier" and not base and #words == 0 and env.types[token] then
            base = types.named(token)
            parser:skip()
        else
            break
        end
    end
    if #words > 0 then base = types.named(canonical(words)) end
    if not base then parser:fail("Expected a type.") end
    if const and base.kind == "named" then base = types.named("const " .. base.name) end
    return { typedef = typedef, base = base }
end

local function parameters(parser, env)
    if parser:isNext(")") then return {}, true end -- `()` says nothing about the arguments
    if parser:check("void") and parser:peek(1) == ")" then
        parser:skip()
        parser:skip()
        return {}, false
    end
    local params, variadic = {}, false
    repeat
        if parser:isNext("...") then
            variadic = true
        else
            local spec = specifiers(parser, env)
            local _, t = declarator(parser, env, spec.base)
            if t.kind == "array" then t = types.pointer(t.of) end
            if t.kind == "function" and t.bare then t = types.pointer(t) end
            params[#params + 1] = t
        end
    until not parser:isNext(",")
    parser:consume(")")
    return params, variadic
end

local function suffixes(parser, env, base)
    local list = {}
    while true do
        if parser:isNext("[") then
            local start = parser.pos
            skipUntil(parser, set "]")
            local size = ""
            if parser.pos == start + 1 then size = parser.tokens[start] end
            parser:consume("]")
            list[#list + 1] = { size = size }
        elseif parser:isNext("(") then
            local params, variadic = parameters(parser, env)
            list[#list + 1] = { params = params, variadic = variadic }
        else
            break
        end
    end
    for i = #list, 1, -1 do
        local suffix = list[i]
        if suffix.size then
            base = types.array(base, suffix.size)
        else
            base = types.fn(suffix.params, base, suffix.variadic)
            base.bare = true
        end
    end
    return base
end

--- Whether the `(` here wraps a name, as in `(*handler)(int)`, rather than listing parameters.
local function isGrouped(parser, env)
    if not parser:check("(") then return false end
    local token, tokenType = parser:peek(1)
    if token == "*" or token == "(" then return true end
    local after = parser:peek(2)
    return tokenType == "identifier" and not env.types[token] and not builtinWords[token]
        and (after == ")" or after == "(" or after == "[")
end

--- @return string? name, table type
function declarator(parser, env, base)
    while parser:isNext("*") do
        base = types.pointer(base)
        while parser:isNext("const") do end
    end
    if isGrouped(parser, env) then
        -- What follows the group applies first: read it, then come back inside
        local open = parser.pos
        skipGroup(parser)
        local outer = suffixes(parser, env, base)
        local after = parser.pos
        parser.pos = open + 1
        local name, t = declarator(parser, env, outer)
        parser:consume(")")
        parser.pos = after
        return name, t
    end
    local name = identifier(parser)
    return name, suffixes(parser, env, base)
end

local function declaration(parser, env)
    if parser:isNext(";") then return end
    local spec = specifiers(parser, env)
    if parser:isNext(";") then return end
    repeat
        local name, t = declarator(parser, env, spec.base)
        if not name then parser:fail("Expected a name.") end
        if spec.typedef then
            if not (t.kind == "named" and t.name == name) then
                env.types[name] = { alias = t }
                -- Call an anonymous struct by its typedef in messages
                local entry = t.kind == "named" and t.name:sub(1, 1) == "?" and env.types[t.name]
                if entry and entry.struct then entry.struct.name = name end
            end
        else
            env.values[name] = { cname = name, type = t }
        end
        if parser:isNext("=") then skipUntil(parser, set ", ;") end
        if parser:check("{") then
            skipGroup(parser) -- the body of an inline function
            return
        end
    until not parser:isNext(",")
    parser:consume(";")
end

--- Replaces private names such as `__off_t` with what they stand for, so the output is portable.
--- @return table? type nil if the type has no name that could be written
local function public(env, t, seen)
    if t.kind == "named" then
        local name = types.stripped(t.name)
        if name == "__builtin_va_list" or not (name:find("^__") or name:find("^_%u") or name:find("^%?")) then
            return t
        end
        local entry = env.types[name]
        if entry and entry.alias and not seen[name] then
            seen[name] = true
            local result = public(env, entry.alias, seen)
            seen[name] = nil
            return result
        end
        if name:find("^%?") then return nil end
        return t
    elseif t.kind == "pointer" then
        local to = public(env, t.to, seen)
        return to and types.pointer(to)
    elseif t.kind == "array" then
        local of = public(env, t.of, seen)
        return of and types.array(of, t.size)
    end
    local result = public(env, t.result, seen)
    if not result then return nil end
    local params = {}
    for i, param in ipairs(t.params) do
        params[i] = public(env, param, seen)
        if not params[i] then return nil end
    end
    local fn = types.fn(params, result, t.variadic)
    fn.bare = t.bare
    return fn
end

--- @param source string preprocessed C
--- @return table env { types, values }, with `skipped` counting declarations that weren't understood
local function declarations(source)
    local env = { types = {}, values = {}, anonymous = 0, skipped = 0 }
    env.types.__builtin_va_list = {}
    local parser = tokenize((source:gsub("\n%s*#[^\n]*", "\n"):gsub("^%s*#[^\n]*", "")))
    while not parser:isEof() do
        local start = parser.pos
        local ok = parser:try(function(p) declaration(p, env) end)
        if not ok then
            env.skipped = env.skipped + 1
            parser.pos = start
            while not parser:isEof() do
                local token = parser:peek()
                if token == "{" then
                    skipGroup(parser)
                    parser:isNext(";")
                    break
                elseif opening[token] then
                    skipGroup(parser)
                else
                    parser:skip()
                    if token == ";" then break end
                end
            end
        end
    end

    for _, value in pairs(env.values) do
        value.type = value.type and public(env, value.type, {})
    end
    for _, entry in pairs(env.types) do
        for _, field in ipairs(entry.struct and entry.struct.fields or {}) do
            field.type = field.type and public(env, field.type, {})
        end
    end
    return env
end

local function macroDefinitions(source)
    local macros = {}
    for line in source:gmatch("[^\n]+") do
        local name, rest = line:match("^#define ([%a_][%w_]*)(.*)$")
        if name then
            local params = rest:match("^%b()")
            if params then rest = rest:sub(#params + 1) end
            macros[name] = { params = params, body = rest:match("^%s*(.-)%s*$") }
        end
    end
    return macros
end

local cache = {}

--- @param includes string[] each `<name.h>` or `"name.h"`
--- @param dirs string[] where to look for headers
--- @return table? env { types, values, macros }, string? error
local function load(includes, dirs)
    local key = table.concat(includes, "\n") .. "\0" .. table.concat(dirs, "\n")
    if cache[key] then return cache[key] end
    if #includes == 0 then
        return { types = {}, values = {}, macros = {} }
    end

    local lines = {}
    for i, include in ipairs(includes) do
        lines[i] = "#include " .. include
    end
    local expanded, message = shell.preprocess(table.concat(lines, "\n") .. "\n", dirs, "-E -P")
    if not expanded then return nil, message end

    local env = declarations(expanded)
    env.macros = macroDefinitions(assert(shell.preprocess(table.concat(lines, "\n") .. "\n", dirs, "-dM -E")))
    cache[key] = env
    return env
end

-- Macros

local precedence = {
    ["||"] = 1, ["&&"] = 2, ["|"] = 3, ["^"] = 4, ["&"] = 5, ["=="] = 6, ["!="] = 6,
    ["<"] = 7, [">"] = 7, ["<="] = 7, [">="] = 7, ["<<"] = 8, [">>"] = 8,
    ["+"] = 9, ["-"] = 9, ["*"] = 10, ["/"] = 10, ["%"] = 10,
}

local builtinResults = {
    __builtin_inff = "float", __builtin_huge_valf = "float", __builtin_nanf = "float",
    __builtin_inf = "double", __builtin_huge_val = "double", __builtin_nan = "double",
    __builtin_infl = "long double", __builtin_huge_vall = "long double",
}

--- The type of a C constant expression, which is what object-like macros expand to.
local function expressionType(parser, env, typeOf, minimum)
    local function unary()
        local token, tokenType = parser:next()
        if token == "(" then
            local following = parser:peek()
            if builtinWords[following] or env.types[following] or following == "struct" or following == "const" then
                local spec = specifiers(parser, env)
                local _, t = declarator(parser, env, spec.base)
                parser:consume(")")
                unary()
                return public(env, t, {})
            end
            local t = expressionType(parser, env, typeOf, 1)
            parser:consume(")")
            return t
        elseif token == "-" or token == "+" or token == "~" then
            local t = unary()
            return t and types.usual(env.types, t, t)
        elseif token == "!" then
            unary()
            return types.named("int")
        elseif token == "*" then
            local t = unary()
            local resolved = t and types.resolve(env.types, t)
            return resolved and resolved.kind == "pointer" and resolved.to or nil
        elseif token == "&" then
            local t = unary()
            return t and types.pointer(t)
        elseif token == "sizeof" then
            skipGroup(parser)
            return types.named("size_t")
        elseif tokenType == "number" then
            return types.literal(token)
        elseif tokenType == "string" then
            return token:sub(1, 1) == "'" and types.named("int") or types.pointer(types.named("char"))
        elseif tokenType == "identifier" then
            if parser:check("(") then
                skipGroup(parser)
                if builtinResults[token] then return types.named(builtinResults[token]) end
                local value = env.values[token]
                return value and value.type and value.type.kind == "function" and value.type.result or nil
            end
            local value = env.values[token]
            if value then return value.type end
            return typeOf(token)
        end
        parser:fail("Not a constant expression.")
    end

    local left = unary()
    while true do
        local operator = parser:peek()
        local level = precedence[operator]
        if not level or level < minimum then return left end
        parser:skip()
        local right = expressionType(parser, env, typeOf, level + 1)
        if level <= 2 or level == 6 or level == 7 then
            left = types.named("int")
        else
            left = left and right and types.usual(env.types, left, right)
        end
    end
end

--- @return fun(name: string): table? the type of an object-like macro, if it can be worked out
local function macroTyper(env)
    local known = {}
    local function typeOf(name)
        if known[name] ~= nil then return known[name] or nil end
        local macro = env.macros[name]
        if not macro or macro.params or macro.body == "" then return nil end
        known[name] = false -- guards against a macro that names itself
        local ok, result = pcall(function()
            local parser = tokenize(macro.body)
            local t = expressionType(parser, env, typeOf, 1)
            return parser:isEof() and t or nil
        end)
        if not ok and not LuaAst.ParseError.is(result) then error(result, 0) end
        known[name] = ok and result or false
        return ok and result or nil
    end
    return typeOf
end

return { load = load, macroTyper = macroTyper, declarations = declarations }
