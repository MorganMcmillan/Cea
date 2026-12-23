--- Collects lines of C, each remembering the Cea line it came from.
--- @class Writer: class
--- @field lines { text: string, source: integer? }[]
--- @field source integer? the Cea line being translated
local Writer = require("class"):extend("Writer")

function Writer:init()
    self.lines = {}
end

function Writer:line(text)
    self.lines[#self.lines + 1] = { text = text, source = self.source }
end

--- Runs `write` and returns what it wrote instead of keeping it, so it can be placed later.
function Writer:capture(write)
    local outer = self.lines
    self.lines = {}
    write()
    local captured = self.lines
    self.lines = outer
    return captured
end

--- Adds captured lines, one level deeper if `indent`.
function Writer:append(lines, indent)
    for _, line in ipairs(lines) do
        self.lines[#self.lines + 1] = {
            text = (indent and "    " or "") .. line.text,
            source = line.source,
        }
    end
end

--- Writes `header {`, the indented body, and `}`.
function Writer:block(header, write)
    self:line(header == "" and "{" or header .. " {")
    self:append(self:capture(write), true)
    self:line("}")
end

--- @param lines { text: string, source: integer? }[]
--- @param path string? if given, add `#line` directives so the C compiler reports Cea lines
--- @return string
function Writer.render(lines, path)
    local out = {}
    for _, line in ipairs(lines) do
        if path and line.source then
            out[#out + 1] = "#line " .. line.source .. ' "' .. path:gsub('[\\"]', "\\%0") .. '"'
        end
        out[#out + 1] = line.text
    end
    return table.concat(out, "\n") .. "\n"
end

return Writer
