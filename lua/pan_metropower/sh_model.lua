-- Advanced TractionGrid: pure shared configuration and traction-power model.
-- Lua 5.1 compatible. This file deliberately has no dependency on Garry's Mod.
PanMetroPower = PanMetroPower or {}
local P = PanMetroPower
P.Version = "1.8.2"
P.Title = "ATG (Advanced TractionGrid)"
P.ReleaseKind = "critical"
P.ReleaseKinds = {
    {id="critical",name="Критическое обновление",colorName="Красный",rgb={248,92,100}},
    {id="fix",name="Багфикс",colorName="Оранжевый",rgb={255,146,51}},
    {id="performance",name="Оптимизация",colorName="Жёлтый",rgb={250,213,84}},
    {id="feature",name="Новые функции",colorName="Зелёный",rgb={67,217,136}},
    {id="interface",name="Интерфейс и удобство",colorName="Синий",rgb={66,171,255}}
}

P.Schema = {
    {key="enabled", label="Система питания включена", kind="boolean", default=true, help="ATG берёт управление сетью и питанием тележек на себя. При отключении восстанавливает предыдущие обработчики питания."},
    {key="source_min", label="Минимум подстанции, В", kind="number", min=300, max=1000, default=775, decimals=0, help="Нижняя граница напряжения источника до потерь под нагрузкой."},
    {key="source_max", label="Максимум подстанции, В", kind="number", min=300, max=1000, default=805, decimals=0, help="Верхняя граница напряжения источника и напряжения рекуперации."},
    {key="fluctuation_min", label="Минимальный интервал колебаний, с", kind="number", min=0.5, max=180, default=8, decimals=1, help="Минимальное время до выбора новой случайной цели напряжения."},
    {key="fluctuation_max", label="Максимальный интервал колебаний, с", kind="number", min=0.5, max=180, default=18, decimals=1, help="Максимальное время до выбора новой случайной цели напряжения."},
    {key="slew_rate", label="Скорость колебаний источника, В/с", kind="number", min=0.1, max=500, default=8, decimals=1, help="Ограничивает скорость перехода к новой цели; нагрузка учитывается отдельно."},
    {key="ripple", label="Пульсации источника, В", kind="number", min=0, max=30, default=1, decimals=1, help="Амплитуда малых плавных пульсаций внутри заданного диапазона."},
    {key="resistance", label="Сопротивление фидера, Ом", kind="number", min=0, max=0.2, default=0.003, decimals=3, help="Падение напряжения равно суммарному току фидера, умноженному на это сопротивление."},
    {key="floor_voltage", label="Минимум под нагрузкой, В", kind="number", min=0, max=1000, default=720, decimals=0, help="Ограничение обычной просадки. Аварийное отключение даёт 0 В; учебная просадка может быть ниже этого порога."},
    {key="current_limit", label="Длительный допустимый ток, А", kind="number", min=250, max=50000, default=24000, decimals=0, help="Ток выше предела нагревает защиту по квадрату превышения. Рекуперация также учитывается."},
    {key="trip_delay", label="Тепловая выдержка защиты, с", kind="number", min=0.1, max=60, default=8, decimals=1, help="При токе 1,414 от предела холодная защита срабатывает примерно за это время; при большем токе быстрее."},
    {key="reclose_delay", label="Пауза перед повторным включением, с", kind="number", min=1, max=300, default=8, decimals=1, help="После перегрузки питание выключается, затем автоматически пробует восстановиться."},
    {key="recovery_rate", label="Восстановление питания, В/с", kind="number", min=1, max=1000, default=250, decimals=0, help="Ограничивает рост выходного напряжения после просадки, отключения или ручного сброса."},
    {key="regen_efficiency", label="Приём рекуперации, доля", kind="number", min=0, max=1, default=0.65, decimals=2, help="Доля возвращаемого тока, принятая сетью. Штатный Iexit имеет приоритет; расчёт разрешён только типам с рекуперацией."},
    {key="auxiliary_current", label="Вспомогательный ток на вагон, А", kind="number", min=0, max=100, default=8, decimals=1, help="Добавочный ток освещения, управления и вспомогательных цепей каждого подключённого вагона."},
    {key="protection", label="Защита от перегрузки", kind="boolean", default=true, help="Включает тепловое отключение и автоматическую попытку повторного включения."}
}

