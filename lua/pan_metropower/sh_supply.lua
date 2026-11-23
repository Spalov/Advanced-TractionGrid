-- Validation and planning for the optional map-local supply scheme.
local P = PanMetroPower
P.SupplySourceLimit = 16
P.SupplyLinkLimit = 32

local layoutFields = {enabled=true, sources=true, links=true}
local sourceFields = {id=true, name=true, capacity=true}
local linkFields = {zone=true, primary=true, reserve=true, dispatch=true}
local switchTargets = {primary=true, reserve=true, off=true}

local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function integerInRange(value, minimum, maximum)
    return finite(value) and value >= minimum and value <= maximum and value % 1 == 0
end

local function knownFields(record, allowed)
    if type(record) ~= "table" then return false end
    for key in pairs(record) do
        if not allowed[key] then return false end
    end
    return true
end

local function arrayLength(array, maximum)
    if type(array) ~= "table" then return end
    local count, last = 0, 0
    for key in pairs(array) do
        if not integerInRange(key, 1, maximum) then return end
        count = count + 1
        last = math.max(last, key)
    end
    if last == count then return count end
end

local function validSourceID(id)
    return type(id) == "string" and #id <= 32 and id:match("^[a-z0-9][a-z0-9_%-]*$") ~= nil
end

function P.SupplyDefaultLayout()
    return {enabled=false, sources={}, links={}}
end

function P.ValidateSupplyLayout(input)
    if not knownFields(input, layoutFields) or type(input.enabled) ~= "boolean" then
        return nil, "Некорректная схема питания."
    end
    local sourceCount = arrayLength(input.sources, P.SupplySourceLimit)
    local linkCount = arrayLength(input.links, P.SupplyLinkLimit)
    if not sourceCount or not linkCount then
        return nil, "Некорректный список источников или привязок секций."
    end
    if input.enabled and linkCount == 0 then
        return nil, "Привяжите хотя бы одну секцию, чтобы включить схему питания."
    end

    local result = {enabled=input.enabled, sources={}, links={}}
    local sources, zones = {}, {}
    for i = 1, sourceCount do
        local source = input.sources[i]
        if not knownFields(source, sourceFields) or not validSourceID(source.id) then
            return nil, "ID источника: 1–32 символа a–z, 0–9, дефис или подчёркивание."
        end
        if sources[source.id] then
            return nil, "ID источников должны быть уникальными."
        end
        local name, nameError = P.ValidatePowerZoneName(source.name)
        if not name then return nil, nameError end
        if not integerInRange(source.capacity, 250, 100000) then
            return nil, "Предел тока источника: целое число от 250 до 100000 А."
        end
        sources[source.id] = true
        result.sources[i] = {id=source.id, name=name, capacity=source.capacity}
    end
    for i = 1, linkCount do
        local link = input.links[i]
        if not knownFields(link, linkFields) or not integerInRange(link.zone, 1, 2147483646) then
            return nil, "Некорректный номер секции в схеме питания."
        end
        if zones[link.zone] then return nil, "Секция уже привязана к источнику." end
        if not validSourceID(link.primary) or not sources[link.primary] then
            return nil, "Укажите основной источник из схемы питания."
        end
        if link.reserve ~= nil and
            (not validSourceID(link.reserve) or not sources[link.reserve] or link.reserve == link.primary) then
            return nil, "Резервный источник должен быть указан в схеме и отличаться от основного."
        end
        if link.dispatch ~= nil and type(link.dispatch) ~= "boolean" then
            return nil, "Некорректное разрешение на переключение секции."
        end
        zones[link.zone] = true
        result.links[i] = {zone=link.zone, primary=link.primary, reserve=link.reserve, dispatch=link.dispatch == true}
    end

    table.sort(result.sources, function(a, b) return a.id < b.id end)
    table.sort(result.links, function(a, b) return a.zone < b.zone end)
    return result
end

function P.SupplySourceForLink(link, state)
    if state == nil or state == "primary" then return link.primary end
    if state == "reserve" then return link.reserve end
end

-- The caller supplies gross demand, including the last known demand for an isolated zone.
-- The controller checks availability and live protection separately before closing an input.
function P.PlanSupplySwitch(layout, statesByZone, loadByZone, zone, target)
    if not layout.enabled then return nil, "Схема питания выключена." end
    if not switchTargets[target] then return nil, "Неизвестное положение переключателя." end

    local link
    for _, entry in ipairs(layout.links) do
        if entry.zone == zone then
            link = entry
            break
        end
    end
    if not link then return nil, "Секция не входит в схему питания." end
    if target == "off" then return {zone=zone, target=target, load=0, capacity=0} end

    local id = P.SupplySourceForLink(link, target)
    if not id then return nil, "Для секции не настроен резервный источник." end

    local source
    for _, entry in ipairs(layout.sources) do
        if entry.id == id then
            source = entry
            break
        end
    end
    if not source then return nil, "Источник не найден в схеме питания." end

    local total = 0
    for _, entry in ipairs(layout.links) do
        local state = statesByZone[entry.zone]
        if entry.zone == zone then state = target end
        if state ~= nil and (not switchTargets[state] or (state == "reserve" and not entry.reserve)) then
            return nil, "Некорректное состояние секции в схеме питания."
        end
        if P.SupplySourceForLink(entry, state) == id then
            local load = loadByZone[entry.zone]
            if load ~= nil and (not finite(load) or load < 0) then
                return nil, "Нагрузка секции неизвестна. Обновите данные."
            end
            total = total + (load or 0)
        end
    end
    if total > source.capacity then
        return nil, string.format("Расчётная нагрузка источника %.0f А превышает предел %d А.", total, source.capacity)
    end
    return {zone=zone, target=target, source=id, load=total, capacity=source.capacity}
end

-- 'offered' is raw regenerative current. Apply efficiency once before matching load.
function P.AcceptSupplyRegen(draw, offered, efficiency)
    draw = finite(draw) and math.max(0, draw) or 0
    offered = finite(offered) and math.max(0, offered) or 0
    efficiency = finite(efficiency) and math.max(0, math.min(1, efficiency)) or 0
    local usable = offered * efficiency
    local accepted = math.min(draw, usable)
    return accepted, usable - accepted, draw - accepted
end
