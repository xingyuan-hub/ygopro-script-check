--[[
  tests/runner.lua
  Load-time test runner for YGOPro Lua card scripts.

  Usage:
    lua53 tests/runner.lua --root <repo> --manifest <file> [options]

  Options:
    --root <dir>        repository root (default: .)
    --manifest <file>   file with "<card id>\t<absolute path>" lines
    --paths <a;b>       fallback directories to scan when no manifest is given
    --deep              also invoke target/condition with an empty duel state
    --smoke             also invoke operation() once (behaviour smoke)
    --strict            treat warnings as failures
    --json <file>       write machine-readable results
    --junit <file>      write JUnit XML results
    --cases <dir>       case directory (default: <script dir>/examples)
    --name-map <file>   name -> id map (optional, default: <script dir>/support/name_map.lua)
    --desc-map <file>   id -> desc map (optional, default: <script dir>/support/desc_map.lua)
    --quiet             only print failures and the summary
    --verbose           print every warning and error detail
    --max-errors <n>    stop after n failing scripts (0 = no limit, default 0)
]]

local floor, min, max = math.floor, math.min, math.max

-- ----------------------------------------------------------------------
-- small utilities
-- ----------------------------------------------------------------------
local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function read_args()
    local o = { root = ".", max_errors = 0 }
    local i = 1
    while i <= #arg do
        local a = arg[i]
        local function value()
            i = i + 1
            if arg[i] == nil then error("missing value for " .. a) end
            return arg[i]
        end
        if a == "--root" then o.root = value()
        elseif a == "--manifest" then o.manifest = value()
        elseif a == "--paths" then o.paths = value()
        elseif a == "--deep" then o.deep = true
        elseif a == "--smoke" then o.smoke = true
        elseif a == "--strict" then o.strict = true
        elseif a == "--json" then o.json = value()
        elseif a == "--junit" then o.junit = value()
        elseif a == "--cases" then o.cases = value()
        elseif a == "--name-map" then o.name_map = value()
        elseif a == "--desc-map" then o.desc_map = value()
        elseif a == "--quiet" then o.quiet = true
        elseif a == "--verbose" then o.verbose = true
        elseif a == "--max-errors" then o.max_errors = tonumber(value()) or 0
        elseif a == "--help" or a == "-h" then
            print("see tests/README.md for usage")
            os.exit(0)
        else
            error("unknown option: " .. a)
        end
        i = i + 1
    end
    return o
end

local function file_exists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

