--- The names visible in a block, and what each one is.
--- @class Scope: class
--- @field names table<string, table>
--- @field parent? Scope
local Scope = require("class"):extend("Scope")

--- @param parent Scope?
--- @param names table<string, table>?
function Scope:init(parent, names)
    self.parent = parent
    self.names = names or {}
end

function Scope:declare(name, symbol)
    self.names[name] = symbol
end

function Scope:lookup(name)
    local scope = self
    while scope do
        local symbol = scope.names[name]
        if symbol then return symbol end
        scope = scope.parent
    end
end

return Scope
