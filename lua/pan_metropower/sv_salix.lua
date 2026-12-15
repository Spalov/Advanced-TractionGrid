-- ATG Bridge. The grid negotiates ownership before sampling any section.
-- Validation and shadow comparison follow Bridges/ATG/lua/pan_metropower/gslpe_native.lua.
if not SERVER then return end
local P, E = PanMetroPower, PanMetroPower.Physics
if E.GslpeNative then return end

local mode = GetConVar("atg_gslpe_native") or CreateConVar("atg_gslpe_native", "0", FCVAR_ARCHIVE,
    "ATG Electrical: use 0 (Lua) for the public release", 0, 2)
local reference = E.SolveBranch
local backend, reserved, attempted
local stats = {status = "idle", shadow_checks = 0, mismatches = 0, native_uses = 0, fallbacks = 0}
E.GslpeNative = stats

local function requestedMode()
    local value = mode:GetInt()
    if value == 1 or value == 2 then return value end
    return 0
end

local function loadBinary()
    if not GSLPE_ATG then
        local suffix = system.IsWindows() and "win" or system.IsLinux() and "linux"
        if not suffix then return nil, "Платформа не поддерживается" end
        suffix = suffix .. (jit.arch == "x64" and "64" or suffix == "win" and "32" or "")
        if not file.Exists("lua/bin/gmsv_gslpe_atg_" .. suffix .. ".dll", "GAME") then
            return nil, "Тестовый модуль недоступен. Используется Lua."
        end
        require("gslpe_atg")
    end
    local module = GSLPE_ATG
    if type(module) ~= "table" or module.abi ~= 1 or type(module.SolveBranch) ~= "function"
        or type(module.SetMode) ~= "function" then return nil, "Несовместимый ABI ATG Bridge" end
    return module
end

local function setStatus(status, issue)
    if stats.status == status and stats.last_error == issue then return end
    stats.status, stats.last_error = status, issue
    P.SnapshotCache = nil
    if issue then P.Log("ATG · " .. issue) end
end

-- Do not relay exception traces or paths from third-party hosts to clients.
local SALIX_NOT_FOUND, SALIX_BUSY, SALIX_INCOMPATIBLE = 2, 3, 11
local reasons = {
    busy = "сеть уже занята", ["not found"] = "в общем Runtime нет активной Electrical",
    ["incompatible version"] = "несовместимая версия Runtime",
    host = "хост не подтвердил регистрацию", release = "не удалось освободить сеть"
}
reasons[SALIX_NOT_FOUND] = reasons["not found"]
reasons[SALIX_BUSY] = reasons.busy
reasons[SALIX_INCOMPATIBLE] = reasons["incompatible version"]
local function refused(reason)
    local issue = "Отказ в управлении сетью · " .. (reasons[reason] or "нет подтверждения от контроллера")
    setStatus("blocked", issue)
    return false, issue
end

-- A second addon may already be using the very same GMod module. SetMode
-- changes its existing lease, so calling it here would adopt somebody else's
-- reservation without ever reaching the Runtime's duplicate-claim check.
local function alreadyOpen(module)
    if type(module) ~= "table" or module.abi ~= 1 or type(module.GetStatus) ~= "function" then return false end
    local ok, data = pcall(module.GetStatus)
    return ok and type(data) == "table" and (data.mode == 1 or data.mode == 2)
end

local function allowLua()
    local module = GSLPE_ATG
    if type(module) ~= "table" or module.abi ~= 1 then return true end
    if type(module.CanUseLua) == "function" then
        local ok, ready, reason, code = pcall(module.CanUseLua)
        if not ok or ready ~= true then return refused(code or reason or ready) end
    elseif alreadyOpen(module) then
        return refused("busy")
    end
    return true
end

local function release()
    if reserved then
        local ok, done = pcall(backend.SetMode, 0)
        if not ok or done ~= true then return refused("release") end
        reserved = nil
    end
    return true
end

function E.StopSalix()
    local ok, reason = release()
    if not ok then return false, reason end
    attempted, backend = nil, nil
    if stats.status ~= "blocked" then setStatus("idle") end
    return true
end

function E.PrepareSalix()
    local selected = requestedMode()
    if selected == 0 then
        -- Never load a binary for Lua mode. Respect a known existing owner.
        if stats.status == "lua" then return allowLua() end
        local ok, reason = E.StopSalix()
        if not ok then return false, reason end
        ok, reason = allowLua()
        if not ok then return false, reason end
        setStatus("lua")
        return true
    end
    if not attempted then
        attempted = true
        local ok, module, message = pcall(loadBinary)
        if not ok or not module then
            local free, issue = allowLua()
            if not free then attempted = nil return false, issue end
            setStatus("fallback", ok and message or "Ошибка загрузки тестового модуля")
            return true
        end
        backend = module
    end
    if not backend then return allowLua() end
    -- The host may install its v1 provider now that the GMod module is loaded.
    -- Discovery and control acquisition happen inside Bridge::open.
    if not reserved then
        if alreadyOpen(backend) then return refused("busy") end
        local ok, ready = pcall(hook.Run, "ATG_SalixBridgeReady")
        if not ok or ready == false then return refused("host") end
        if alreadyOpen(backend) then return refused("busy") end
    end
    local ok, ready, reason, code = pcall(backend.SetMode, selected)
    if not ok or ready ~= true then return refused(code or reason or ready) end
    if reserved ~= selected or stats.status == "blocked" then
        reserved = selected
        setStatus(selected == 1 and "shadow" or "native")
    end
    return true
