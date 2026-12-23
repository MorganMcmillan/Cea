--- Types: how they are written in Cea, declared in C, and combined.
---
--- A type is one of
---   { kind = "named", name = "int" }          builtin, alias, struct or C type, maybe prefixed by "const "
---   { kind = "pointer", to = type }
---   { kind = "array", of = type, size = "4" }  size "" when unknown
---   { kind = "function", params, result, variadic, bare }  a function pointer (`bare` while a C header
---                                                          is still describing the function itself)
--- and a type that could not be determined is nil.

local types = {}

function types.named(name)
    return { kind = "named", name = name }
end

function types.pointer(to)
    if to.kind == "function" and to.bare then
        return { kind = "function", params = to.params, result = to.result, variadic = to.variadic }
    end
    return { kind = "pointer", to = to }
end

function types.array(of, size)
    return { kind = "array", of = of, size = size }
end

function types.fn(params, result, variadic)
    return { kind = "function", params = params, result = result, variadic = variadic }
end

local declare

--- C declarations wrap around the name (`int (*x[4])(void)`): declare whatever is inside the type.
--- `declare(t, "")` is the bare type, as used in a cast.
function declare(t, inner)
    if t.kind == "named" then
        if inner == "" then return t.name end
        return t.name .. " " .. inner
    elseif t.kind == "pointer" then
        return declare(t.to, "*" .. inner)
    elseif t.kind == "array" then
        if inner:sub(1, 1) == "*" then inner = "(" .. inner .. ")" end
        return declare(t.of, inner .. "[" .. t.size .. "]")
    end
    local params = {}
    for i, param in ipairs(t.params) do
        params[i] = declare(param, "")
    end
    if t.variadic then
        if #params > 0 then params[#params + 1] = "..." end
    elseif #params == 0 then
        params[1] = "void"
    end
    return declare(t.result, "(*" .. inner .. ")(" .. table.concat(params, ", ") .. ")")
end

types.declare = declare

function types.string(t)
    return declare(t, "")
end

local function stripped(name)
    return (name:gsub("^const ", ""):gsub("^volatile ", ""))
end

types.stripped = stripped

--- The type without its own `const`.
function types.unconst(t)
    if t.kind == "named" and t.name ~= stripped(t.name) then
        return types.named(stripped(t.name))
    end
    return t
end

--- Follows aliases to the type they stand for. `env` maps type names to what they are.
function types.resolve(env, t)
    while t and t.kind == "named" do
        local entry = env[stripped(t.name)]
        if not entry or not entry.alias then break end
        t = entry.alias
    end
    return t
end

--- Arrays turn into pointers when used as values.
function types.decay(env, t)
    local resolved = t and types.resolve(env, t)
    if resolved and resolved.kind == "array" then
        return types.pointer(resolved.of)
    end
    return t
end

--- The struct or union record behind a type, if it is one.
function types.record(env, t)
    local resolved = t and types.resolve(env, t)
    if resolved and resolved.kind == "named" then
        local entry = env[stripped(resolved.name)]
        return entry and entry.struct
    end
end

function types.isVoid(env, t)
    local resolved = t and types.resolve(env, t)
    return resolved ~= nil and resolved.kind == "named" and stripped(resolved.name) == "void"
end

-- Arithmetic

local integerWords = { char = true, short = true, int = true, long = true, signed = true, unsigned = true }

--- @return { float: boolean, rank: integer, unsigned: boolean }? how C treats this type in arithmetic
local function arithmetic(env, t)
    local resolved = t and types.resolve(env, t)
    if not resolved or resolved.kind ~= "named" then return end
    local name = stripped(resolved.name)

    if name == "bool" or name == "_Bool" then return { rank = 0, unsigned = true } end
    if name == "size_t" then return { rank = 4, unsigned = true } end
    if name == "ptrdiff_t" then return { rank = 4, unsigned = false } end
    local entry = env[name]
    if (entry and entry.enum) or name:match("^enum ") then return { rank = 3, unsigned = false } end

    local count, float = {}, nil
    for word in name:gmatch("%S+") do
        if word == "float" or word == "double" then
            float = word
        elseif not integerWords[word] then
            return
        end
        count[word] = (count[word] or 0) + 1
    end
    if float then
        local rank = float == "float" and 1 or count.long and 3 or 2
        return { float = true, rank = rank }
    end
    local rank = count.char and 1 or count.short and 2 or count.long == 2 and 5 or count.long and 4 or 3
    return { rank = rank, unsigned = count.unsigned ~= nil }
end

types.arithmetic = arithmetic

-- shortcut: assumes LP64 widths for mixed signedness, revisit for 32-bit or Windows targets
local bits = { [3] = 32, [4] = 64, [5] = 64 }

local function promote(a)
    if a.rank < 3 then return { rank = 3, unsigned = false } end
    return a
end

local function same(a, b)
    return a.rank == b.rank and not a.float == not b.float and not a.unsigned == not b.unsigned
end

