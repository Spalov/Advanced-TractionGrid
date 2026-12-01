-- Shared, Lua 5.1 compatible zone geometry and validation.
local P=PanMetroPower
P.ZoneLimit=32
P.ZoneSettings={"source_min","source_max","floor_voltage","resistance","current_limit","rail_ohm_km","rail_feed_end"}
local axes={"x","y","z"}
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function keys(value,allowed)
    if type(value)~="table" then return false end
    for key in pairs(value) do if not allowed[key] then return false end end
    return true
end
local function point(value)
    if not keys(value,{x=true,y=true,z=true}) then return end
    local copy={}
    for _,axis in ipairs(axes) do
        if not finite(value[axis]) or math.abs(value[axis])>32768 then return end
        copy[axis]=value[axis]
    end
    return copy
end
P.ZonePoint=point
function P.ValidatePowerZoneName(name)
    if type(name)~="string" or #name<1 or #name>96 or name:find("[%z\1-\31\127]") or not name:find("%S") then
        return nil,"Название: 1–96 байт, без управляющих символов."
    end
    return name
end
function P.ZoneContains(zone,pos)
    if not pos then return false end
    for _,axis in ipairs(axes) do
        local n=pos[axis]
        if not finite(n) or n<zone.min[axis] or n>zone.max[axis] then return false end
    end
    return true
end
local function boxesOverlap(loA, hiA, loB, hiB)
    for _, axis in ipairs(axes) do
        if hiA[axis]<=loB[axis] or hiB[axis]<=loA[axis] then return false end
    end
    return true
end

function P.ZonesOverlap(a,b)
    if a.track and b.track then
        for i=1,P.TrackPartCount(a) do
            for j=1,P.TrackPartCount(b) do
                if P.TrackIntervalsOverlap(P.TrackPart(a,i),P.TrackPart(b,j)) then return true end
            end
        end
        return false
    end
    if a.track or b.track then
        local track, box = a, b
        if b.track then track, box = b, a end
        for i=1,P.TrackPartCount(track) do
            local part=P.TrackPart(track,i)
            if boxesOverlap(part.min or track.min,part.max or track.max,box.min,box.max) then return true end
        end
        return false
    end
    return boxesOverlap(a.min,a.max,b.min,b.max)
end

local function samePoint(a,b)
    if a==nil or b==nil then return a==b end
    return a.x==b.x and a.y==b.y and a.z==b.z
end

function P.SamePowerZoneGeometry(a,b)
    if not samePoint(a.min,b.min) or not samePoint(a.max,b.max) then return false end
    local count=P.TrackPartCount(a)
    if count~=P.TrackPartCount(b) then return false end
    for i=1,count do
        local first,second=P.TrackPart(a,i),P.TrackPart(b,i)
        for _,key in ipairs({"path","from","to","path_hash","start_signal","end_signal"}) do
            if first[key]~=second[key] then return false end
        end
        if not samePoint(first.min,second.min) or not samePoint(first.max,second.max) then return false end
    end
    return true
end
function P.ZoneBox(first,second,height)
    local a,b=point(first),point(second)
    if not a or not b or not finite(height) or height<64 or height>2048 then
        return nil,"Некорректные координаты или высота зоны (64–2048)."
    end
    local lo,hi={},{}
    for _,axis in ipairs(axes) do lo[axis],hi[axis]=math.min(a[axis],b[axis]),math.max(a[axis],b[axis]) end
    -- Two ground clicks select a footprint; the preview shows the same volume.
    if hi.z-lo.z<32 then hi.z=math.min(32768,lo.z+height);lo.z=math.max(-32768,lo.z-32) end
    for _,axis in ipairs(axes) do
        if hi[axis]-lo[axis]<16 then return nil,"Углы слишком близко: размер по каждой оси должен быть не меньше 16." end
    end
    return {min=lo,max=hi}