end

function E.SalixStatus()
    local result = {
        requested = requestedMode(), effective = reserved or 0, status = stats.status,
        shadow_checks = stats.shadow_checks, mismatches = stats.mismatches,
        native_uses = stats.native_uses, fallbacks = stats.fallbacks, last_error = stats.last_error
    }
    if stats.status == "blocked" or stats.status == "idle" then result.effective = nil end
    if reserved and type(backend.GetStatus) == "function" then
        local ok, data = pcall(backend.GetStatus)
        if ok and type(data) == "table" and data.mode == reserved and type(data.shared) == "boolean" then
            result.runtime = data.shared and "shared" or "embedded"
            if type(data.version) == "string" and #data.version <= 32 and data.version:match("^[%w.+%-]+$") then
                result.version = data.version
            end
            result.dc, result.thermal = data.dc == true, data.thermal == true
            result.electrothermal = data.electrothermal == true
        end
    end
    return result
end

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function close(actual, expected)
    return finite(actual) and finite(expected)
        and math.abs(actual - expected) <= 1e-9 + 1e-10 * math.abs(expected)
end

local function validate(nodes, samples, loss, limited, floor, ceiling)
    if type(samples) ~= "table" or #samples ~= #nodes or not finite(loss) or loss < 0
        or type(limited) ~= "boolean" then return false end
    local seen, last = {}, -1
    for index = 1, #nodes do
        local sample = samples[index]
        if type(sample) ~= "table" or not finite(sample.index) or sample.index % 1 ~= 0
            or sample.index < 1 or sample.index > #nodes or seen[sample.index]
            or not finite(sample.metres) or sample.metres < 0 or sample.metres < last
            or not finite(sample.through) or not finite(sample.raw) or not finite(sample.voltage)
            or sample.voltage < floor or sample.voltage > ceiling
            or not close(sample.voltage, math.max(floor, math.min(ceiling, sample.raw)))
            or type(nodes[sample.index]) ~= "table" or sample.metres ~= nodes[sample.index].metres then
            return false
        end
        sample.node = nodes[sample.index]
        seen[sample.index], last = true, sample.metres
    end
    return true
end

local function agrees(samples, native_loss, native_limited, lua_loss, lua_limited)
    if native_limited ~= lua_limited or not close(native_loss, lua_loss) then return false end
    for index, sample in ipairs(samples) do
        local tied = (samples[index - 1] and samples[index - 1].metres == sample.metres)
            or (samples[index + 1] and samples[index + 1].metres == sample.metres)
        local node = sample.node
        if not close(sample.raw, node.raw) or not close(sample.voltage, node.voltage)
            or (not tied and not close(sample.through, node.through)) then return false end
    end
    return true
end

function E.SolveBranch(nodes, resistance, bus, floor, ceiling, fraction)
    if stats.status == "blocked" then error(stats.last_error) end
    if not reserved then
        if stats.status == "fallback" then stats.fallbacks = stats.fallbacks + 1 end
        return reference(nodes, resistance, bus, floor, ceiling, fraction)
    end
    local ok, samples, loss, limited = pcall(backend.SolveBranch, nodes, resistance, bus, floor, ceiling, fraction)
    if not ok or not validate(nodes, samples, loss, limited, floor, ceiling) then
        local busy = ok and not samples and (limited == SALIX_BUSY or loss == "busy")
        if busy or (not ok and (samples == SALIX_BUSY or samples == "busy"
            or type(samples) == "string" and samples:match(": busy$"))) then
            local _, issue = refused("busy")
            error(issue)
        end
        local released, issue = release()
        if not released then error(issue) end
        backend = nil
        local free, conflict = allowLua()
        if not free then error(conflict) end
        stats.fallbacks = stats.fallbacks + 1
        setStatus("fallback", "Ошибка тестового расчёта. Повторный поиск через режим 0")
        return reference(nodes, resistance, bus, floor, ceiling, fraction)
    end
    if reserved == 1 then
        local luaLoss, luaLimited = reference(nodes, resistance, bus, floor, ceiling, fraction)
        stats.shadow_checks = stats.shadow_checks + 1
        if not agrees(samples, loss, limited, luaLoss, luaLimited) then
            stats.mismatches = stats.mismatches + 1
            setStatus("shadow", "Результаты тестового расчёта и Lua разошлись")
        end
        return luaLoss, luaLimited
    end
    for index, sample in ipairs(samples) do
        local node = sample.node
        node.through, node.raw, node.voltage = sample.through, sample.raw, sample.voltage
        nodes[index] = node
    end
    stats.native_uses = stats.native_uses + 1
    return loss, limited
end