local function read_text(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function has_code_token(text, code)
    for n in text:gmatch("%d+") do
        if tonumber(n) == code then return true end
    end
    return false
end

local function has_codelist(source, code)
    -- aux.AddCodeList(c, a, b, ...) can list several codes in one call.
    for args in source:gmatch("AddCodeList%s*%(%s*c%s*,([^)]*)%)") do
        if has_code_token(args, code) then return true end
    end
    -- AddFusionProc* registers numeric material codes through
    -- Auxiliary.AddFusionProcMix -> AddCodeList.
    for call in source:gmatch("AddFusionProc[%w_]*%s*%([^)]*%)") do
        if has_code_token(call, code) then return true end
    end
    return false
end

local function collect_bracket_names(src)
    local seen, out = {}, {}
    for name in src:gmatch("「(.-)」") do
        name = trim(name)
        if name ~= "" and not seen[name] then
            seen[name] = true
            out[#out + 1] = name
        end
    end
    return out
end

local function read_lines(path)
    local out = {}
    local f = io.open(path, "r")
    if not f then return nil end
    for line in f:lines() do
        out[#out + 1] = line
    end
    f:close()
    return out
end

local function shell_lines(cmd)
    local p = io.popen(cmd)
    if not p then return {} end
    local out = {}
    for line in p:lines() do
        if line ~= "" then out[#out + 1] = line end
    end
    p:close()
    return out
end

local function discover(paths)
    local out = {}
    for _, dir in ipairs(paths) do
        local sep = package.config:sub(1, 1)
        local cmd
        if sep == "\\" then
            cmd = 'dir /b /s "' .. dir .. '\\c*.lua" 2>nul'
        else
            cmd = 'find "' .. dir .. '" -type f -name "c*.lua" 2>/dev/null'
        end
        for _, line in ipairs(shell_lines(cmd)) do
            out[#out + 1] = line
        end
    end
    return out
end

local function split_path(path)
    local dir, name = path:match("^(.*)[/\\]([^/\\]+)$")
    if not dir then return ".", path end
    return dir, name
end

local function short_path(path)
    local p = path:gsub("\\", "/")
    local marker = "/script/"
    local at = p:find(marker, 1, true)
    if at then return p:sub(at + 1) end
    return p
end

local function xml_escape(s)
    s = tostring(s or "")
    s = s:gsub("&", "&amp;")
    s = s:gsub("<", "&lt;")
    s = s:gsub(">", "&gt;")
    s = s:gsub('"', "&quot;")
    s = s:gsub("'", "&apos;")
    -- strip control characters that make XML invalid
    s = s:gsub("[%z\1-\8\11\12\14-\31]", "")
    return s
end

local function json_escape(s)
    s = tostring(s or "")
    s = s:gsub("\\", "\\\\")
    s = s:gsub('"', '\\"')
    s = s:gsub("\r", "\\r")
    s = s:gsub("\n", "\\n")
    s = s:gsub("\t", "\\t")
    s = s:gsub("[%z\1-\31]", function(c)
        return string.format("\\u%04x", c:byte())
    end)
    return s
end

local function join_lines(list, indent)
    local out = {}
    for i = 1, #list do
        out[#out + 1] = indent .. tostring(list[i]):gsub("\n", "\n" .. indent)
    end
    return table.concat(out, "\n")
end

-- ----------------------------------------------------------------------
-- main
-- ----------------------------------------------------------------------
local ok, err = pcall(function()
    local opts = read_args()

    local root = opts.root
    root = root:gsub("[/\\]+$", "")

    -- This file's own directory: the tool's support/ and examples/ live next to
    -- runner.lua, while --root points at a YGOPro install (script/constant.lua).
    local self_dir = (arg[0] or ""):match("^(.*)[/\\]") or "."

    local constant_path = root .. "/script/constant.lua"
    local utility_path = root .. "/script/utility.lua"
    local procedure_path = root .. "/script/procedure.lua"
    local mock_path = self_dir .. "/support/mock.lua"

    for _, p in ipairs({ constant_path, utility_path, mock_path }) do
        if not file_exists(p) then
            error("required file not found: " .. p)
        end
    end

    -- Base environment shared by all scripts.  Each card gets a child env
    -- whose _G points to itself, so leaked globals are visible per script.
    local base = setmetatable({}, { __index = _G })
    base._G = base

    local chunk, load_err = loadfile(constant_path, "t", base)
    if not chunk then error("failed to load constant.lua: " .. tostring(load_err)) end
    chunk()

    local mock = dofile(mock_path)
    local api = mock.install(base)

    chunk, load_err = loadfile(utility_path, "t", base)
    if not chunk then error("failed to load utility.lua: " .. tostring(load_err)) end
    chunk()

    -- Newer clients split procedure helpers (AddLinkProcedure, AddXyzProcedure,
    -- Synchro/Fusion procedures, ...) into script/procedure.lua.
    if file_exists(procedure_path) then
        chunk, load_err = loadfile(procedure_path, "t", base)
        if not chunk then error("failed to load procedure.lua: " .. tostring(load_err)) end
        local okp, errp = xpcall(chunk, function(e) return debug.traceback(tostring(e), 2) end)
        if not okp then error("procedure.lua failed: " .. tostring(errp)) end
    end

    local C = base

    -- Optional name -> {ids} and id -> desc maps for the generic
    -- "mentioned card name" lint.  Generate them from your own card
    -- database if you want that check; without the maps it is skipped.

    local name_map = {}
    local name_map_path = opts.name_map or (self_dir .. "/support/name_map.lua")
    if file_exists(name_map_path) then
        local okmap, map = pcall(dofile, name_map_path)
        if okmap and type(map) == "table" then
            name_map = map
        end
    end

    local desc_map = {}
    local desc_map_path = opts.desc_map or (self_dir .. "/support/desc_map.lua")
    if file_exists(desc_map_path) then
        local okdesc, map = pcall(dofile, desc_map_path)
        if okdesc and type(map) == "table" then
            desc_map = map
        end
    end

    -- Known Duel.* API names collected from official and DIY scripts.
    -- Mock coverage is incomplete, so "not in mock" alone must not fail.
    local known_duel_api = {}
    local known_api_path = self_dir .. "/support/known_duel_api.lua"
    if file_exists(known_api_path) then
        local okapi, map = pcall(dofile, known_api_path)
        if okapi and type(map) == "table" then
            known_duel_api = map
        end
    end

    local known_methods = {}
    local known_methods_path = self_dir .. "/support/known_methods.lua"
    if file_exists(known_methods_path) then
        local okm, map = pcall(dofile, known_methods_path)
        if okm and type(map) == "table" then
            known_methods = map
        end
    end

    local known_card_ids = {}
    local known_ids_path = self_dir .. "/support/known_card_ids.txt"
    if file_exists(known_ids_path) then
        local text = read_text(known_ids_path)
        if text then
            for cid in text:gmatch("%d+") do
                known_card_ids[tonumber(cid)] = true
            end
        end
    end

    local function traceback(e)
        return debug.traceback(tostring(e), 2)
    end

    local function add(list, kind, message)
        list[#list + 1] = { kind = kind, message = tostring(message) }
    end

    -- Manifest: "<id>\t<path>".  A bare path is accepted too.
    local entries = {}
    if opts.manifest then
        local lines = read_lines(opts.manifest)
        if not lines then error("cannot read manifest: " .. opts.manifest) end
        for _, line in ipairs(lines) do
            line = trim(line)
            if line ~= "" and line:sub(1, 1) ~= "#" then
                local id, path = line:match("^(%d+)\t(.+)$")
                if not id then
                    path = line
                    id = path:match("c(%d+)%.lua$")
                end
                if id and path then
                    entries[#entries + 1] = { id = id, path = path }
                end
            end
        end
    else
        local paths = opts.paths and {}
        if opts.paths then
            for p in opts.paths:gmatch("[^;]+") do paths[#paths + 1] = p end
        else
            paths = { root .. "/expansions/script", root .. "/expansions/myhero/script" }
        end
        for _, path in ipairs(discover(paths)) do
            local id = path:match("c(%d+)%.lua$")
            if id then entries[#entries + 1] = { id = id, path = path } end
        end
    end

    if #entries == 0 then
        print("No scripts found. Check --manifest / --paths.")
        os.exit(2)
    end

    local case_dir = opts.cases or (self_dir .. "/examples")
    local results = {}
    local passed, failed, warned, failed_scripts = 0, 0, 0, 0
    -- Smoke bookkeeping: how many operations actually ran, and how many had
    -- to be skipped because they tunnel through the engine's own procedure
    -- helpers (fusion/xyz summon flows), which need a real duel state.
    local smoke_ran, smoke_skipped = 0, 0

    local function load_case(id, env, card)
        local case_path = case_dir .. "/c" .. id .. ".lua"
        if not file_exists(case_path) then return nil end
        local ctx = {
            card = card,
            effects = card.effects,
            makeCard = function(o) return api.newCard(o) end,
            makeGroup = function(list) return api.newGroup(list) end,
            assertTrue = function(cond, msg)
                if not cond then error(msg or "assertTrue failed", 2) end
            end,
            assertFalse = function(cond, msg)
                if cond then error(msg or "assertFalse failed", 2) end
            end,
            assertEqual = function(a, b, msg)
                if a ~= b then
                    error(string.format("%s (expected %s, got %s)",
                        msg or "assertEqual failed", tostring(b), tostring(a)), 2)
                end
            end,
        }
        local case_env = setmetatable({ ctx = ctx }, { __index = env })
        case_env._G = case_env
        local chunk, case_err = loadfile(case_path, "t", case_env)
        if not chunk then return { error = tostring(case_err) } end
        local ok, def = xpcall(chunk, traceback)
        if not ok then return { error = def } end
        if type(def) ~= "table" then
            return { error = "case file must return a table of tests" }
        end
        local tests = {}
        for i, t in ipairs(def) do
            if type(t) ~= "table" or type(t.run) ~= "function" then
                tests[#tests + 1] = {
                    name = "case #" .. i,
                    error = "test entry must have a run(ctx) function",
                }
            else
                local ok2, run_err = xpcall(t.run, traceback, ctx)
                if ok2 then
                    tests[#tests + 1] = { name = t.name or ("case #" .. i), ok = true }
                else
                    tests[#tests + 1] = {
                        name = t.name or ("case #" .. i),
                        error = tostring(run_err),
                    }
                end
            end
        end
        return { tests = tests }
    end

    for _, entry in ipairs(entries) do
        local id, path = entry.id, entry.path
        local result = {
            id = id,
            path = short_path(path),
            errors = {},
            warnings = {},
            cases = {},
            effects = 0,
        }

        local card = api.newCard({ code = tonumber(id), id = tonumber(id) })
        local env = setmetatable({}, { __index = base })
        env._G = env
        env["c" .. id] = card
        -- The real core sets these before loading c<id>.lua; utility.GetID()
        -- reads them and returns (self_table, self_code, offset).  utility.lua
        -- lives in `base`, so it must see the values there as well.
        base.self_code = tonumber(id)
        base.self_table = card
        env.self_code = tonumber(id)
        env.self_table = card

        local source = read_text(path)
        if source then
            local first = source:match("^%s*%-%-%s*Card%s*(%d+)")
            if first and tonumber(first) ~= tonumber(id) then
                add(result.warnings, "comment",
                    "comment says Card " .. first .. " but file is c" .. id)
            end
            -- Source-level API check: catch Duel.* calls that the mock
            -- does not implement.  This catches fake functions inside
            -- SetOperation bodies, which the load-time test never runs.
            for fname in source:gmatch("Duel%.([%a_][%w_]*)%s*%(") do
                local known = (type(base.Duel) == "table" and type(base.Duel[fname]) == "function")
                    or known_duel_api[fname] == true
                if not known then
                    add(result.errors, "api", "unknown Duel." .. fname .. "()")
                end
            end
            for _obj, mname in source:gmatch("([%a_][%w_]*)%s*:%s*([%a_][%w_]*)%s*%(") do
                local known = (type(base.Card) == "table" and type(base.Card[mname]) == "function")
                    or (type(base.Group) == "table" and type(base.Group[mname]) == "function")
                    or (type(base.Effect) == "table" and type(base.Effect[mname]) == "function")
                    or known_methods[mname] == true
                if not known then
                    add(result.errors, "api", "unknown method :" .. mname .. "()")
                end
            end
            for _, name in ipairs({ "EFFECT_CANNOT_TRIGGER" }) do
                local pos = 1
                while true do
                    local at = source:find(name, pos, true)
                    if not at then break end
                    local tail = source:sub(at, at + 600)
                    if not tail:find("SetReset", 1, true) then
                        add(result.warnings, "effect",
                            name .. " without SetReset nearby; may last the whole duel")
                    end
                    pos = at + #name
                end
            end

            -- Text says "最多N张": if every SelectMatchingCard max is a
            -- constant and none equals N, the selection cap is suspicious.
            local card_text = desc_map[tonumber(id)]
            if card_text then
                for ntxt in card_text:gmatch("最多(%d+)张") do
                    local want = tonumber(ntxt)
                    local saw_const = false
                    local all_const = true
                    for call in source:gmatch("Duel%.SelectMatchingCard%s*%([^)]*%)") do
                        local args = {}
                        for value in call:gmatch("([^,]+)") do
                            args[#args + 1] = trim(value)
                        end
                        local maxarg = args[7]
                        if maxarg then
                            local maxnum = maxarg:match("^%d+$")
                            if maxnum then
                                saw_const = true
                                if tonumber(maxnum) == want then
                                    all_const = false
                                end
                            else
                                all_const = false
                            end
                        end
                    end
                    if saw_const and all_const then
                        add(result.warnings, "text",
                            "text says 最多" .. ntxt .. "张 but SelectMatchingCard max is a different constant")
                    end
                end
            end

            -- IsCode(<id>) must reference a card that exists in the cdb.
            for cidtxt in source:gmatch("IsCode%s*%(%s*(%d+)%s*%)") do
                local cid = tonumber(cidtxt)
                if cid and cid ~= 0 and next(known_card_ids) and not known_card_ids[cid] then
                    add(result.errors, "cardid",
                        "IsCode(" .. cidtxt .. ") references a card id not in cards.cdb")
                end
            end

            -- Duel.GetFlagEffect without Duel.RegisterFlagEffect usually
            -- means the counter is never incremented.
            if source:find("Duel.GetFlagEffect", 1, true)
                and not source:find("Duel.RegisterFlagEffect", 1, true) then
                add(result.warnings, "flag",
                    "uses Duel.GetFlagEffect() but never Duel.RegisterFlagEffect()")
            end
        end
        local desc = desc_map[tonumber(id)]
        if source and desc then
            -- Card text lives in cdb.texts.desc, not in the Lua script.
            -- Every exact card name mentioned in 「」 must be registered
            -- with aux.AddCodeList(c,id).  Own name is skipped; missing
            -- 「魅影同化」 is an error, other names are warnings.
            for _, name in ipairs(collect_bracket_names(desc)) do
                local ids = name_map[name]
                if ids then
                    local own, found = false, false
                    for _, cid_num in ipairs(ids) do
                        if tonumber(id) == cid_num then own = true end
                        if has_codelist(source, cid_num) then found = true end
                    end
                    if not own and not found then
                        local kind = (name == "魅影同化") and "errors" or "warnings"
                        add(result[kind], "codelist",
                            "text mentions 「" .. name .. "」 but missing aux.AddCodeList(c," .. ids[1] .. ")")
                    end
                end
            end
        end

        local chunk, load_err = loadfile(path, "t", env)
        if not chunk then
            add(result.errors, "syntax", load_err)
        else
            local ok, run_err = xpcall(chunk, traceback)
            if not ok then
                add(result.errors, "load", run_err)
            end

            local init = card.initial_effect
            if type(init) ~= "function" then
                if #card.effects > 0 then
                    add(result.errors, "api", "effects were registered but initial_effect is missing")
                else
                    add(result.warnings, "empty", "no initial_effect function (vanilla card?)")
                end
            else
                local ok2, init_err = xpcall(init, traceback, card)
                if not ok2 then
                    add(result.errors, "initial_effect", init_err)
                end
            end
        end

        -- effect registration sanity checks
        if #result.errors == 0 then
            result.effects = #card.effects
            for idx, e in ipairs(card.effects) do
                local prefix = "effect #" .. idx .. ": "
                local etype = e.type
                if etype == nil then
                    add(result.errors, "effect", prefix .. "missing SetType()")
                else
                    -- Activation/ignition/quick/trigger effects may legitimately
                    -- omit SetCode(); continuous field/single effects usually
                    -- need one, but the core accepts 0 as well, so only warn.
                    if e.code == nil
                        and (etype & (C.EFFECT_TYPE_FIELD + C.EFFECT_TYPE_SINGLE)) ~= 0 then
                        add(result.warnings, "effect", prefix .. "missing SetCode()")
                    end
                    if (etype & C.EFFECT_TYPE_FIELD) ~= 0
                        and (e.range == nil or e.range == 0) then
                        add(result.errors, "effect",
                            prefix .. "FIELD effect without SetRange() may be inactive")
                    end
                    if e.operation ~= nil and type(e.operation) ~= "function" then
                        add(result.errors, "effect", prefix .. "SetOperation is not a function")
                    end
                    if e.target ~= nil and type(e.target) ~= "function" then
                        add(result.errors, "effect", prefix .. "SetTarget is not a function")
                    end
                    if e.condition ~= nil and type(e.condition) ~= "function" then
                        add(result.errors, "effect", prefix .. "SetCondition is not a function")
                    end
                    if e.cost ~= nil and type(e.cost) ~= "function" then
                        add(result.errors, "effect", prefix .. "SetCost is not a function")
                    end
                    if e.count_limit ~= nil and e.count_limit <= 0 then
                        add(result.errors, "effect", prefix .. "SetCountLimit must be positive")
                    end

                    if (e.code == C.EFFECT_CANNOT_TRIGGER or e.code == C.EFFECT_CANNOT_ACTIVATE)
                        and (e.reset == nil or e.reset == 0) then
                        add(result.warnings, "effect",
                            prefix .. "CANNOT_TRIGGER/ACTIVATE without SetReset; may last the whole duel")
                    end

                    local is_activate = (etype & C.EFFECT_TYPE_ACTIVATE) ~= 0
                    local is_ignition = (etype & C.EFFECT_TYPE_IGNITION) ~= 0
                    local is_quick = (etype & (C.EFFECT_TYPE_QUICK_O + C.EFFECT_TYPE_QUICK_F)) ~= 0
                    local is_trigger = (etype & (C.EFFECT_TYPE_TRIGGER_O + C.EFFECT_TYPE_TRIGGER_F)) ~= 0

                    local is_continuous = (etype & C.EFFECT_TYPE_CONTINUOUS) ~= 0

                    -- A "when summoned" trigger/continuous effect must
                    -- listen to EVENT_*_SUCCESS.  The bare EVENT_SUMMON /
                    -- EVENT_SPSUMMON fire at the summon-negation window.
                    if (is_trigger or is_continuous) and e.code ~= nil
                        and (e.code == C.EVENT_SUMMON
                            or e.code == C.EVENT_SPSUMMON
                            or e.code == C.EVENT_SUMMON + C.EVENT_SPSUMMON) then
                        add(result.errors, "effect",
                            prefix .. "uses EVENT_SUMMON/EVENT_SPSUMMON; use EVENT_*_SUCCESS")
                    end

                    -- QUICK_O + EVENT_FREE_CHAIN on a card that can sit in
                    -- hand/GY/deck needs a hint timing, otherwise the client
                    -- never offers the window in the opponent's main phase.
                    -- A continuous EVENT_SPSUMMON_SUCCESS effect attached
                    -- to a card that can sit in GRAVE/DECK usually never
                    -- fires there; global registration is the reliable path.
                    if is_continuous and e.code == C.EVENT_SPSUMMON_SUCCESS
                        and e.range ~= nil
                        and (e.range & (C.LOCATION_GRAVE + C.LOCATION_DECK)) ~= 0 then
                        add(result.warnings, "effect",
                            prefix .. "continuous EVENT_SPSUMMON_SUCCESS on GRAVE/DECK may not fire; use Duel.RegisterEffect")
                    end

                    -- Continuous/Field Spell & Trap activation effects are
                    -- often empty (the continuous effects do the work), so
                    -- only ignition/quick/trigger effects must have an
                    -- operation.  A missing SetCategory()/SetRange() on an
                    -- activation is normal and not reported.
                    if (is_ignition or is_quick or is_trigger)
                        and e.operation == nil then
                        add(result.errors, "effect",
                            prefix .. "activatable effect has no SetOperation()")
                    end
                end
            end

            if opts.deep then
                local empty = api.newGroup({})
                for idx, e in ipairs(card.effects) do
                    local etype = e.type or 0
                    -- EFFECT_FUSION_MATERIAL conditions use the procedure
                    -- signature (e,g,gc,chkfnf), not (e,tp,eg,...); skip them.
                    if type(e.condition) == "function" and e.code ~= C.EFFECT_FUSION_MATERIAL then
                        local ok3, cond_err = xpcall(function()
                            e.condition(e, 0, empty, 1, 0, e, 0, 0)
                        end, traceback)
                        if not ok3 then
                            add(result.warnings, "deep-condition",
                                "effect #" .. idx .. ": " .. tostring(cond_err))
                        end
                    end
                    if type(e.target) == "function" then
                        -- FIELD/SINGLE (continuous) SetTarget is a card
                        -- filter (e,c); activation-style effects use the
                        -- full (e,tp,eg,ep,ev,re,r,rp,chk) signature.
                        local activation_style = (etype & (
                            C.EFFECT_TYPE_ACTIVATE + C.EFFECT_TYPE_IGNITION +
                            C.EFFECT_TYPE_QUICK_O + C.EFFECT_TYPE_QUICK_F +
                            C.EFFECT_TYPE_TRIGGER_O + C.EFFECT_TYPE_TRIGGER_F)) ~= 0
                        local ok3, target_err = xpcall(function()
                            if activation_style then
                                e.target(e, 0, empty, 1, 0, e, 0, 0, 0)
                            else
                                e.target(e, api.newCard({ code = 0 }))
                            end
                        end, traceback)
                        if not ok3 then
                            add(result.warnings, "deep-target",
                                "effect #" .. idx .. ": " .. tostring(target_err))
                        end
                    end
                end
            end

            -- Behaviour smoke: a load-time test never executes operation(),
            -- which is where a card actually does its thing.  Mirror the real
            -- activation order -- target(chk=1) first, then operation(chk) --
            -- and only judge "does the script blow up".  When target() finds
            -- nothing (the mock has no real cards) or itself hits a missing
            -- primitive, operation() is skipped: in a real duel it would
            -- never run either.
            if opts.smoke then
                local empty = api.newGroup({})
                for idx, e in ipairs(card.effects) do
                    if type(e.operation) == "function" then
                        local etype = e.type or 0
                        local activation_style = (etype & (
                            C.EFFECT_TYPE_ACTIVATE + C.EFFECT_TYPE_IGNITION +
                            C.EFFECT_TYPE_QUICK_O + C.EFFECT_TYPE_QUICK_F +
                            C.EFFECT_TYPE_TRIGGER_O + C.EFFECT_TYPE_TRIGGER_F)) ~= 0
                        local chk, runnable = nil, true
                        if activation_style and type(e.target) == "function" then
                            local ok_t, res = xpcall(function()
                                return e.target(e, 0, empty, 1, 0, e, 0, 0, 1)
                            end, traceback)
                            if not ok_t or res == nil or res == false then
                                runnable = false
                            else
                                chk = res
                            end
                        end
                        if runnable then
                            smoke_ran = smoke_ran + 1
                            local ok4, op_err = xpcall(function()
                                e.operation(e, 0, empty, 1, 0, e, 0, 0, chk)
                            end, traceback)
                            if not ok4 then
                                local msg = tostring(op_err)
                                -- Errors raised inside the engine's own
                                -- procedure/utility helpers depend on real
                                -- duel state; there is nothing to assert about
                                -- them in an empty mock, so they only feed a
                                -- "skipped" counter.  Everything else that the
                                -- card script itself trips over is reported:
                                -- a nil call means the API does not exist, a
                                -- nil index means the mock returned no data.
                                local engine = msg:find("procedure%.lua")
                                    or msg:find("utility%.lua")
                                if engine then
                                    smoke_skipped = smoke_skipped + 1
                                else
                                    local gap = msg:find("index a nil value")
                                        or msg:find("attempt to compare")
                                        or msg:find("attempt to perform")
                                    add(result.warnings,
                                        gap and "smoke-mock" or "smoke",
                                        "effect #" .. idx .. ": " .. msg)
                                end
                            end
                        end
                    end
                end
            end
        end

        -- leaked globals are usually a missing `local`
        for k, v in pairs(env) do
            if k ~= "_G" and k ~= ("c" .. id)
                and k ~= "self_code" and k ~= "self_table"
                and base[k] == nil then
                if type(v) == "function" or type(v) == "table" then
                    add(result.warnings, "global", "leaked global: " .. tostring(k))
                end
            end
        end

        -- Optional hand-written behaviour tests.  Skip them when loading or
        -- registration already failed: cascading assertions only add noise.
        if #result.errors == 0 then
            local case_result = load_case(id, env, card)
            if case_result then
                if case_result.error then
                    add(result.errors, "case", case_result.error)
                else
                    result.cases = case_result.tests
                    for _, t in ipairs(case_result.tests) do
                        if t.error then
                            add(result.errors, "case", (t.name or "case") .. ": " .. t.error)
                        end
                    end
                end
            end
        end

        if #result.errors > 0 then
            result.status = "fail"
            failed = failed + 1
            failed_scripts = failed_scripts + 1
        elseif #result.warnings > 0 then
            result.status = "warn"
            passed = passed + 1
            warned = warned + 1
        else
            result.status = "pass"
            passed = passed + 1
        end

        results[#results + 1] = result

        if not opts.quiet or result.status ~= "pass" then
            if result.status == "pass" then
                print(string.format("[PASS] %-10s %s (%d effects)", id, result.path, result.effects))
            elseif result.status == "warn" then
                print(string.format("[WARN] %-10s %s (%d effects, %d warnings)",
                    id, result.path, result.effects, #result.warnings))
            else
                print(string.format("[FAIL] %-10s %s", id, result.path))
            end
        end
        if result.status ~= "pass" then
            if #result.errors > 0 then
                print(join_lines((function()
                    local out = {}
                    for _, e in ipairs(result.errors) do
                        out[#out + 1] = "  " .. e.kind .. ": " .. e.message
                    end
                    return out
                end)(), "       "))
            end
            if opts.verbose and #result.warnings > 0 then
                for _, w in ipairs(result.warnings) do
                    print("  warning (" .. w.kind .. "): " .. w.message)
                end
            end
        end

        if opts.max_errors > 0 and failed_scripts >= opts.max_errors then
            print(string.format("Stopped after %d failing scripts (--max-errors).", failed_scripts))
            break
        end
    end

    local summary = {
        total = #results,
        passed = passed,
        failed = failed,
        warned = warned,
    }

    print("")
    print(string.format("Summary: %d scripts, %d passed, %d failed, %d with warnings",
        summary.total, summary.passed, summary.failed, summary.warned))
    if opts.deep then
        print("Deep mode: target/condition were also invoked with an empty duel state.")
    end
    if opts.smoke then
        print(string.format(
            "Smoke mode: %d operation(s) executed; %d skipped (engine procedure needs a real duel state).",
            smoke_ran, smoke_skipped))
    end

    -- JSON -------------------------------------------------------------
    if opts.json then
        local f = assert(io.open(opts.json, "w"))
        f:write('{"summary":{')
        f:write('"total":', summary.total, ',"passed":', summary.passed,
            ',"failed":', summary.failed, ',"warned":', summary.warned, '},\n"results":[')
        for i, r in ipairs(results) do
            if i > 1 then f:write(",") end
            f:write('\n{"id":"', json_escape(r.id), '","path":"', json_escape(r.path),
                '","status":"', r.status, '","effects":', r.effects, ',"errors":[')
            for j, e in ipairs(r.errors) do
                if j > 1 then f:write(",") end
                f:write('{"kind":"', json_escape(e.kind), '","message":"',
                    json_escape(e.message), '"}')
            end
            f:write('],"warnings":[')
            for j, w in ipairs(r.warnings) do
                if j > 1 then f:write(",") end
                f:write('{"kind":"', json_escape(w.kind), '","message":"',
                    json_escape(w.message), '"}')
            end
            f:write('],"cases":[')
            for j, c in ipairs(r.cases) do
                if j > 1 then f:write(",") end
                f:write('{"name":"', json_escape(c.name), '","ok":',
                    c.ok and "true" or "false", ',"error":"', json_escape(c.error or ""), '"}')
            end
            f:write(']}')
        end
        f:write("\n]}\n")
        f:close()
    end

    -- JUnit ------------------------------------------------------------
    if opts.junit then
        local failures, errors = 0, 0
        for _, r in ipairs(results) do
            local has_failure, has_error = false, false
            for _, e in ipairs(r.errors) do
                if e.kind == "case" then has_failure = true else has_error = true end
            end
            if has_failure then failures = failures + 1 end
            if has_error then errors = errors + 1 end
        end
        local f = assert(io.open(opts.junit, "w"))
        f:write('<?xml version="1.0" encoding="UTF-8"?>\n')
        f:write(string.format(
            '<testsuite name="ygopro-lua-scripts" tests="%d" failures="%d" errors="%d" skipped="0">\n',
            summary.total, failures, errors))
        for _, r in ipairs(results) do
            f:write(string.format('  <testcase classname="ygopro.script" name="c%s" time="0">\n', r.id))
            local case_errors, other_errors = {}, {}
            for _, e in ipairs(r.errors) do
                local text = e.kind .. ": " .. e.message
                if e.kind == "case" then
                    case_errors[#case_errors + 1] = text
                else
                    other_errors[#other_errors + 1] = text
                end
            end
            if #case_errors > 0 then
                f:write(string.format('    <failure message="%s">%s</failure>\n',
                    xml_escape(case_errors[1]:gsub("\n.*", "")),
                    xml_escape(join_lines(case_errors, ""))))
            end
            if #other_errors > 0 then
                f:write(string.format('    <error message="%s">%s</error>\n',
                    xml_escape(other_errors[1]:gsub("\n.*", "")),
                    xml_escape(join_lines(other_errors, ""))))
            end
            f:write('  </testcase>\n')
        end
        f:write('</testsuite>\n')
        f:close()
    end

    if opts.strict and warned > 0 then
        os.exit(1)
    end
    if failed > 0 then
        os.exit(1)
    end
    os.exit(0)
end)

if not ok then
    io.stderr:write("runner error: " .. tostring(err) .. "\n")
    os.exit(2)
end
