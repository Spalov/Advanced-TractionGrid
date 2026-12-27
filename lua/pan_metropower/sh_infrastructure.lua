local P = PanMetroPower
local I = P.Infrastructure or {}
P.Infrastructure = I

I.Class = "atg_power_cabinet"
I.Assets = "models/atgis/"
I.Models = {
    feed = {model = "feed_cabinet", name = "Шкаф ввода", depth = 23, width = 38, height = 68,
        plate = {14.06, -1.5, 23}, lamp = {14.7, 0, 62}},
    switch = {model = "switch_cabinet", name = "Шкаф коммутации", depth = 28, width = 50, height = 76,
        plate = {16.56, 12.5, 35}, lamp = {17.2, 12.5, 68}}
}
I.AssetNames = {"feed_cabinet", "switch_cabinet", "splice", "insulator", "cable_set"}
I.Nominal = 825
I.UseRange = 152
I.CableRange = 275
I.CableSteps = 12
I.TerminalHeight = 3.2
I.DecorationScale = .8
I.DecorationLimit = 12
I.CableLabels = {
    rail = "Кабели подключены к контактному рельсу.",
    support = "Кабели выведены на изоляторы у ввода.",
    manual = "Кабели подключены к выбранной клемме."
}
I.NightNames = {
    indicator = "Отказ индикации", contact = "Плохой контакт", heat = "Перегрев фидера",
    breaker = "Отказ выключателя", cable = "Обрыв кабеля", last = "Последний рейс"
}
I.MaxSites = P.TrackTotalLimit + P.ZoneLimit + 25
I.MaxData = 64000
I.StatusNames = {
    unavailable = "Данные сети недоступны", normal = "В работе", overload = "Перегрузка",
    dip = "Просадка", recovering = "Восстановление питания", tripped = "Сработала защита",
    disabled = "Отключено", blackout = "Обесточено", source_trip = "Сработала защита источника"
}
I.Lamps = {normal = 1, overload = 2, dip = 2, recovering = 2, tripped = 3, source_trip = 3}

function I.Number(n, min, max)
    return type(n) == "number" and n == n and n >= min and n <= max
end

function I.Integer(n, min, max)
    return I.Number(n, min, max) and n % 1 == 0
end

function I.ValidID(id)
    return type(id) == "string" and #id <= 80 and not id:find("[%z\1-\31\127]")
        and (id == "global" or id:match("^zone:%d+:[0-4]$") or id:match("^f:%a+:.+$"))
end

function I.Tag(number)
    return string.format("КШ-%03d", number)
end

function I.Bounds(model)
    return Vector(-model.depth / 2 - 7, -model.width / 2 - 2.6, 0),
        Vector(model.depth / 2 + 4.3, model.width / 2 + 2.6, model.height + 1)
end

function I.CableCurve(pos, ang, model, terminal, lane)
    local start = LocalToWorld(Vector(model.depth / 2 - 3.8, lane * 4, 3.9), angle_zero, pos, ang)
    local approach = pos - terminal
    approach.z = 0
    local distance = approach:Length()
    approach:Normalize()
    local lateral = Vector(-approach.y, approach.x, 0)
    if lateral:Dot(ang:Right()) > 0 then lateral = -lateral end
    local finish = terminal + lateral * (lane * 3.2)
    local exit = start + ang:Forward() * math.min(27, distance * .38) - Vector(0, 0, 1.2)
    local entry = finish + approach * math.min(22, distance * .3)
    -- Ease down at the gland and approach the shoe parallel to the floor.
    entry.z = start.z + (finish.z - start.z) * .75
    return {start, exit, entry, finish}
end

function I.CurvePoint(curve, t)
    local u = 1 - t
    return curve[1] * (u ^ 3) + curve[2] * (3 * u * u * t)
        + curve[3] * (3 * u * t * t) + curve[4] * (t ^ 3)
end