local integerNames = { [3] = "int", [4] = "long", [5] = "long long" }
local floatNames = { "float", "double", "long double" }

--- C's usual arithmetic conversions, keeping the name of the operand that wins (`size_t` stays `size_t`).
function types.usual(env, a, b)
    local x, y = arithmetic(env, a), arithmetic(env, b)
    if not x or not y then return end

    local result
    if x.float or y.float then
        if not x.float then
            result = y
        elseif not y.float then
            result = x
        else
            result = x.rank >= y.rank and x or y
        end
    else
        local p, q = promote(x), promote(y)
        if not p.unsigned == not q.unsigned then
            result = p.rank >= q.rank and p or q
        else
            local u, s = p, q
            if q.unsigned then u, s = q, p end
            if u.rank >= s.rank then
                result = u
            elseif bits[s.rank] > bits[u.rank] then
                result = s
            else
                result = { rank = s.rank, unsigned = true }
            end
        end
    end

    if same(result, x) then return types.unconst(a) end
    if same(result, y) then return types.unconst(b) end
    if result.float then return types.named(floatNames[result.rank]) end
    return types.named((result.unsigned and "unsigned " or "") .. integerNames[result.rank])
end

local function withoutConst(t)
    return (types.string(t):gsub("const ", ""))
end

--- The one type two branches of an expression both produce, or nil.
function types.unify(env, a, b)
    if not a or not b then return end
    if types.string(types.unconst(a)) == types.string(types.unconst(b)) then return a end

    local usual = types.usual(env, a, b)
    if usual then return usual end

    local p, q = types.decay(env, a), types.decay(env, b)
    local rp, rq = types.resolve(env, p), types.resolve(env, q)
    if rp.kind == "pointer" and rq.kind == "pointer" then
        if types.isVoid(env, rp.to) then return q end
        if types.isVoid(env, rq.to) then return p end
        if withoutConst(p) == withoutConst(q) then
            return types.string(p):find("const ") and p or q
        end
    end
end

--- The type of a C number literal.
--- @param lexeme string
function types.literal(lexeme)
    local hex = lexeme:match("^0[xX]")
    local suffix = lexeme:match(hex and "[uUlL]*$" or "[uUlLfF]*$"):lower()

    if not hex and (lexeme:find("%.") or lexeme:find("[eE]")) then
        return types.named(suffix == "f" and "float" or suffix == "l" and "long double" or "double")
    end

    local unsigned = suffix:find("u") ~= nil
    local longs = select(2, suffix:gsub("l", ""))
    local name = longs >= 2 and "long long" or longs == 1 and "long" or "int"
    if longs == 0 then
        local value = tonumber((lexeme:gsub("[uUlL]+$", "")))
        if value and value > 4294967295 then
            name = "long long"
        elseif value and value > 2147483647 and not unsigned then
            if hex then unsigned = true else name = "long long" end
        end
    end
    return types.named((unsigned and "unsigned " or "") .. name)
end

-- The Cea syntax of types

local tags = { unsigned = true, signed = true, struct = true, enum = true, union = true }

local parse

--- A type without array suffixes.
--- @param parser Parser
local function parseAtom(parser)
    local token, tokenType = parser:peek()

    if token == "*" then
        parser:skip()
        return types.pointer(parseAtom(parser))
    elseif token == "(" then
        parser:skip()
        local inner = parse(parser)
        parser:consume(")")
        return inner
    elseif token == "fn" then
        parser:skip()
        parser:consume("(")
        local params = {}
        if not parser:isNext(")") then
            repeat
                params[#params + 1] = parse(parser)
            until not parser:isNext(",")
            parser:consume(")")
        end
        local result = parser:isNext(":") and parse(parser) or types.named("void")
        return types.fn(params, result)
    end

    local words = {}
    local const = token == "const"
    if const then
        parser:skip()
        words[1] = token
        token, tokenType = parser:peek()
    end
    if tags[token] then
        parser:skip()
        words[#words + 1] = token
        token, tokenType = parser:peek()
    end
    while tokenType == "identifier" do
        words[#words + 1] = token
        parser:skip()
        token, tokenType = parser:peek()
    end

    if #words == (const and 1 or 0) then
        parser:fail("Expected a type, got " .. parser.describe(token) .. ".")
    end
    return types.named(table.concat(words, " "))
end

--- Array suffixes apply to everything on their left, so `*T[4]` is four pointers, as in C.
--- @param parser Parser
function parse(parser)
    local result = parseAtom(parser)
    local sizes = {}
    while parser:isNext("[") do
        local size, tokenType = parser:peek()
        if tokenType == "number" or tokenType == "identifier" then
            parser:skip()
        else
            size = ""
        end
        parser:consume("]")
        sizes[#sizes + 1] = size
    end
    -- The first suffix is the outermost array, so wrap from the last one
    for i = #sizes, 1, -1 do
        result = types.array(result, sizes[i])
    end
    return result
end

types.parse = parse

return types