end
function P.ValidatePowerZone(input)
    if not keys(input,{id=true,name=true,min=true,max=true,powered=true,settings=true,track=true,extra_tracks=true}) then return nil,"Неизвестные поля зоны." end
    local id=input.id
    if not finite(id) or id<1 or id>2147483646 or id%1~=0 then return nil,"Некорректный номер зоны." end
    local name,nameError=P.ValidatePowerZoneName(input.name)
    if not name then return nil,nameError end
    local lo,hi=point(input.min),point(input.max)
    if not lo or not hi then return nil,"Координаты зоны выходят за пределы карты." end
    for _,axis in ipairs(axes) do if hi[axis]-lo[axis]<16 then return nil,"Некорректный объём зоны." end end
    if type(input.powered)~="boolean" then return nil,"Не задано состояние питания зоны." end
    local settings=input.settings or {}
    local allowed={}
    for _,key in ipairs(P.ZoneSettings) do allowed[key]=true end
    if not keys(settings,allowed) then return nil,"Неизвестные настройки зоны." end
    local config,err=P.ValidateConfig(settings,P.Profiles.arcade)
    if not config then return nil,err end
    local own={}
    for _,key in ipairs(P.ZoneSettings) do
        if key~="rail_ohm_km" and key~="rail_feed_end" then own[key]=config[key] end
    end
    local track
    if input.track~=nil then
        local err
        if not P.ValidateTrackZone then return nil,"Путевые участки не поддерживаются этой версией." end
        track,err=P.ValidateTrackZone(input.track)
        if not track then return nil,err end
        if config.rail_ohm_km>0 then own.rail_ohm_km=config.rail_ohm_km end
        if config.rail_feed_end==1 then own.rail_feed_end=1 end
    end
    local extra
    if input.extra_tracks~=nil then
        if not track or not track.min or type(input.extra_tracks)~="table" then return nil,"Некорректный список путевых отрезков." end
        local count=0
        for key in pairs(input.extra_tracks) do
            if not finite(key) or key%1~=0 or key<1 or key>=P.TrackPartLimit then return nil,"Слишком много путевых отрезков." end
            count=count+1
        end
        if count==0 then return nil,"Не заданы дополнительные отрезки." end
        extra={}
        for i=1,count do
            local part,err=P.ValidateTrackZone(input.extra_tracks[i])
            if not part or not part.min then return nil,err or "У отрезка отсутствуют границы." end
            if P.TrackIntervalsOverlap(part,track) then return nil,"Отрезки одной зоны пересекаются." end
            for _, previous in ipairs(extra) do
                if P.TrackIntervalsOverlap(part,previous) then return nil,"Отрезки одной зоны пересекаются." end
            end
            extra[i]=part
        end
    end
    local zone={id=id,name=name,min=lo,max=hi,powered=input.powered,settings=own,track=track,extra_tracks=extra}
    if track and track.min then
        zone.min,zone.max={},{}
        for _,axis in ipairs(axes) do
            local low,high=track.min[axis],track.max[axis]
            for _,part in ipairs(extra or {}) do low=math.min(low,part.min[axis]);high=math.max(high,part.max[axis]) end
            zone.min[axis],zone.max[axis]=low,high
        end
    end
    return zone
end
function P.ValidatePowerZones(input)
    if type(input)~="table" then return nil,"Ожидался список зон." end
    local count=0
    for key in pairs(input) do
        if not finite(key) or key%1~=0 or key<1 or key>P.ZoneLimit then return nil,"Некорректный список зон." end
        count=count+1
    end
    local result,ids,names={},{},{}
    local partCount=0
    for i=1,count do
        local zone,err=P.ValidatePowerZone(input[i])
        if not zone then return nil,err end
        if zone.track then
            partCount=partCount+P.TrackPartCount(zone)
            if partCount>P.TrackTotalLimit then return nil,"На карте слишком много путевых отрезков." end
        end
        if ids[zone.id] or names[zone.name] then return nil,"Номер и название зоны должны быть уникальными." end
        for _,previous in ipairs(result) do
            if P.ZonesOverlap(zone,previous) then return nil,"Зоны «"..zone.name.."» и «"..previous.name.."» пересекаются." end
        end
        ids[zone.id],names[zone.name]=true,true
        result[#result+1]=zone
    end
    table.sort(result,function(a,b) return a.id<b.id end)
    return result
end
