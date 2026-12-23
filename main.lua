local here = (arg[0]:match("^(.*)/") or ".") .. "/"
package.path = here .. "?.lua;" .. here .. "LuaAst/?.lua;" .. package.path

local compile = require("project")
local ParseError = require("ParseError")

local usage = "usage: cea file.cea [-o file.c] [-I headerDirectory]..."

local function die(message)
    io.stderr:write(message, "\n")
    os.exit(1)
end

local input, output
local dirs = {}
local i = 1
while i <= #arg do
    local argument = arg[i]
    if argument == "-o" then
        output, i = arg[i + 1], i + 1
    elseif argument == "-I" then
        dirs[#dirs + 1], i = arg[i + 1], i + 1
    elseif argument:match("^%-I.") then
        dirs[#dirs + 1] = argument:sub(3)
    elseif argument:match("^%-") or input then
        die(usage)
    else
        input = argument
    end
    i = i + 1
end
if not input or not input:match("%.cea$") then die(usage) end
output = output or input:gsub("%.cea$", ".c")
if not output:match("%.c$") then die("cea: the output must end in .c") end

local ok, result = pcall(compile, input, output, dirs)
if not ok then
    if ParseError.is(result) then
        die((result.file or input) .. ":" .. result.line .. ":" .. result.col .. ": error: " .. result.message)
    end
    die("cea: " .. tostring(result))
end
if result then die(result) end
