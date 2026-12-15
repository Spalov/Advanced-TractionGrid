-- gSLPE electrical kernel. All distances are metres, currents amperes,
-- resistance ohms, voltage volts and instantaneous power watts.
local P = PanMetroPower
local E = {Name = "gSLPE", FullName = "gruzin Salix Like Physics Engine", ReferenceVoltage = 750}
P.Physics = E

local solverLabels = {
    idle = "Ожидание контроллера", lua = "Lua", shadow = "Lua · сравнение с Salix",
    native = "Salix Electrical", fallback = "Резервный расчёт Lua", blocked = "Расчёт ATG приостановлен"
}

function E.DescribeSalix(info)
    local label = solverLabels[info.status] or "Нет данных"
    if info.runtime == "shared" then label = label .. " · общий Runtime"
    elseif info.runtime == "embedded" then label = label .. " · ATG Embedded" end
    local details = {
        "Запрошено   atg_gslpe_native " .. info.requested,
        "Состояние   " .. label,
        string.format("Теневых сравнений %d · расхождений %d", info.shadow_checks, info.mismatches),
        string.format("Ветвей на Salix %d · на резервном Lua %d", info.native_uses, info.fallbacks)
    }
    if info.status == "shadow" then
        label = label .. string.format(" · сравнений %d · расхождений %d", info.shadow_checks, info.mismatches)
    elseif info.status == "native" then
        label = label .. " · расчётов " .. info.native_uses
    end
    if info.runtime then
        local modules = {"Electrical"}
        if info.dc then modules[#modules + 1] = "Electrical.DC" end
        if info.thermal then modules[#modules + 1] = "Thermal" end
        if info.electrothermal then modules[#modules + 1] = "Electrothermal" end
        details[#details + 1] = "Мост Salix " .. (info.version or "") .. " · " .. table.concat(modules, ", ")
    end
    if (info.status == "native" and info.native_uses == 0) or (info.status == "shadow" and info.shadow_checks == 0) then
        details[#details + 1] = "Ожидается нагрузка на путевом отрезке с ненулевым сопротивлением."
    end
    if info.last_error then details[#details + 1] = info.last_error end
    return label, table.concat(details, "\n")
end

local function clamp(value, lower, upper)
    return math.max(lower, math.min(upper, value))
end

function E.CopperLoss(current, resistance)
    return current * current * resistance
end

function E.EnergyKWh(watts, seconds)
    return watts * seconds / 3600000
end

function E.AcceptRegen(draw, offered, efficiency)
    return math.min(draw, offered * efficiency)
end

function E.CompressorStarting(age, tau)
    return age < 5 * tau
end

function E.CompressorCurrent(voltage, start, running, age, tau)
    -- Use the exact nominal current once the transient ends. Running loads
    -- can be cached, whereas the transient is evaluated every grid step.
    local current = running
    if E.CompressorStarting(age, tau) then
        current = current + (start - running) * math.exp(-math.max(0, age) / tau)
    end
    return current * clamp(voltage / E.ReferenceVoltage, 0, 1.4)
end

-- Effective series DC approximation where no native line current is exposed.
-- At stall the reference current defines V/R. Speed sets the equivalent
-- counter-EMF. These coefficients describe gameplay estimates.
function E.TractionCurrent(voltage, command, speed, referenceCurrent, settings)
    settings = settings or P.EngineDefaults
    local emf = E.ReferenceVoltage * settings.motor_emf * clamp(speed / settings.motor_speed, 0, 1)
    return referenceCurrent * command * clamp((voltage - emf) / E.ReferenceVoltage, 0, 1.4)
end

-- Divide a wagon's injection among live pickups with close voltages.
-- Each contact contributes at most once. Lower-voltage isolated supplies
-- cannot sink current through a wagon in this network model.
function E.Distribute(contacts, highest, settings, previous, dt)
    settings = settings or P.EngineDefaults
    local sum = 0
    for _, contact in ipairs(contacts) do
        contact.weight = math.max(0, 1 - (highest - contact.voltage) / settings.pickup_window)
        sum = sum + contact.weight
    end
    if sum <= 0 then return end
    for _, contact in ipairs(contacts) do contact.weight = contact.weight / sum end

    -- Reset the history as soon as one of the physical or electrical contacts
    -- changes. An isolated pickup cannot retain a share through smoothing.
    if not previous or #previous ~= #contacts then return end
    for i, contact in ipairs(contacts) do
        local old = previous[i]
        if old.bogey ~= contact.bogey or old.id ~= contact.id or old.branch ~= contact.branch
            or old.cable ~= contact.cable then return end
    end
    local elapsed = clamp(dt or 0, 0, .25)
    local weight = 1 - math.exp(-elapsed / settings.pickup_response)
    for i, contact in ipairs(contacts) do
        local old = previous[i].weight
        contact.weight = old + (contact.weight - old) * weight
    end
end

local function byDistance(a, b)
    return a.metres < b.metres
end

-- One explicitly fed track interval. Sweep upstream for branch currents
-- (Kirchhoff), then downstream for voltages (Ohm). Equal distances are a
-- single electrical node. The points also serve interpolated pickup reads.
function E.SolveBranch(nodes, ohmsPerKm, bus, floor, ceiling, regenFraction)
    table.sort(nodes, byDistance)
    local current = 0
    for i = #nodes, 1, -1 do
        local node = nodes[i]
        current = current + node.draw - node.regen * regenFraction
        node.through = current
    end
    local previousMetres, raw, voltage = 0, bus, bus
    local loss, limited = 0, false
    for _, node in ipairs(nodes) do
        local resistance = (node.metres - previousMetres) * ohmsPerKm / 1000
        local idealVoltage = raw - node.through * resistance
        local nextVoltage = clamp(idealVoltage, floor, ceiling)
        -- When a limit applies, use the voltage drop delivered at the edge.
        if raw == voltage and idealVoltage == nextVoltage then
            loss = loss + E.CopperLoss(node.through, resistance)
        else
            loss = loss + node.through * (voltage - nextVoltage)
        end
        raw, limited = idealVoltage, limited or idealVoltage ~= nextVoltage
        node.raw, node.voltage = raw, nextVoltage
        previousMetres, voltage = node.metres, nextVoltage
    end
    return math.max(0, loss), limited
end

function E.BranchVoltage(profile, branch, metres)
    local nodes = profile.branches[branch]
    if not nodes or #nodes == 0 then return profile.bus end
    local low, high = 1, #nodes
    while low < high do
        local mid = math.floor((low + high) / 2)
        if nodes[mid].metres < metres then low = mid + 1 else high = mid end
    end
    local right, left = nodes[low], nodes[low - 1]
    if metres >= right.metres then return right.voltage end
    local start, raw = left and left.metres or 0, left and left.raw or profile.bus
    if right.metres <= start then return right.voltage end
    local position = (metres - start) / (right.metres - start)
    return clamp(raw + (right.raw - raw) * position, profile.floor, profile.ceiling)
end
