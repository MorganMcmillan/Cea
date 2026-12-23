--- Running the C compiler and touching the file system.
local shell = {}

--- The compiler may come with flags (`CC="gcc -m32"`), so it isn't quoted.
shell.cc = os.getenv("CC") or "cc"

function shell.quote(text)
    return "'" .. text:gsub("'", "'\\''") .. "'"
end

--- @return boolean success
function shell.run(command)
    local status = os.execute(command)
    return status == 0 or status == true
end

function shell.read(path)
    local file, message = io.open(path, "rb")
    if not file then return nil, message end
    local content = file:read("*a")
    file:close()
    return content
end

function shell.write(path, content)
    local file = assert(io.open(path, "wb"))
    assert(file:write(content))
    assert(file:close())
end

function shell.mkdir(path)
    assert(shell.run("mkdir -p " .. shell.quote(path)), "cannot create " .. path)
end

function shell.temporaryDirectory()
    local pipe = assert(io.popen("mktemp -d"))
    local path = pipe:read("*l")
    pipe:close()
    return assert(path, "mktemp failed")
end

function shell.remove(path)
    shell.run("rm -rf " .. shell.quote(path))
end

function shell.includeFlags(dirs)
    local flags = {}
    for i, dir in ipairs(dirs) do
        flags[i] = "-I " .. shell.quote(dir)
    end
    return table.concat(flags, " ")
end

--- @return string? output, string? error
function shell.preprocess(source, dirs, mode)
    local dir = shell.temporaryDirectory()
    shell.write(dir .. "/in.c", source)
    local ok = shell.run(table.concat({
        shell.cc, "-std=c99", mode, shell.includeFlags(dirs), shell.quote(dir .. "/in.c"),
        ">", shell.quote(dir .. "/out"), "2>", shell.quote(dir .. "/err"),
    }, " "))
    local output = shell.read(dir .. "/out")
    local errors = shell.read(dir .. "/err") or ""
    shell.remove(dir)
    if not ok then
        return nil, errors:match("error: ([^\n]*)") or errors:match("[^\n]+") or "the C preprocessor failed"
    end
    return output
end

return shell
