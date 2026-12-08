-- Shared loader for new tests. Existing suites keep their own copies.
-- Usage from the repo root:
--   local H = assert(loadfile("tests/helpers/harness.lua"))()

local H = {}

function H.root()
    local src = debug.getinfo(1, "S").source
    if type(src) == "string" and src:sub(1, 1) == "@" then
        src = src:sub(2)
    end
    local dir = src:match("^(.*)[/\\]") or "."
    return dir .. "/../.."
end

function H.read(rel)
    local fh = assert(io.open(H.root() .. "/" .. rel, "rb"))
    local text = fh:read("*a")
    fh:close()
    return text
end

-- A split module's tail must load after the file that fills its private table.
local TAIL = {
    ["Source/Planner/Planner.lua"] = "Source/Planner/PlannerDump.lua",
    ["Source/Knowledge/RecipeSpec.lua"] = "Source/Knowledge/RecipeSpecTail.lua",
    ["Source/Knowledge/SeedMap.lua"] = "Source/Knowledge/SeedMapLadders.lua",
    ["Source/View/StockPilerTabWatch.lua"] = "Source/View/StockPilerTabWatchTips.lua",
}
local PRE = {
    ["Source/View/RecipeLink.lua"] = "Source/Knowledge/RecipeLinkCodec.lua",
}

local function load_one(rel)
    local path = H.root() .. "/" .. rel
    local text = H.read(rel)
    text = text:gsub('L"([^"]*)"', '"%1"')
    assert(loadstring(text, "@" .. path))()
end

function H.load_module(rel)
    local pre = PRE[rel]
    if pre ~= nil then
        load_one(pre)
    end
    load_one(rel)
    local tail = TAIL[rel]
    if tail ~= nil then
        load_one(tail)
    end
end

function H.suite(name)
    local failures = 0
    local checks = 0
    local function check(cond, msg)
        checks = checks + 1
        if cond ~= true then
            failures = failures + 1
            io.stderr:write("FAIL ", msg, "\n")
        end
    end
    local function eq(actual, expected, msg)
        checks = checks + 1
        if actual ~= expected then
            failures = failures + 1
            io.stderr:write(
                "FAIL ", msg,
                " expected=", tostring(expected),
                " got=", tostring(actual), "\n"
            )
        end
    end
    local function finish()
        if failures > 0 then
            io.stderr:write(string.format("%d/%d checks failed\n", failures, checks))
            os.exit(1)
        end
        print(string.format("%s: %d checks passed", name, checks))
    end
    return check, eq, finish
end

return H
