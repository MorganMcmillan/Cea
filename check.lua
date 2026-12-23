--- Gives the syntax tree its meaning: resolves names, infers types and writes C.
---
--- Every expression node has `compile(ctx, expected)`, returning C code and its type (nil when
--- it can't be known). Anything an expression needs done first, such as running a block used as a
--- value, is written to `ctx.out` before the statement that uses the code.
local LuaAst = require("LuaAst")
local ast = require("ast")
local types = require("types")
local Scope = require("Scope")
local Writer = require("Writer")
local cheader = require("cheader")

local ParseError = LuaAst.ParseError

local function fail(ctx, message)
    error(ParseError.new(message, ctx.line or 1, ctx.col or 1), 0)
end

--- Moves error messages and `#line` directives to `node`.
local function visit(ctx, node)
    ctx.line, ctx.col = node.line or ctx.line, node.col or ctx.col
    ctx.out.source = ctx.line
end

local function child(ctx, changes)
    local result = {}
    for key, value in pairs(ctx) do result[key] = value end
    for key, value in pairs(changes or {}) do result[key] = value end
    return result
end

local function inBlock(ctx, changes)
    changes = changes or {}
    changes.scope = changes.scope or Scope:new(ctx.scope)
    return child(ctx, changes)
end

local function temporary(ctx, prefix)
    ctx.module.counter = ctx.module.counter + 1
    return "_" .. prefix .. ctx.module.counter
end

local intType, boolType = types.named("int"), types.named("bool")

-- Types

local builtin = {}
for word in ([[void char short int long signed unsigned float double bool _Bool size_t ptrdiff_t
    const volatile]]):gmatch("%S+") do
    builtin[word] = true
end

--- Rejects types that neither Cea, C nor an included header define.
local function checkType(ctx, t)
    if t.kind == "pointer" then
        checkType(ctx, t.to)
    elseif t.kind == "array" then
        checkType(ctx, t.of)
    elseif t.kind == "function" then
        checkType(ctx, t.result)
        for _, param in ipairs(t.params) do checkType(ctx, param) end
    else
        local name = types.stripped(t.name)
        if ctx.module.types[name] then
            return
        end
        for word in name:gmatch("%S+") do
            if not builtin[word] then
                fail(ctx, "Unknown type '" .. name .. "'.")
            end
        end
    end
end

local function declare(t, name)
    return types.declare(t, name)
end

--- A declaration with `const` applying to the name itself, not what it points to.
local function declareConst(t, name)
    if t.kind == "named" then
        local text = declare(t, name)
        return text:find("^const ") and text or "const " .. text
    end
    return declare(t, "const " .. name)
end

local function describe(t)
    return t and types.string(t) or "an unknown type"
end

-- Names

local function lookup(ctx, name)
    local symbol = ctx.scope:lookup(name)
    if symbol and symbol == ctx.hidden then
        fail(ctx, "'" .. name .. "' cannot be initialised from the outer '" .. name .. "' it hides.")
    end
    if symbol and symbol.resolve then symbol.resolve(ctx) end
    return symbol
end

local function declareName(ctx, name, symbol)
    if ctx.scope.names[name] then
        fail(ctx, "'" .. name .. "' is already declared in this block.")
    end
    ctx.scope:declare(name, symbol)
end

-- Expressions

--- @return string code, table? type
local function compile(ctx, node, expected)
    return node:compile(ctx, expected)
end

--- Compiles an expression whose setup code must be kept apart from what comes before it.
local function compileAside(ctx, node, expected)
    local code, t
    local setup = ctx.out:capture(function()
        code, t = compile(ctx, node, expected)
    end)
    return code, t, setup
end

function ast.Identifier:compile(ctx)
    local symbol = lookup(ctx, self.value)
    if symbol then
        return symbol.cname, symbol.type
    end
    local macro = ctx.module.macros[self.value]
    if macro then
        if macro.params then
            fail(ctx, "'" .. self.value .. "' is a macro that takes arguments.")
        end
        return self.value, ctx.module.macroType(self.value)
    end
    if ctx.module.types[self.value] then
        fail(ctx, "'" .. self.value .. "' is a type, not a value.")
    end
    fail(ctx, "'" .. self.value .. "' is not declared.")
end

function ast.Number:compile()
    return self.lexeme, types.literal(self.lexeme)
end

function ast.String:compile()
    if self.value:sub(1, 1) == "'" then
        return self.value, types.named("char")
    end
    return self.value, types.pointer(types.named("char"))
end

function ast.Boolean:compile()
    return self.value, boolType
end

function ast.Parenthesized:compile(ctx, expected)
    local code, t = compile(ctx, self.inner, expected)
    return "(" .. code .. ")", t
end

local function selfType(ctx)
    if not ctx.self then fail(ctx, "'@' only means something inside a method.") end
    return types.pointer(types.named(ctx.self.name))
end

function ast.Self:compile(ctx)
    return "self", selfType(ctx)
end

local function field(ctx, record, name)
    for _, candidate in ipairs(record.fields) do
        if candidate.name == name then return candidate.type end
    end
    if record.methods and record.methods[name] then
        fail(ctx, "'" .. name .. "' is a method. Call it, as in 'value\\" .. name .. "()'.")
    end
    fail(ctx, "'" .. record.name .. "' has no field '" .. name .. "'.")
end

--- `code.name` or `code->name`, checking the field exists when the struct is known.
local function access(ctx, code, t, name, arrow)
    local resolved = t and types.resolve(ctx.module.types, t)
    local result
    if resolved then
        if arrow then
            if resolved.kind == "pointer" or resolved.kind == "array" then
                resolved = types.resolve(ctx.module.types, resolved.kind == "pointer" and resolved.to or resolved.of)
            else
                fail(ctx, "'->' needs a pointer, not " .. describe(t) .. ". Use '.'.")
            end
        elseif resolved.kind == "pointer" then
            fail(ctx, "'" .. code .. "' is a pointer. Use '->' to reach '" .. name .. "'.")
        end
        local record = types.record(ctx.module.types, resolved)
        if record and record.fields then
            result = field(ctx, record, name)
        end
    end
    return code .. (arrow and "->" or ".") .. name, result
end

function ast.SelfMember:compile(ctx)
    local pointer = selfType(ctx)
    return access(ctx, "self", pointer, self.member, true)
end

function ast.WithField:compile(ctx)
    local target = ctx.with
    if not target then
        fail(ctx, "'." .. self.member .. "' needs a 'with' block around it.")
    end
    return access(ctx, target.code, target.type, self.member, target.arrow)
end

function ast.Member:compile(ctx)
    local code, t = compile(ctx, self.operand)
    return access(ctx, code, t, self.member, false)
end

function ast.DerefMember:compile(ctx)
    local code, t = compile(ctx, self.operand)
    return access(ctx, code, t, self.member, true)
end

function ast.MethodRef:compile(ctx)
    fail(ctx, "A method must be called: write '\\" .. self.member .. "()'.")
end

function ast.Index:compile(ctx)
    local code, t = compile(ctx, self.operand)
    local index = compile(ctx, self.index, intType)
    local resolved = t and types.resolve(ctx.module.types, t)
    local element
    if resolved then
        if resolved.kind == "array" then
            element = resolved.of
        elseif resolved.kind == "pointer" then
            element = resolved.to
        else
            fail(ctx, "Cannot index " .. describe(t) .. ".")
        end
    end
    return code .. "[" .. index .. "]", element
end

function ast.Cast:compile(ctx)
    checkType(ctx, self.type)
    local code = compile(ctx, self.operand, self.type)
    return "((" .. types.string(self.type) .. ") " .. code .. ")", self.type
end

function ast.Prefix:compile(ctx, expected)
    local operator = self.operator
    local inner = expected
    if operator == "*" then
        inner = expected and types.pointer(expected)
    elseif operator == "&" then
        inner = expected and expected.kind == "pointer" and expected.to or nil
    end
    local code, t = compile(ctx, self.operand, inner)
    local env = ctx.module.types

    local result
    if operator == "not" then
        operator, result = "!", boolType
    elseif operator == "&" then
        result = t and types.pointer(t)
    elseif operator == "*" then
        local resolved = t and types.resolve(env, t)
        if resolved then
            if resolved.kind == "pointer" then
                result = resolved.to
            elseif resolved.kind == "array" then
                result = resolved.of
            elseif resolved.kind == "function" then
                result = t
            else
                fail(ctx, "Cannot dereference " .. describe(t) .. ".")
            end
        end
    elseif operator == "++" or operator == "--" then
        result = t
    else
        result = t and types.usual(env, t, t)
    end

    -- `- -x` must not turn into `--x`
    if code:sub(1, 1) == operator:sub(-1) and operator:find("^[-+&]") then
        code = " " .. code
    end
    return operator .. code, result
end

function ast.Postfix:compile(ctx)
    local code, t = compile(ctx, self.operand)
    return code .. self.operator, t
end

local comparisons = { ["=="] = true, ["!="] = true, ["<"] = true, [">"] = true, ["<="] = true, [">="] = true }
local logical = { ["and"] = "&&", ["or"] = "||" }

local function arithmeticResult(ctx, operator, left, right)
    if not left or not right then return end
    local env = ctx.module.types
    local l = types.resolve(env, types.decay(env, left))
    local r = types.resolve(env, types.decay(env, right))
    if operator == "<<" or operator == ">>" then
        return types.usual(env, left, left)
    end
    if operator == "+" or operator == "-" then
        if l.kind == "pointer" and r.kind == "pointer" then
            return types.named("ptrdiff_t")
        elseif l.kind == "pointer" then
            return types.decay(env, left)
        elseif r.kind == "pointer" then
            return types.decay(env, right)
        end
    end
    return types.usual(env, left, right)
end

function ast.Binary:compile(ctx, expected)
    local operator = self.operator

    if operator == ":>" or operator == ":>>" then
        local call = self.right
        if call.__name ~= "Call" then
            fail(ctx, "The right side of '" .. operator .. "' must be a call.")
        end
        local args = {}
        for i, arg in ipairs(call.args) do args[i] = arg end
        table.insert(args, operator == ":>" and 1 or #args + 1, self.left)
        return compile(ctx, ast.Call:create { operand = call.operand, args = args }, expected)
    end

    if logical[operator] then
        local left = compile(ctx, self.left, boolType)
        local right, _, setup = compileAside(ctx, self.right, boolType)
        if #setup == 0 then
            return left .. " " .. logical[operator] .. " " .. right, boolType
        end
        -- The right side needs statements, which may only run if C would have evaluated it
        local result = temporary(ctx, "t")
        ctx.out:line("bool " .. result .. " = " .. left .. ";")
        ctx.out:block("if (" .. (operator == "or" and "!" or "") .. result .. ")", function()
            ctx.out:append(setup)
            ctx.out:line(result .. " = " .. right .. ";")
        end)
        return result, boolType
    end

    local left, leftType = compile(ctx, self.left)
    local right, rightType = compile(ctx, self.right, leftType)
    local result
    if comparisons[operator] then
        result = boolType
    else
        result = arithmeticResult(ctx, operator, leftType, rightType)
    end
    return left .. " " .. operator .. " " .. right, result
end

function ast.Ternary:compile(ctx, expected)
    local condition = compile(ctx, self.operand, boolType)
    local first, firstType, firstSetup = compileAside(ctx, self.thenValue, expected)
    local second, secondType, secondSetup = compileAside(ctx, self.elseValue, expected)
    local result = types.unify(ctx.module.types, firstType, secondType)
    if #firstSetup == 0 and #secondSetup == 0 then
        return condition .. " ? " .. first .. " : " .. second, result
    end

    result = expected or result
    if not result then fail(ctx, "Cannot infer the type of this '?:'. Annotate what it is assigned to.") end
    local name = temporary(ctx, "t")
    ctx.out:line(declare(result, name) .. ";")
    ctx.out:block("if (" .. condition .. ")", function()
        ctx.out:append(firstSetup)
        ctx.out:line(name .. " = " .. first .. ";")
    end)
    ctx.out:block("else", function()
        ctx.out:append(secondSetup)
        ctx.out:line(name .. " = " .. second .. ";")
    end)
    return name, result
end

function ast.SizeOf:compile(ctx)
    local result = types.named("size_t")
    if self.value then
        -- Prefer the type reading only if the value reading names something that isn't a value
        local base = self.value
        while base.operand do base = base.operand end
        local isValue = base.__name ~= "Identifier"
            or ctx.scope:lookup(base.value) or ctx.module.macros[base.value]
        if isValue or not self.type then
            local code = compile(ctx, self.value)
            return "sizeof(" .. code .. ")", result
        end
    end
    checkType(ctx, self.type)
    return "sizeof(" .. types.string(self.type) .. ")", result
end

-- Literals

local function braces(items)
    if #items == 0 then return "{0}" end
    return "{ " .. table.concat(items, ", ") .. " }"
end

--- The code for a value used to initialise a variable, where literals don't need a cast.
local function initializer(ctx, node, expected)
    if node.__name == "BraceLiteral" or node.__name == "ListLiteral" then
        return node:initializer(ctx, expected)
    end
    return compile(ctx, node, expected)
end

function ast.BraceLiteral:initializer(ctx, expected)
    local record = expected and types.record(ctx.module.types, expected)
    if expected and not record then
        fail(ctx, "A '{...}' literal needs a struct type, not " .. describe(expected) .. ".")
    end
    local items = {}
    for i, entry in ipairs(self.fields) do
        local fieldType = record and record.fields and field(ctx, record, entry.name)
        items[i] = "." .. entry.name .. " = " .. initializer(ctx, entry.value, fieldType)
    end
    return braces(items), expected
end

function ast.BraceLiteral:compile(ctx, expected)
    if not expected then
        fail(ctx, "Cannot tell which struct this is. Write 'Name {...}'.")
    end
    local t = types.unconst(expected)
    return "(" .. types.string(t) .. ")" .. self:initializer(ctx, t), t
end

--- @return string code, table type an array type as long as the list
function ast.ListLiteral:initializer(ctx, expected)
    local resolved = expected and types.resolve(ctx.module.types, expected)
    local element = resolved and (resolved.kind == "array" and resolved.of or resolved.kind == "pointer" and resolved.to)
    if expected and not element then
        fail(ctx, "A '[...]' literal cannot initialise " .. describe(expected) .. ".")
    end

    local items, unified = {}, element
    for i, value in ipairs(self.values) do
        local code, t = initializer(ctx, value, element)
        items[i] = code
        if not element then
            unified = i == 1 and types.decay(ctx.module.types, t) or types.unify(ctx.module.types, unified, t)
            if value.__name == "ListLiteral" then unified = i == 1 and t or unified end
            if not unified then fail(ctx, "Cannot infer the element type of this list. Annotate it.") end
        end
    end
    if not unified then fail(ctx, "Cannot infer the type of an empty list. Annotate it.") end
    return braces(items), types.array(unified, tostring(#items))
end

function ast.ListLiteral:compile(ctx, expected)
    local code, t = self:initializer(ctx, expected)
    return "(" .. types.string(t) .. ")" .. code, t
end

-- Calls

--- C functions that never come back, so may end a function that has to return something.
local noreturn = { exit = true, abort = true, _Exit = true }

local function arguments(ctx, args, params, passUnknown)
    local codes = {}
    for i, arg in ipairs(args) do
        -- Macros such as `va_arg` and `offsetof` take types and field names
        if passUnknown and arg.__name == "Identifier" and not ctx.scope:lookup(arg.value)
            and not ctx.module.macros[arg.value] then
            codes[i] = arg.value
        else
            codes[i] = compile(ctx, arg, params and params[i])
        end
    end
    return table.concat(codes, ", ")
end

local function method(ctx, record, name)
    local symbol = record.methods and record.methods[name]
    if symbol and symbol.resolve then symbol.resolve(ctx) end
    return symbol
end

local function isLvalue(node)
    local name = node.__name
    if name == "Parenthesized" then return isLvalue(node.inner) end
    return name == "Identifier" or name == "Index" or name == "Member" or name == "DerefMember"
        or name == "SelfMember" or name == "WithField" or name == "PrefixExpression" and node.operator == "*"
end

--- The struct and a pointer to it, for calling a method on `node`.
local function receiver(ctx, node, name)
    local code, t = compile(ctx, node)
    if not t then
        fail(ctx, "Cannot call '\\" .. name .. "' on a value of unknown type. Annotate it.")
    end
    local env = ctx.module.types
    local resolved = types.resolve(env, t)
    local pointer = resolved.kind == "pointer"
    local record = types.record(env, pointer and resolved.to or resolved)
    if not record or not record.methods then
        fail(ctx, describe(t) .. " has no methods.")
    end
    if pointer then return record, code end
    if not isLvalue(node) then
        -- C cannot take the address of a temporary value, so give it a name
        local name_ = temporary(ctx, "t")
        ctx.out:line(declare(t, name_) .. " = " .. code .. ";")
        code = name_
    end
    return record, code:sub(1, 1) == "*" and code:sub(2) or "&" .. code
end

local function methodCall(ctx, record, pointer, name, args)
    local symbol = method(ctx, record, name)
    if not symbol then
        fail(ctx, "'" .. record.name .. "' has no method '" .. name .. "'.")
    end
    local rest = arguments(ctx, args, symbol.type.params)
    return symbol.cname .. "(" .. pointer .. (rest == "" and "" or ", " .. rest) .. ")", symbol.type.result
end

function ast.Call:compile(ctx, expected)
    local callee = self.operand
    local env = ctx.module.types

    if callee.__name == "MethodRef" then
        local record, pointer = receiver(ctx, callee.operand, callee.member)
        return methodCall(ctx, record, pointer, callee.member, self.args)
    elseif callee.__name == "SelfMember" then
        selfType(ctx)
        if ctx.self.methods[callee.member] then
            return methodCall(ctx, ctx.self, "self", callee.member, self.args)
        end
    elseif callee.__name == "Identifier" and not ctx.scope:lookup(callee.value) then
        local name = callee.value
        local literal = #self.args == 1 and self.args[1].__name == "BraceLiteral" and self.args[1]
        if literal and env[name] then
            return literal:compile(ctx, types.named(name))
        end
        local macro = ctx.module.macros[name]
        if macro and macro.params then
            -- The result of a function-like macro can't be known, so it has no type
            return name .. "(" .. arguments(ctx, self.args, nil, true) .. ")", nil
        end
    end

    local code, t = compile(ctx, callee)
    local resolved = t and types.resolve(env, t)
    if resolved and resolved.kind == "pointer" then
        resolved = types.resolve(env, resolved.to)
    end
    if resolved and resolved.kind ~= "function" then
        fail(ctx, "'" .. code .. "' is " .. describe(t) .. ", not a function.")
    end
    return code .. "(" .. arguments(ctx, self.args, resolved and resolved.params) .. ")",
        resolved and resolved.result
end

-- Values of blocks
--
-- A `dest` says where the value of a block goes: { kind = "return" } or { kind = "assign", code },
-- plus `expected`, the type if known, and `found`, the types of the values seen.

local statement

--- Sends the value of an expression to `dest`.
local function deliver(ctx, node, dest)
    if ast.blocks[node.__name] then
        return node:emit(ctx, dest)
    end
    local code, t = compile(ctx, node, dest.expected)
    if t and types.isVoid(ctx.module.types, t) then
        if dest.inferring then
            dest.void = true
        elseif not (node.__name == "Call" and noreturn[node.operand.value]) then
            fail(ctx, "This has no value to give.")
        end
        ctx.out:line(code .. ";")
        return
    end
    dest.found[#dest.found + 1] = t or false
    if dest.kind == "return" then
        ctx.out:line("return " .. code .. ";")
    else
        ctx.out:line(dest.code .. " = " .. code .. ";")
    end
end

--- Writes the statements of a block; the last one provides the value if there is a `dest`.
local function body(ctx, list, dest)
    for i, node in ipairs(list) do
        if dest and i == #list then
            visit(ctx, node)
            local name = node.__name
            if name == "ExpressionStatement" then
                deliver(ctx, node.value, dest)
            elseif ast.blocks[name] then
                node:emit(ctx, dest)
            elseif name == "Return" or name == "Break" or name == "Continue" then
                statement(ctx, node)
            elseif name == "Loop" then
                if statement(ctx, node) then
                    fail(ctx, "A loop doesn't produce a value.")
                end
            elseif name == "While" or name == "Repeat" or name == "ForNumeric" or name == "ForIn" then
                fail(ctx, "A loop doesn't produce a value. Put one after it, or use 'loop' if it never ends.")
            else
                fail(ctx, "A block used as a value must end with a value.")
            end
        else
            statement(ctx, node)
        end
    end
end

--- Explains why no single type could be found for the values of a block.
local function disagreement(found)
    for i = 2, #found do
        if found[1] and found[i] and types.string(found[1]) ~= types.string(found[i]) then
            return " The branches give '" .. types.string(found[1]) .. "' and '" .. types.string(found[i]) .. "'."
        end
    end
    return ""
end

local function unifyAll(ctx, found)
    local result
    for i, t in ipairs(found) do
        if not t then return end
        result = i == 1 and t or types.unify(ctx.module.types, result, t)
        if not result then return end
    end
    return result
end

--- A block used in the middle of an expression runs first and leaves its value in a temporary.
local function blockCompile(self, ctx, expected)
    local name = temporary(ctx, "t")
    local dest = { kind = "assign", code = name, expected = expected, found = {} }
    local setup = ctx.out:capture(function()
        self:emit(ctx, dest)
    end)
    local t = expected or unifyAll(ctx, dest.found)
    if not t then
        fail(ctx, "Cannot infer the type of this block." .. disagreement(dest.found)
            .. " Annotate what it is assigned to.")
    end
    t = types.decay(ctx.module.types, t)
    ctx.out:line(declare(types.unconst(t), name) .. ";")
    ctx.out:append(setup)
    return name, t
end

for block in pairs(ast.blocks) do
    ast[block].compile = blockCompile
end

-- Statements

--- `keyword (condition)`, without doubling parentheses the source already has.
local function header(keyword, node, code)
    if node.__name == "Parenthesized" then
        return keyword .. " " .. code
    end
    return keyword .. " (" .. code .. ")"
end

--- A condition that C evaluates more than once, or only sometimes, can't need statements.
local function condition(ctx, node, where)
    local code, _, setup = compileAside(ctx, node, boolType)
    if #setup > 0 then
        fail(ctx, "A block value, or a method call on a temporary, cannot be used in " .. where .. " condition.")
    end
    return code
end

local function nested(ctx, list, dest, changes)
    ctx.out:append(ctx.out:capture(function()
        body(inBlock(ctx, changes), list, dest)
    end), true)
end

function ast.If:emit(ctx, dest)
    visit(ctx, self)
    if dest and not self.elseBody then
        fail(ctx, "An 'if' used as a value needs an 'else'.")
    end
    local code = compile(ctx, self.condition, boolType)
    ctx.out:line(header("if", self.condition, code) .. " {")
    nested(ctx, self.body, dest)
    for _, elseIf in ipairs(self.elseIfs) do
        visit(ctx, elseIf)
        local other = condition(ctx, elseIf.condition, "an 'elseif'")
        ctx.out:line(header("} else if", elseIf.condition, other) .. " {")
        nested(ctx, elseIf.body, dest)
    end
    if self.elseBody then
        ctx.out:line("} else {")
        nested(ctx, self.elseBody, dest)
    end
    ctx.out:line("}")
end

local function endsInJump(list)
    local last = list[#list].__name
    return last == "Return" or last == "Break" or last == "Continue"
end

function ast.Switch:emit(ctx, dest)
    visit(ctx, self)
    local hasDefault = false
    for _, case in ipairs(self.cases) do
        if not case.values then hasDefault = true end
    end
    if dest and not hasDefault then
        fail(ctx, "A 'switch' used as a value needs a 'default'.")
    end

    local value, t = compile(ctx, self.value)
    ctx.out:block(header("switch", self.value, value), function()
        local inside = child(ctx, { inSwitch = true })
        for _, case in ipairs(self.cases) do
            visit(ctx, case)
            local labels = {}
            for i, node in ipairs(case.values or {}) do
                labels[i] = "case " .. compile(ctx, node, t) .. ":"
            end
            if #labels == 0 then labels[1] = "default:" end
            for i = 1, #labels - 1 do ctx.out:line(labels[i]) end
            ctx.out:block(labels[#labels], function()
                body(inBlock(inside), case.body, dest)
                if not endsInJump(case.body) then ctx.out:line("break;") end
            end)
        end
    end)
end

function ast.Do:emit(ctx, dest)
    visit(ctx, self)
    ctx.out:block("", function()
        body(inBlock(ctx), self.body, dest)
    end)
end

--- Where `.field` points inside `with value`, declaring a pointer or copy if `value` needs one.
local function withTarget(ctx, node)
    local code, t = compile(ctx, node)
    if not t then
        fail(ctx, "Cannot tell the type of the 'with' value. Annotate it.")
    end
    local env = ctx.module.types
    local resolved = types.resolve(env, t)
    local arrow = resolved.kind == "pointer"
    if not types.record(env, arrow and resolved.to or resolved) then
        fail(ctx, "'with' needs a struct or a pointer to one, not " .. describe(t) .. ".")
    end

    if node.__name == "Identifier" or node.__name == "Self" then
        return { code = code, type = t, arrow = arrow }, ""
    end
    local name = temporary(ctx, "w")
    if not arrow and isLvalue(node) then
        local pointer = types.pointer(t)
        return { code = name, type = pointer, arrow = true },
            declare(pointer, name) .. " = " .. (code:sub(1, 1) == "*" and code:sub(2) or "&" .. code) .. ";"
    end
    return { code = name, type = t, arrow = arrow }, declare(t, name) .. " = " .. code .. ";"
end

function ast.With:emit(ctx, dest)
    visit(ctx, self)
    ctx.out:block("", function()
        local target, setup = withTarget(ctx, self.value)
        if setup ~= "" then ctx.out:line(setup) end
        body(inBlock(ctx, { with = target }), self.body, dest)
    end)
end

--- Whether anything in `node` declares `name`, which would hide a variable of that name in C.
local function declares(node, name)
    local kind = node.__name
    if (kind == "Variable" or kind == "ForNumeric" or kind == "ForIn") and (node.name == name or node.index == name) then
        return true
    end
    for _, value in pairs(node) do
        if type(value) == "table" and declares(value, name) then return true end
    end
    return false
end

local function isAssignable(node)
    if node.__name == "Parenthesized" then return isAssignable(node.inner) end
    return isLvalue(node)
end

function ast.Assignment:run(ctx)
    if not isAssignable(self.target) then
        fail(ctx, "The left side of '" .. self.operator .. "' cannot be assigned to.")
    end
    local target, t = compile(ctx, self.target)
    if ast.blocks[self.value.__name] and self.operator == "=" and self.target.__name == "Identifier"
        and not declares(self.value, self.target.value) then
        return self.value:emit(ctx, { kind = "assign", code = target, expected = t, found = {} })
    end
    local value = compile(ctx, self.value, t)
    ctx.out:line(target .. " " .. self.operator .. " " .. value .. ";")
end

function ast.ExpressionStatement:run(ctx)
    if ast.blocks[self.value.__name] then
        return self.value:emit(ctx)
    end
    local code = compile(ctx, self.value)
    ctx.out:line(code .. ";")
end

function ast.Return:run(ctx)
    local fn = ctx.fn
    if not self.value then
        ctx.out:line(fn.isMain and fn.void and "return 0;" or "return;")
    elseif fn.void then
        fail(ctx, "'" .. fn.name .. "' has no return type, so cannot return a value.")
    else
        deliver(ctx, self.value, fn.dest)
    end
end

-- Loops

--- Runs `write` inside a loop, returning whether a `break` left it.
local function loop(ctx, head, tail, write, scope)
    local info = {}
    local inside = inBlock(ctx, { loop = info, inSwitch = false, scope = scope })
    ctx.out:line(head .. " {")
    ctx.out:append(ctx.out:capture(function() write(inside) end), true)
    ctx.out:line(tail)
    -- A `break` inside a `switch` needs a `goto` to get past the loop
    if info.label then ctx.out:line(info.label .. ":;") end
    return info.broke
end

function ast.Break:run(ctx)
    if not ctx.loop then fail(ctx, "'break' only works inside a loop.") end
    ctx.loop.broke = true
    if ctx.inSwitch then
        ctx.loop.label = ctx.loop.label or temporary(ctx, "break")
        ctx.out:line("goto " .. ctx.loop.label .. ";")
    else
        ctx.out:line("break;")
    end
end

function ast.Continue:run(ctx)
    if not ctx.loop then fail(ctx, "'continue' only works inside a loop.") end
    ctx.out:line("continue;")
end

function ast.While:run(ctx)
    local code = condition(ctx, self.condition, "a 'while'")
    return loop(ctx, header("while", self.condition, code), "}", function(inside)
        body(inside, self.body)
    end)
end

function ast.Loop:run(ctx)
    return loop(ctx, "for (;;)", "}", function(inside)
        body(inside, self.body)
    end)
end

function ast.Repeat:run(ctx)
    local code = condition(ctx, self.condition, "an 'until'")
    return loop(ctx, "do", "} while (!(" .. code .. "));", function(inside)
        body(inside, self.body)
    end)
end

local function negativeStep(node)
    if node.__name == "PrefixExpression" and node.operator == "-" and node.operand.__name == "Number" then
        return node.operand.lexeme
    end
end

function ast.ForNumeric:run(ctx)
    local first, firstType = compile(ctx, self.first, self.type)
    local last, lastType = compile(ctx, self.last, self.type)
    local t = self.type or types.unify(ctx.module.types, firstType, lastType)
    if not t then
        fail(ctx, "Cannot infer the type of '" .. self.name .. "'. Write '" .. self.name .. ": type'.")
    end
    checkType(ctx, t)

    local name, comparison, advance = self.name, " < ", self.name .. "++"
    if self.step then
        local down = negativeStep(self.step)
        if down then
            comparison, advance = " > ", name .. (down == "1" and "--" or " -= " .. down)
        else
            local step = compile(ctx, self.step, t)
            if step ~= "1" then advance = name .. " += " .. step end
        end
    end

    local scope = Scope:new(ctx.scope)
    scope:declare(name, { cname = name, type = types.unconst(t) })
    local head = "for (" .. declare(types.unconst(t), name) .. " = " .. first .. "; "
        .. name .. comparison .. last .. "; " .. advance .. ")"
    return loop(ctx, head, "}", function(inside)
        body(inside, self.body)
    end, scope)
end

function ast.ForIn:run(ctx)
    local array, t = compile(ctx, self.iterable)
    local resolved = t and types.resolve(ctx.module.types, t)
    if not resolved or resolved.kind ~= "array" or resolved.size == "" then
        fail(ctx, "'for ... in' needs an array whose size is known, not " .. describe(t) .. ".")
    end
    local element = resolved.of
    local index = self.index or temporary(ctx, "i")

    local scope = Scope:new(ctx.scope)
    if self.index then scope:declare(index, { cname = index, type = intType }) end
    local isNested = types.resolve(ctx.module.types, element).kind == "array"
    -- C can't copy an array into a variable, so a row is just another name for `array[i]`
    local cname = isNested and array .. "[" .. index .. "]" or self.name
    scope:declare(self.name, { cname = cname, type = element })

    local head = "for (int " .. index .. " = 0; " .. index .. " < " .. resolved.size .. "; " .. index .. "++)"
    return loop(ctx, head, "}", function(inside)
        if not isNested then
            ctx.out:line(declare(element, self.name) .. " = " .. array .. "[" .. index .. "];")
        end
        body(inside, self.body)
    end, scope)
end

-- Declarations

--- Whether C accepts this as a constant expression, as `case` labels and array sizes require.
local function isConstant(ctx, node)
    local name = node.__name
    if name == "Number" then
        return types.arithmetic(ctx.module.types, types.literal(node.lexeme)).float == nil
    elseif name == "String" then
        return node.value:sub(1, 1) == "'"
    elseif name == "Boolean" or name == "SizeOf" then
        return true
    elseif name == "Parenthesized" then
        return isConstant(ctx, node.inner)
    elseif name == "PrefixExpression" then
        local operator = node.operator
        return (operator == "-" or operator == "+" or operator == "~" or operator == "not")
            and isConstant(ctx, node.operand)
    elseif name == "BinaryExpression" then
        return node.operator ~= ":>" and node.operator ~= ":>>"
            and isConstant(ctx, node.left) and isConstant(ctx, node.right)
    elseif name == "Identifier" then
        local symbol = ctx.scope:lookup(node.value)
        return symbol ~= nil and symbol.constant == true
    end
    return false
end

--- What a variable without an annotation should be declared as.
local function inferred(ctx, name, value, t)
    if not t then
        fail(ctx, "Cannot infer the type of '" .. name .. "'. Write '" .. name .. ": type'.")
    end
    if types.isVoid(ctx.module.types, t) then
        fail(ctx, "'" .. name .. "' cannot be 'void': this has no value.")
    end
    if value.__name ~= "ListLiteral" then
        t = types.decay(ctx.module.types, t)
    end
    return types.unconst(t)
end

--- Declares one variable. `isStatic` is set for `static` and file-local globals.
local function variable(ctx, node, kind, isStatic)
    visit(ctx, node)
    local name, value = node.name, node.value
    local t = node.type
    if t then checkType(ctx, t) end
    if ctx.scope.names[name] then
        fail(ctx, "'" .. name .. "' is already declared in this block.")
    end
    if not value then
        if not t then fail(ctx, "'" .. name .. "' needs a type or a value.") end
        if kind == "const" then fail(ctx, "A 'const' needs a value.") end
    end

    local global = ctx.global
    local prefix = isStatic and "static " or ""
    -- While compiling the value, the new name must not mean the outer variable of the same name
    local hidden = ctx.scope:lookup(name)
    local inside = hidden and child(ctx, { hidden = hidden }) or ctx
    local symbol = { cname = name }
    local setup, code, valueType

    if value and ast.blocks[value.__name] then
        if global then fail(ctx, "A global needs a constant value.") end
        local target = (kind == "const" or declares(value, name)) and temporary(ctx, "t") or name
        local dest = { kind = "assign", code = target, expected = t, found = {} }
        setup = ctx.out:capture(function()
            value:emit(inside, dest)
        end)
        t = t or unifyAll(ctx, dest.found)
        if not t then
            fail(ctx, "Cannot infer the type of '" .. name .. "'." .. disagreement(dest.found)
                .. " Write '" .. name .. ": type'.")
        end
        t = inferred(ctx, name, value, t)
        ctx.out:line(declare(t, target) .. ";")
        ctx.out:append(setup)
        code = target ~= name and target or nil
    elseif value then
        local resolved = t and types.resolve(ctx.module.types, t)
        if resolved and resolved.kind == "array" and value.__name ~= "ListLiteral" and value.__name ~= "String" then
            fail(ctx, "An array can only be initialised with a '[...]' list or a string.")
        end
        setup = ctx.out:capture(function()
            code, valueType = initializer(inside, value, t)
        end)
        if #setup > 0 then
            if global then fail(ctx, "A global needs a constant value.") end
            ctx.out:append(setup)
        end
        if not t then
            t = inferred(ctx, name, value, valueType)
        elseif resolved and resolved.kind == "array" and resolved.size == "" and value.__name == "ListLiteral" then
            t = types.array(resolved.of, valueType.size)
        end
    end

    symbol.type = t
    declareName(ctx, name, symbol)

    if not code and value and ast.blocks[value.__name] then
        return symbol, false -- declared above, ahead of the block that assigns it
    end

    if kind == "const" then
        -- C's `const int` isn't a constant expression, but an enum value is
        if types.string(types.unconst(t)) == "int" and value and isConstant(inside, value) then
            symbol.constant = true
            ctx.out:line("enum { " .. name .. " = " .. code .. " };")
            return symbol, true
        end
        ctx.out:line(prefix .. declareConst(t, name) .. " = " .. code .. ";")
    else
        ctx.out:line(prefix .. declare(t, name) .. (code and " = " .. code or "") .. ";")
    end
    return symbol, false
end

function ast.Declarations:run(ctx)
    local isStatic = self.kind == "static"
    for _, node in ipairs(self.list) do
        variable(ctx, node, self.kind, isStatic)
    end
end

--- Writes one statement. Returns whether it was a loop left by `break`.
function statement(ctx, node)
    visit(ctx, node)
    if ast.blocks[node.__name] then
        return node:emit(ctx)
    end
    return node:run(ctx)
end

-- Top level

--- The symbol for a function or method. Its C is written by `symbol.resolve`, which runs early
--- if another function needs the return type this one has to infer.
local function functionSymbol(module, node, record)
    local cname = record and record.name .. "_" .. node.name or node.name
    local symbol = { cname = cname, node = node }

    local params, names = {}, {}
    local withCount = 0
    for i, param in ipairs(node.params) do
        params[i] = param.type
        names[i] = param.name or "_with"
        if param.with then withCount = withCount + 1 end
    end
    local isMain = not record and node.name == "main"

    local result = node.returnType
    if not result and not node.isExpression then
        result = types.named(isMain and "int" or "void")
    end
    if result then
        symbol.type = types.fn(params, result)
    end

    local busy = false
    function symbol.resolve()
        if symbol.lines then return end
        if busy then
            -- Recursion with a known type is fine
            if symbol.type then return end
            error(ParseError.new("'" .. node.name .. "' is recursive, so needs a return type.",
                node.line, node.col), 0)
        end
        busy = true

        local out = Writer:new()
        local ctx = {
            module = module, out = out, scope = Scope:new(module.scope), self = record,
            line = node.line, col = node.col,
        }
        visit(ctx, node)
        if withCount > 1 then fail(ctx, "A function can only have one 'with' parameter.") end

        local declarations = {}
        if record then
            declarations[1] = record.name .. " *self"
            ctx.scope:declare("self", { cname = "self", type = types.pointer(types.named(record.name)) })
        end
        for i, param in ipairs(node.params) do
            checkType(ctx, param.type)
            declareName(ctx, names[i], { cname = names[i], type = param.type })
            declarations[#declarations + 1] = declare(param.type, names[i])
            if param.with then
                local resolved = types.resolve(module.types, param.type)
                local arrow = resolved.kind == "pointer"
                if not types.record(module.types, arrow and resolved.to or resolved) then
                    fail(ctx, "'with' needs a struct or a pointer to one, not " .. describe(param.type) .. ".")
                end
                ctx.with = { code = names[i], type = param.type, arrow = arrow }
            end
        end

        local returnType = node.returnType
        if returnType then checkType(ctx, returnType) end
        -- `fn main()` is `int` to C but returns nothing to Cea
        local void = result ~= nil and types.isVoid(module.types, result)
            or isMain and not returnType and not node.isExpression
        local dest = { kind = "return", expected = returnType, found = {}, inferring = result == nil }
        ctx.fn = { name = node.name, isMain = isMain, void = void, dest = dest }

        local lines = out:capture(function()
            body(ctx, node.body, not void and dest or nil)
        end)

        if not result then
            result = dest.void and #dest.found == 0 and types.named("void") or unifyAll(ctx, dest.found)
            if not result then
                fail(ctx, "Cannot infer what '" .. node.name .. "' returns. Write its return type.")
            end
            result = types.unconst(types.decay(module.types, result))
            symbol.type = types.fn(params, result)
        end

        local list = #declarations > 0 and table.concat(declarations, ", ") or "void"
        local static = not node.public and not isMain and not (record and record.public)
        symbol.prototype = (static and "static " or "") .. declare(result, cname .. "(" .. list .. ")")
        out.source = node.line
        out:line(symbol.prototype .. " {")
        out:append(lines, true)
        out:line("}")
        symbol.lines = out.lines
    end

    return symbol
end

--- Rejects `pub` items whose types other files would never see.
local function checkPublic(ctx, t)
    if t.kind == "pointer" then
        checkPublic(ctx, t.to)
    elseif t.kind == "array" then
        checkPublic(ctx, t.of)
    elseif t.kind == "function" then
        checkPublic(ctx, t.result)
        for _, param in ipairs(t.params) do checkPublic(ctx, param) end
    else
        local name = types.stripped(t.name)
        if ctx.module.private[name] then
            fail(ctx, "A 'pub' item uses '" .. name .. "', which isn't 'pub'.")
        end
    end
end

local check = {}

--- Translates one parsed file.
--- @param program table[] the parsed declarations
--- @param env { types: table, values: table, macros: table } what C headers and `.cea` includes provide
--- @return table result lines of C split into `header` (public) and `source` parts, and `exports`
function check.module(program, env)
    local module = {
        types = setmetatable({}, { __index = env.types }),
        macros = env.macros,
        private = {},
        counter = 0,
    }
    module.scope = Scope:new(Scope:new(nil, env.values))
    module.macroType = cheader.macroTyper(env)

    local exports = { types = {}, values = {} }
    local parts = {}
    for _, part in ipairs { "forward", "types", "globals", "externs", "prototypes", "functions" } do
        parts[part] = { public = {}, private = {} }
    end

    local top = { module = module, out = Writer:new(), scope = module.scope, global = true, line = 1, col = 1 }

    local function add(part, public, lines)
        local list = parts[part][public and "public" or "private"]
        for _, line in ipairs(lines) do list[#list + 1] = line end
    end

    local function capture(node, write)
        visit(top, node)
        return top.out:capture(write)
    end

    local function define(node, name, entry)
        visit(top, node)
        if module.scope.names[name] or rawget(module.types, name) then
            fail(top, "'" .. name .. "' is already declared.")
        end
        module.types[name] = entry
        if node.public then
            exports.types[name] = entry
        else
            module.private[name] = true
        end
    end

    local function value(node, name, symbol)
        visit(top, node)
        if rawget(module.types, name) then fail(top, "'" .. name .. "' is already declared.") end
        declareName(top, name, symbol)
    end

    -- First every name, so order doesn't matter between types and functions
    local functions = {}
    for _, node in ipairs(program) do
        local kind = node.__name
        if kind == "Struct" then
            local record = { name = node.name, fields = node.fields, methods = {}, public = node.public }
            define(node, node.name, { struct = record })
            local seen = {}
            for _, entry in ipairs(node.fields) do
                if seen[entry.name] then fail(top, "Field '" .. entry.name .. "' is declared twice.") end
                seen[entry.name] = true
            end
            for _, method_ in ipairs(node.methods) do
                visit(top, method_)
                if record.methods[method_.name] or seen[method_.name] then
                    fail(top, "'" .. node.name .. "' already has a member '" .. method_.name .. "'.")
                end
                local symbol = functionSymbol(module, method_, record)
                record.methods[method_.name] = symbol
                value(method_, symbol.cname, symbol)
                functions[#functions + 1] = { symbol = symbol, public = node.public }
            end
            add("forward", node.public, capture(node, function()
                top.out:line("typedef " .. node.keyword .. " " .. node.name .. " " .. node.name .. ";")
            end))
        elseif kind == "Enum" then
            define(node, node.name, { enum = true })
        elseif kind == "TypeAlias" then
            define(node, node.name, { alias = node.value })
        end
    end
    -- Following an alias must end somewhere
    for _, node in ipairs(program) do
        if node.__name == "TypeAlias" then
            local seen, t = { [node.name] = true }, node.value
            while t do
                while t.kind ~= "named" do t = t.to or t.of or t.result end
                local name = types.stripped(t.name)
                if seen[name] then
                    visit(top, node)
                    fail(top, "Type '" .. node.name .. "' is defined in terms of itself.")
                end
                seen[name] = true
                local entry = rawget(module.types, name)
                t = entry and entry.alias
            end
        end
    end
    for _, node in ipairs(program) do
        if node.__name == "Function" then
            local symbol = functionSymbol(module, node)
            value(node, node.name, symbol)
            if node.public then exports.values[node.name] = symbol end
            functions[#functions + 1] = { symbol = symbol, public = node.public, main = node.name == "main" }
        end
    end

    -- Then types, in source order, since C needs a type before it can be contained
    for _, node in ipairs(program) do
        local kind = node.__name
        if kind == "Struct" then
            add("types", node.public, capture(node, function()
                top.out:block(node.keyword .. " " .. node.name, function()
                    for _, entry in ipairs(node.fields) do
                        visit(top, entry)
                        checkType(top, entry.type)
                        if node.public then checkPublic(top, entry.type) end
                        top.out:line(declare(entry.type, entry.name) .. ";")
                    end
                    if #node.fields == 0 then top.out:line("char _empty;") end
                end)
                local lines = top.out.lines
                lines[#lines].text = "};"
            end))
        elseif kind == "Enum" then
            add("types", node.public, capture(node, function()
                top.out:line("typedef enum " .. node.name .. " {")
                for _, entry in ipairs(node.fields) do
                    visit(top, entry)
                    local text = "    " .. entry.name
                    if entry.value then text = text .. " = " .. compile(top, entry.value, intType) end
                    top.out:line(text .. ",")
                    local symbol = { cname = entry.name, type = types.named(node.name), constant = true }
                    declareName(top, entry.name, symbol)
                    if node.public then exports.values[entry.name] = symbol end
                end
                local lines = top.out.lines
                lines[#lines].text = lines[#lines].text:sub(1, -2) -- C99 allows the comma, but it looks odd
                top.out:line("} " .. node.name .. ";")
            end))
        elseif kind == "TypeAlias" then
            add("types", node.public, capture(node, function()
                checkType(top, node.value)
                if node.public then checkPublic(top, node.value) end
                top.out:line("typedef " .. declare(node.value, node.name) .. ";")
            end))
        end
    end

    -- Then globals, and last the functions, which may use all of the above
    for _, node in ipairs(program) do
        if node.__name == "Declarations" then
            for _, item in ipairs(node.list) do
                local symbol, isEnum
                local lines = capture(item, function()
                    symbol, isEnum = variable(top, item, node.kind, not node.public)
                end)
                if not node.public then
                    add("globals", false, lines)
                else
                    exports.values[item.name] = symbol
                    checkPublic(top, symbol.type)
                    if isEnum then
                        add("externs", true, lines)
                    else
                        add("globals", false, lines)
                        local declaration = node.kind == "const" and declareConst(symbol.type, item.name)
                            or declare(symbol.type, item.name)
                        add("externs", true, { { text = "extern " .. declaration .. ";", source = item.line } })
                    end
                end
            end
        end
    end

    for _, entry in ipairs(functions) do
        local symbol = entry.symbol
        symbol.resolve()
        if entry.public then
            visit(top, symbol.node)
            checkPublic(top, symbol.type)
        end
        if not entry.main then
            add("prototypes", entry.public, { { text = symbol.prototype .. ";", source = symbol.node.line } })
        end
        add("functions", false, { { text = "" } })
        add("functions", false, symbol.lines)
    end

    -- Imported symbols must not try to compile themselves in the importing file
    for _, symbol in pairs(exports.values) do
        symbol.resolve = nil
    end
    for _, entry in pairs(exports.types) do
        for _, symbol in pairs(entry.struct and entry.struct.methods or {}) do
            symbol.resolve = nil
        end
    end

    return { parts = parts, exports = exports }
end

return check