-- Adapter defaults are gameplay estimates, not manufacturer specifications.
P.TrainParameterSchema = {
    {key="base_current", label="Базовый ток, А", min=0,max=100,default=0},
    {key="traction_current", label="Расчётный тяговый ток, А", min=0,max=5000,default=650},
    {key="max_current", label="Максимальный ток вагона, А", min=50,max=10000,default=1800},
    {key="aux_scale", label="Множитель собственных нужд", min=0,max=10,default=1},
    {key="has_compressor", label="Есть мотор-компрессор", kind="boolean",default=true,help="Нагрузка возникает только при включении МК в самом поезде и наличии питания."},
    {key="mk_start", label="Пусковой ток МК, А", min=0,max=500,default=65,help="Ток в начале запуска при 750 В. Должен быть не меньше номинального тока."},
    {key="mk_run", label="Номинальный ток МК, А", min=0,max=200,default=18,help="Ток после разгона при 750 В. При выключении компрессора его нагрузка равна нулю."},
    {key="mk_tau", label="Постоянная времени пуска МК, с", min=0.1,max=15,default=0.8,help="Избыток пускового тока плавно убывает: за это время остаётся около 37%; через пять таких интервалов — номинальный режим."},
    {key="regen_capable", label="Расчётная рекуперация", kind="boolean",default=false},
    {key="regen_current", label="Расчётный ток возврата, А", min=0,max=5000,default=500},
    {key="regen_scale", label="Коэффициент возврата вагона", min=0,max=1,default=1}
}
P.TrainTypes = {
    generic={traction_current=650, max_current=1800},
    ["717"]={traction_current=700,max_current=2000},
    ej={traction_current=580,max_current=1700,aux_scale=0.8,mk_start=75,mk_run=20},
    ["540"]={traction_current=720,max_current=2100,aux_scale=1.1},
    ["760"]={traction_current=900,max_current=2400,aux_scale=1.5,mk_start=55,mk_run=16,regen_capable=true,regen_current=700},
    ["761"]={traction_current=900,max_current=2400,aux_scale=1.5,mk_start=55,mk_run=16,has_compressor=true,regen_capable=true,regen_current=700},
    ["720"]={traction_current=800,max_current=2400},
    ["722"]={traction_current=900,max_current=2600},
    ["740"]={traction_current=1000,max_current=3200},
    ["765"]={traction_current=1000,max_current=2800},
    ["775"]={traction_current=1000,max_current=2800}
}
P.TrainTypeOrder = {"generic","717","ej","540","720","722","740","760","761","765","775"}
local groups = {
    enabled="Основное", source_min="Источник", source_max="Источник", fluctuation_min="Источник",
    fluctuation_max="Источник", slew_rate="Источник", ripple="Источник", resistance="Сеть и защита",
    floor_voltage="Сеть и защита", current_limit="Сеть и защита", trip_delay="Сеть и защита",
    reclose_delay="Сеть и защита", recovery_rate="Сеть и защита", protection="Сеть и защита",
    regen_efficiency="Потребители", auxiliary_current="Потребители"
}
for _, item in ipairs(P.Schema) do item.category=groups[item.key] end
local extras = {
    {key="rail_ohm_km",label="Сопротивление пути, Ом/км",kind="number",min=0,max=0.2,default=0,decimals=3,zoneOnly=true,help="Суммарное сопротивление контактного и обратного рельса на километр. Действует на отрезках, привязанных к путям. 0 сохраняет одинаковое напряжение по всей зоне."},
    {key="rail_feed_end",label="Ввод питания от конца пути",kind="number",min=0,max=1,default=0,decimals=0,zoneOnly=true,help="0 — ввод от меньшей путевой координаты, 1 — от большей. Для каждого отрезка зоны используется выбранная сторона."},
    {key="compressor_enabled",label="Моделировать мотор-компрессоры",kind="boolean",default=true,category="Потребители",help="Расчёт пуска и работы МК для поездов без штатной телеметрии. Штатный ток остаётся в балансе."},
    {key="generic_enabled",label="Универсальная модель нагрузки",kind="boolean",default=true,category="Потребители",help="Неизвестные составы используют оценку по тяге, скорости и напряжению. Оценка отмечается в списке поездов."},
    {key="simulation_interval",label="Шаг расчёта сети, с",kind="number",min=0.05,max=0.25,default=0.1,decimals=2,category="Производительность",help="Защита и энергия интегрируются по времени. Больший шаг уменьшает частоту расчётов, но замедляет реакцию."},
    {key="telemetry_interval",label="Обновление панели, с",kind="number",min=0.5,max=5,default=1,decimals=1,category="Производительность",help="Данные передаются только администраторам с открытой панелью. Один снимок используется для нескольких клиентов."}
}
for _,item in ipairs(extras) do P.Schema[#P.Schema+1]=item end

P.Defaults = {}
local descriptors = {}
for _, field in ipairs(P.Schema) do
    P.Defaults[field.key] = field.default
    descriptors[field.key] = field
end

P.Defaults.train_overrides = {}

local function finite(value)
    return type(value) == "number" and value == value and value > -math.huge and value < math.huge
end

-- Effective coefficients for the gSLPE gameplay model. The file envelope has a
-- separate format so older ATG releases can still read the scalar map settings.
P.EngineSettingsFormat = 1
P.ConfigRevisionLimit = 2147483647
P.EngineSchema = {
    {key="track_resistance", group="Путевые зоны", label="Сопротивление новых отрезков, Ом/км",
        min=0,max=.2,default=.012,decimals=3,help="Начальное значение для новой зоны по светофорам. Действующие зоны редактируются отдельно."},
    {key="pickup_window", group="Токосъём", label="Диапазон распределения тока, В",
        min=5,max=60,default=20,decimals=0,help="В пределах этого перепада тележки могут делить нагрузку вагона."},
    {key="pickup_response", group="Токосъём", label="Постоянная времени перераспределения, с",
        min=.25,max=2,default=.45,decimals=2,help="Больше время — плавнее переток нагрузки между доступными тележками. Обрыв контакта действует сразу."},
    {key="motor_emf", group="Расчёт тяги", label="Доля противо-ЭДС",
        min=0,max=1,default=.8,decimals=2,help="Доля от 750 В на опорной скорости. Используется для вагонов с расчётным током тяги."},
    {key="motor_speed", group="Расчёт тяги", label="Опорная скорость, км/ч",
        min=40,max=180,default=110,decimals=0,help="Скорость, на которой модель достигает заданной доли противо-ЭДС."},
    {key="cooling_live", group="Тепловая защита", label="Выдержка охлаждения под питанием",
        min=1,max=12,default=3,decimals=1,help="Множитель тепловой выдержки секции. Рост множителя замедляет остывание при токе ниже уставки."},
    {key="cooling_open", group="Тепловая защита", label="Выдержка охлаждения при отключении",
        min=1,max=12,default=2,decimals=1,help="Множитель тепловой выдержки секции после отключения или срабатывания защиты."}
}
local engineDescriptors = {}
P.EngineDefaults = {}
for _, field in ipairs(P.EngineSchema) do
    P.EngineDefaults[field.key] = field.default
    engineDescriptors[field.key] = field
end
P.Defaults.gslpe = P.EngineDefaults

function P.ValidateEngineSettings(input, base)
    if type(input) ~= "table" then return nil, "Ожидалась таблица параметров gSLPE." end
    local result = {}
    for key, field in pairs(engineDescriptors) do
        local value = base and base[key]
        result[key] = value == nil and field.default or value
    end
    for key, value in pairs(input) do
        local field = engineDescriptors[key]
        if not field then return nil, "Неизвестный параметр gSLPE." end
        if not finite(value) or value < field.min or value > field.max then
            return nil, "Недопустимое значение «"..field.label.."»."
        end
        result[key] = value
    end
    return result
end

P.ProfileOrder = {"balanced","arcade","realistic","stress"}
P.ProfileLabels = {balanced="Баланс",arcade="Аркада",realistic="Реализм",stress="Испытания",custom="Пользовательский"}
P.Profiles = {
    arcade = {
        source_min=775, source_max=800, fluctuation_min=10, fluctuation_max=25,
        slew_rate=5, ripple=0.5, resistance=0.001, floor_voltage=740, current_limit=30000,
        trip_delay=8, reclose_delay=8, recovery_rate=250, regen_efficiency=0.65,
        auxiliary_current=8, protection=true,
        gslpe=P.ValidateEngineSettings({track_resistance=0})
    },
    realistic = {
        source_min=760, source_max=825, fluctuation_min=5, fluctuation_max=14,
        slew_rate=14, ripple=1.5, resistance=0.012, floor_voltage=550, current_limit=16000,
        trip_delay=5, reclose_delay=10, recovery_rate=150, regen_efficiency=0.65,
        auxiliary_current=8, protection=true,
        gslpe=P.ValidateEngineSettings({track_resistance=.025,pickup_window=16})
    },
    stress = {
        source_min=660, source_max=850, fluctuation_min=1, fluctuation_max=4,
        slew_rate=55, ripple=5, resistance=0.03, floor_voltage=350, current_limit=8000,
        trip_delay=2, reclose_delay=12, recovery_rate=85, regen_efficiency=0.5,
        auxiliary_current=12, protection=true,
        gslpe=P.ValidateEngineSettings({track_resistance=.04,pickup_window=16})
    }
}
local balanced = {}
for key in pairs(P.Profiles.arcade) do balanced[key] = P.Defaults[key] end
balanced.gslpe = P.ValidateEngineSettings({})
P.Profiles.balanced = balanced
P.Profiles.safe = P.Profiles.arcade -- existing console aliases
P.ProfileLabels.safe = P.ProfileLabels.arcade
P.LegacyEngineSettings = P.ValidateEngineSettings({track_resistance=0})

function P.MatchProfile(config)
    local function matches(profile)
        for key, value in pairs(profile) do
            if key ~= "gslpe" and config[key] ~= value then return false end
        end
        local engine = config.gslpe or P.EngineDefaults
        for key, value in pairs(profile.gslpe) do
            if engine[key] ~= value then return false end
        end
        return true
    end
    for _, id in ipairs(P.ProfileOrder) do
        if matches(P.Profiles[id]) then return id end
    end
    return "custom"
end

local function clamp(value, lower, upper)
    return math.max(lower, math.min(upper, value))
end

local function approach(value, target, distance)
    if value < target then return math.min(target, value + distance) end
    return math.max(target, value - distance)
end

local trainDescriptors = {}
for _, field in ipairs(P.TrainParameterSchema) do trainDescriptors[field.key] = field end

-- Validate a partial parameter map against its effective type defaults. This
-- boundary is shared by saved settings and adapter registration; registration
-- must never temporarily replace a live type merely to validate a candidate.
function P.ValidateTrainParameters(input, defaults)
    if type(input) ~= "table" then return nil, "Неверные параметры типа поезда" end
    defaults = defaults or {}
    local result = {}
    for key, value in pairs(input) do
        local field = trainDescriptors[key]
        if not field then return nil, "Неизвестный параметр поезда" end
        if field.kind == "boolean" then
            if type(value) ~= "boolean" then return nil, "Ожидалось логическое значение" end
        elseif not finite(value) or value < field.min or value > field.max then
            return nil, "Параметр поезда вне допустимого диапазона"
        end
        result[key] = value
    end
    local start = result.mk_start or defaults.mk_start or trainDescriptors.mk_start.default
    local run = result.mk_run or defaults.mk_run or trainDescriptors.mk_run.default
    if start < run then return nil, "Пусковой ток МК не может быть ниже рабочего" end
    return result
end

-- Auto-refresh can reload this shared file without re-running another addon's
-- registration hook. Rehydrate only custom defaults from the validated server
-- registry; built-in types above must receive this file's current definitions.
-- Reject legacy/corrupt registry parameters instead of keeping stale live cache
-- entries. The normal server loader will register the built-ins again later.
if type(P.Adapters) == "table" then
    for id, adapter in pairs(P.Adapters) do
        if P.TrainTypes[id] == nil then
            local validId = type(id) == "string" and #id <= 32 and id:match("^[a-zA-Z0-9_]+$")
            local supplied = type(adapter) == "table" and adapter.parameters
            if supplied == nil then supplied = {} end
            local parameters = validId and type(adapter) == "table" and P.ValidateTrainParameters(supplied)
            local overrides = P.Config and P.Config.train_overrides and P.Config.train_overrides[id]
            if parameters and (not overrides or P.ValidateTrainParameters(overrides, parameters)) then
                P.TrainTypes[id] = parameters
            else
                P.Adapters[id] = nil
            end
        end
    end
    P.AdapterRevision = (P.AdapterRevision or 0) + 1
end

-- Return a new complete configuration, or nil + a human-readable error.
-- Values are never silently coerced, rounded or clamped at the trust boundary.
function P.ValidateConfig(input, base)
    if type(input) ~= "table" then return nil, "Настройки должны быть таблицей." end
    if base ~= nil and type(base) ~= "table" then return nil, "Базовые настройки должны быть таблицей." end
    local result = {}
    for key, value in pairs(P.Defaults) do result[key] = value end
    result.gslpe = P.ValidateEngineSettings({})
    local function merge(source)
        for key, value in pairs(source) do
            if key == "train_overrides" then
                if type(value) ~= "table" then return "Неверные параметры типов поездов" end
                local copied, count = {}, 0
                for id, overrides in pairs(value) do
                    count = count + 1
                    if count > 32 or type(id) ~= "string" or #id>32 or not id:match("^[a-zA-Z0-9_]+$") or type(overrides) ~= "table" then return "Неизвестный тип поезда" end
                    local valid, parameterError = P.ValidateTrainParameters(overrides, P.TrainTypes[id])
                    if not valid then return parameterError end
                    copied[id] = valid
                end
                result[key]=copied
            elseif key == "gslpe" then
                local settings, err = P.ValidateEngineSettings(value, result.gslpe)
                if not settings then return err end
                result.gslpe = settings
            else
            local field = descriptors[key]
            if not field then return "Неизвестная настройка: " .. tostring(key) end
            if field.kind == "boolean" then
                if type(value) ~= "boolean" then return "Настройка «" .. field.label .. "» должна быть включена или выключена." end
            elseif not finite(value) then
                return "Настройка «" .. field.label .. "» должна быть конечным числом."
            elseif value < field.min or value > field.max then
                return "Настройка «" .. field.label .. "» должна быть от " .. tostring(field.min) .. " до " .. tostring(field.max) .. "."
            end
            result[key] = value
            end
        end
    end
    local err = base and merge(base)
    if err then return nil, err end
    err = merge(input)
    if err then return nil, err end
    if result.source_min > result.source_max then return nil, "Минимум подстанции не может быть выше максимума." end
    if result.floor_voltage > result.source_min then return nil, "Минимум под нагрузкой не может быть выше минимума подстанции." end
    if result.fluctuation_min > result.fluctuation_max then return nil, "Минимальный интервал колебаний не может быть больше максимального." end
    -- No mutable table from Defaults or the caller escapes validation.
    if not input.train_overrides and not (base and base.train_overrides) then result.train_overrides={} end
    if result.rail_feed_end % 1 ~= 0 then return nil, "Сторона ввода должна быть 0 или 1." end
    return result
end

function P.TrainParameters(id, config)
    local result={}
    for _,field in ipairs(P.TrainParameterSchema) do result[field.key]=field.default end
    for key,value in pairs(P.TrainTypes[id] or P.TrainTypes.generic) do result[key]=value end
    for key,value in pairs(((config or P.Defaults).train_overrides or {})[id] or {}) do result[key]=value end
    return result
end

function P.NewState(config, now)
    local c = config or P.Defaults
    now = finite(now) and now or 0
    local source = (c.source_min + c.source_max) * 0.5
    return {
        source=source, target=source, voltage=source, current=0, demand=0,
        draw_current=0, regen_current=0,
        heat=0, tripped_until=0, trips=0, kwh_draw=0, kwh_regen=0,
        status=c.enabled and "normal" or "disabled", time=now,
        _source=source, _next_target=now, event=nil
    }
end

-- Clears faults and begins recovery; cumulative energy and trip counters survive.
function P.ResetState(state, config, now)
    local c = config or P.Defaults
    state.event = nil
    state.heat = 0
    state.tripped_until = 0
    state.voltage = 0
    state.current = 0
    state.demand = 0
    state.draw_current, state.regen_current = 0, 0
    state.status = c.enabled and "recovering" or "disabled"
    state.time = finite(now) and now or state.time or 0
    state._next_target = state.time
    state._source = clamp(state._source or (c.source_min + c.source_max) * 0.5, c.source_min, c.source_max)
    state.source = state._source
    state.target = state._source
    return state
end

local function heatAfter(heat, ratio, dt, tripDelay, cooling)
    local excess = ratio * ratio - 1
    local rate = excess > 0 and excess or excess / cooling
    return clamp(heat + rate * dt / tripDelay, 0, 1)
end

function P.WillTripSection(state, config, current, dt, now)
    if not config.enabled or not config.protection or state.tripped_until > now then return false end
    local heat = state.heat
    local engine = config.gslpe or P.EngineDefaults
    if state.tripped_until > 0 then
        heat = clamp(heat - dt / (config.trip_delay * engine.cooling_open), 0, .5)
    end
    return heatAfter(heat, math.abs(current) / config.current_limit, dt, config.trip_delay, engine.cooling_live) >= 1
end

-- dt: simulation seconds, clamped to [0,1] to bound a server-hitch step.
-- now: monotonic seconds, used for event deadlines and automatic reclosing.
-- current: signed demand in amperes; negative values mean regeneration.
-- randomFn: optional deterministic callback returning a number in [0,1].
-- Returns the state and optionally "trip" or "reclose" on that transition.
function P.Step(state, config, dt, now, current, randomFn, supply)
    local c = config or P.Defaults
    dt = finite(dt) and clamp(dt, 0, 1) or 0
    local previousTime = finite(state.time) and state.time or 0
    now = finite(now) and math.max(previousTime, now) or previousTime + dt
    state.time = now
    local draw, regen
    if type(current)=="table" then
        draw=finite(current.draw) and clamp(current.draw,0,10000000) or 0
        regen=finite(current.regen) and clamp(current.regen,0,10000000) or 0
        current=draw-regen
    else
        current = finite(current) and clamp(current, -10000000, 10000000) or 0
        draw,regen=math.max(0,current),math.max(0,-current)
    end
    state.draw_current, state.regen_current = 0, 0
    state.demand = current
    state._source = clamp(state._source, c.source_min, c.source_max)
    state.target = clamp(state.target, c.source_min, c.source_max)
    if now >= state._next_target then
        local function randomUnit()
            local n = (randomFn or math.random)()
            return finite(n) and clamp(n, 0, 1) or 0.5
        end
        state.target = c.source_min + (c.source_max - c.source_min) * randomUnit()
        state._next_target = now + c.fluctuation_min + (c.fluctuation_max - c.fluctuation_min) * randomUnit()
    end
    state._source = approach(state._source, state.target, c.slew_rate * dt)
    local ripple = c.ripple * (math.sin(now * 2.3) * 0.7 + math.sin(now * 5.1) * 0.3)
    state.source = clamp(state._source + ripple, c.source_min, c.source_max)

    if supply and supply.voltage then state.source = math.min(supply.voltage, c.source_max) end

    if not c.enabled then
        state.voltage, state.current, state.heat, state.tripped_until = state.source, 0, 0, 0
        state.event, state.status = nil, "disabled"
        return state
    end

    local transition
    local engine = c.gslpe or P.EngineDefaults
    if not c.protection then
        if state.tripped_until > 0 then transition = "reclose" end
        state.tripped_until, state.heat = 0, 0
    elseif state.tripped_until > 0 then
        state.heat = math.max(0, state.heat - dt / (c.trip_delay * engine.cooling_open))
        if now < state.tripped_until then
            state.voltage, state.current, state.status = 0, 0, "tripped"
            return state
        end
        state.tripped_until = 0
        state.heat = math.min(state.heat, 0.5)
        transition = "reclose"
    end

    local event = state.event
    if event and (not finite(event.untilTime) or event.untilTime <= now
        or (event.kind ~= "dip" and event.kind ~= "blackout")) then
        state.event, event = nil, nil
    end
    if event and event.kind == "blackout" then
        state.voltage, state.current, state.status = 0, 0, "blackout"
        state.heat = math.max(0, state.heat - dt / (c.trip_delay * engine.cooling_open))
        return state, transition
    end

    -- Efficiency is applied once, to incoming regenerative current. Both
    -- voltage rise and recovered energy use the resulting accepted current.
    local acceptedRegen = supply and supply.regen or regen * c.regen_efficiency
    local acceptedCurrent = draw - acceptedRegen
    local ratio = math.abs(acceptedCurrent) / c.current_limit
    if c.protection then
        state.heat = heatAfter(state.heat, ratio, dt, c.trip_delay, engine.cooling_live)
        if state.heat >= 1 then
            state.tripped_until = now + c.reclose_delay
            state.trips = state.trips + 1
            state.voltage, state.current, state.status = 0, 0, "tripped"
            return state, "trip"
        end
    end

    local floor = supply and supply.voltage and math.min(c.floor_voltage, state.source) or c.floor_voltage
    local targetVoltage = clamp(state.source - acceptedCurrent * c.resistance, floor, c.source_max)
    if event and event.kind == "dip" then
        local depth = finite(event.depth) and clamp(event.depth, 0, 1000) or 0
        targetVoltage = math.max(0, targetVoltage - depth)
    end
    -- A sag responds immediately to demand; recovery is rate-limited.
    state.voltage = math.max(0, math.min(targetVoltage, state.voltage + c.recovery_rate * dt))
    state.current = state.voltage > 0 and acceptedCurrent or 0
    if event then
        state.status = "dip"
    elseif ratio > 1 and c.protection then
        state.status = "overload"
    elseif state.voltage + 0.01 < targetVoltage then
        state.status = "recovering"
    else
        state.status = "normal"
    end

    state.draw_current = state.voltage>0 and draw or 0
    state.regen_current = state.voltage>0 and acceptedRegen or 0
    if not supply or not supply.distributed then
        local factor = state.voltage * dt / 3600000
        state.kwh_draw = state.kwh_draw + factor * state.draw_current
        state.kwh_regen = state.kwh_regen + factor * state.regen_current
    end
    return state, transition
end

-- Return an id -> current map, sharing a wagon's demand over UNIQUE feeds.
-- The final share receives floating-point remainder, preserving the total.
function P.SplitCurrent(total, ids)
    local result, ordered = {}, {}
    if not finite(total) or type(ids) ~= "table" then return result end
    for _, id in ipairs(ids) do
        if (type(id) == "string" and id ~= "") or finite(id) then
            if result[id] == nil then
                result[id] = 0
                ordered[#ordered + 1] = id
            end
        end
    end
    local count = #ordered
    if count == 0 then return result end
    local share, assigned = total / count, 0
    for index, id in ipairs(ordered) do
        local value = index == count and total - assigned or share
        result[id] = value
        assigned = assigned + value
    end
    return result
end

return P
