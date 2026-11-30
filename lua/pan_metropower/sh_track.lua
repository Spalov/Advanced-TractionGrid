-- Each track interval uses metres along one Metrostroi path.
local P=PanMetroPower
P.TrackPartLimit = 4
P.TrackTotalLimit = 64
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function signal(s)
    return type(s)=="string" and #s>0 and #s<=96 and s:find("%S") and not s:find("[%z\1-\31\127]")
end
P.ValidTrackSignalName=signal
local upper={['А']='а',['Б']='б',['В']='в',['Г']='г',['Д']='д',['Е']='е',['Ё']='ё',['Ж']='ж',['З']='з',
    ['И']='и',['Й']='й',['К']='к',['Л']='л',['М']='м',['Н']='н',['О']='о',['П']='п',['Р']='р',['С']='с',
    ['Т']='т',['У']='у',['Ф']='ф',['Х']='х',['Ц']='ц',['Ч']='ч',['Ш']='ш',['Щ']='щ',['Ъ']='ъ',['Ы']='ы',
    ['Ь']='ь',['Э']='э',['Ю']='ю',['Я']='я',['І']='і',['Ї']='ї',['Є']='є',['Ґ']='ґ'}
function P.PowerSignalSearch(value)
    local latin=value:gsub("[A-Z]",function(char)return string.char(char:byte()+32)end)
    return latin:gsub("[\192-\244][\128-\191]*",upper)
end
function P.ValidateTrackZone(t)
    if type(t)~="table" then return nil,"Не задан путь участка." end
    local allowed={path=true,from=true,to=true,path_hash=true,start_signal=true,end_signal=true,min=true,max=true}
    for key in pairs(t) do if not allowed[key] then return nil,"Неизвестные поля путевого участка." end end
    if not finite(t.path) or t.path%1~=0 or t.path<1 or t.path>65535 then return nil,"Некорректный номер пути." end
    if not finite(t.from) or not finite(t.to) or t.from<0 or t.to>1000000 or t.to-t.from<1 then
        return nil,"Длина путевого участка: от 1 метра, координаты до 1000 км."
    end
    if type(t.path_hash)~="string" or #t.path_hash~=64 or not t.path_hash:match("^[a-f0-9]+$") then return nil,"Нет отпечатка пути." end
    if not signal(t.start_signal) or not signal(t.end_signal) or (t.start_signal==t.end_signal and not t.min) then return nil,"Выберите два разных светофора." end
    local lo, hi
    if t.min ~= nil or t.max ~= nil then
        lo, hi = P.ZonePoint(t.min), P.ZonePoint(t.max)
        if not lo or not hi then return nil,"Некорректные границы отрезка." end
        for _, axis in ipairs({"x","y","z"}) do
            if hi[axis]-lo[axis]<16 then return nil,"Некорректный объём отрезка." end
        end
    end
    return {path=t.path,from=t.from,to=t.to,path_hash=t.path_hash,start_signal=t.start_signal,end_signal=t.end_signal,min=lo,max=hi}
end
function P.TrackPartCount(zone)
    return zone.track and (1 + (zone.extra_tracks and #zone.extra_tracks or 0)) or 0
end

function P.TrackPart(zone, index)
    if index == 1 then return zone.track end
    return zone.extra_tracks and zone.extra_tracks[index-1]
end

function P.TrackIntervalsOverlap(a, b)
    return a.path == b.path and a.from < b.to and b.from < a.to
end

function P.TrackZoneNeedsAPI(zones)
    local api = 1
    for _, zone in ipairs(zones or {}) do
        if zone.settings and (zone.settings.rail_ohm_km or zone.settings.rail_feed_end) then return 4 end
        if zone.extra_tracks or (zone.track and zone.track.min) then api = math.max(api,3)
        elseif zone.track then api = math.max(api,2) end
    end
    return api
end
