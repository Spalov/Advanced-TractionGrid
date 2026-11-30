if not SERVER then return end
local P=PanMetroPower
local path="pan_metropower/zones_"..P.Map..".json"
local MAX_RAW=65536
local function integer(n) return type(n)=="number" and n==n and n%1==0 and n>=1 and n<=2147483647 end
local function decode(raw)
    if type(raw)~="string" or #raw>MAX_RAW then return end
    local ok,data=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(data)~="table" or (data.format~=1 and data.format~=2 and data.format~=3 and data.format~=4 and data.format~=5) or data.map~=P.Map or not integer(data.revision) or not integer(data.next_id) then return end
    local origin
    if data.origin~=nil then
        if data.format<2 or not P.ValidateLayoutOrigin then return end
        origin=P.ValidateLayoutOrigin(data.origin);if not origin then return end
    end
    local zones=P.ValidatePowerZones(data.zones)
    if not zones then return end
    local api=P.TrackZoneNeedsAPI(zones)
    if (data.format<4 and api>2) or (data.format<5 and api>3) then return end
    for _,zone in ipairs(zones) do if zone.id>=data.next_id then return end end
    return {format=data.format,map=P.Map,revision=data.revision,next_id=data.next_id,zones=zones,origin=origin}
end
local function persist(data,backup)
    local raw=util.TableToJSON(data)
    if not raw or #raw>MAX_RAW then return false,"Слишком большой файл зон." end
    file.Write(path..".tmp.json",raw)
    if file.Read(path..".tmp.json","DATA")~=raw then return false,"Не удалось записать временный файл зон." end
    if backup then
        file.Write(path..".backup.json",backup)
        if file.Read(path..".backup.json","DATA")~=backup then return false,"Резервная копия зон не записана; изменения отменены." end
    end
    local old=file.Read(path,"DATA")
    file.Write(path,raw)
    if file.Read(path,"DATA")~=raw then
        if old then file.Write(path,old) else file.Delete(path) end
        if file.Read(path,"DATA")~=old then P.ZoneReadOnly=true end
        return false,"Не удалось сохранить зоны."
    end
    file.Delete(path..".tmp.json")
    return true
end
local raw=file.Read(path,"DATA")
local backupRaw=file.Read(path..".backup.json","DATA")
P.LayoutHadLocalFile=raw~=nil or backupRaw~=nil
local saved=decode(raw)
P.ZoneReadOnly=false
if not saved then
    saved=decode(backupRaw)
    local archived=true
    if raw then
        local archivePath=path..".invalid.txt"
        file.Write(archivePath,raw)
        archived=file.Read(archivePath,"DATA")==raw
    end
    if saved then
        local ok=archived and persist(saved,nil)
        P.ZoneReadOnly=not ok
        if archived then
            P.Log("Зоны питания восстановлены из резервной копии"..(ok and "" or "; запись заблокирована"))
        else
            P.Log("Зоны загружены из резервной копии. Не удалось сохранить повреждённый файл отдельно, исходный файл сохранён, запись заблокирована.")
        end
    elseif raw or backupRaw then
        -- Keep the original file and block edits, rather than overwrite it with
        -- an empty layout after an unsupported format or damaged backup.
        P.ZoneReadOnly=true
        P.Log("Не удалось загрузить зоны: файл сохранён, редактирование заблокировано. Проверьте "..path)
    end
end
saved=saved or {revision=1,next_id=1,zones={}}
P.PowerZones,P.ZoneRevision,P.NextZoneID=saved.zones,saved.revision,saved.next_id
P.ZoneLayoutOrigin=saved.origin
P.ZoneConfigPath=path
local ordered=P.PowerZones
local configs={}
-- Spatial buckets have a hard bound. Large zones fall back to a short list.
local buckets,wide={},{}
local hasTrackZones=false
local entityZones=setmetatable({},{__mode="k"})
local SIZE=2048
local function cell(x,y,z) return x..":"..y..":"..z end
local function rebuild()
    ordered=P.PowerZones;configs={};buckets={};wide={};entityZones=setmetatable({},{__mode="k"})
    hasTrackZones=false
    local total=0
    local function index(zone,lo,hi)
        local ax,ay,az=math.floor(lo.x/SIZE),math.floor(lo.y/SIZE),math.floor(lo.z/SIZE)
        local bx,by,bz=math.floor(hi.x/SIZE),math.floor(hi.y/SIZE),math.floor(hi.z/SIZE)
        local size=(bx-ax+1)*(by-ay+1)*(bz-az+1)
        if total+size>4096 then
            if wide[#wide]~=zone then wide[#wide+1]=zone end
            return
        end
        total=total+size
        for x=ax,bx do for y=ay,by do for z=az,bz do
            local key=cell(x,y,z)
            local bucket=buckets[key]
            if not bucket then bucket={};buckets[key]=bucket end
            if bucket[#bucket]~=zone then bucket[#bucket+1]=zone end
        end end end
    end
    for _,zone in ipairs(ordered) do
        if zone.track then
            hasTrackZones=true
            for i=1,P.TrackPartCount(zone) do
                local track=P.TrackPart(zone,i)
                index(zone,track.min or zone.min,track.max or zone.max)
            end
        else index(zone,zone.min,zone.max) end
    end
end
rebuild()
function P.PowerZoneAt(pos)
    if #ordered==0 or not pos then return end
    if type(pos)~="table" and type(pos)~="Vector" and not (isvector and isvector(pos)) then return end
    local x,y,z=pos.x,pos.y,pos.z
    if type(x)~="number" or type(y)~="number" or type(z)~="number" or x~=x or y~=y or z~=z
        or math.abs(x)>32768 or math.abs(y)>32768 or math.abs(z)>32768 then return end
    local found,tracks=nil,{}
    local bucket=buckets[cell(math.floor(x/SIZE),math.floor(y/SIZE),math.floor(z/SIZE))]
    for pass=1,2 do
        local list
        if pass==1 then list=bucket else list=wide end
        for i=1,list and #list or 0 do
            local zone=list[i]
            if P.ZoneContains(zone,pos) then
                if zone.track then tracks[#tracks+1]=zone
                elseif not found or zone.id<found.id then found=zone end
            end
        end
    end
    if #tracks>0 and P.PowerTrackZoneAt then
        local track,branch,x=P.PowerTrackZoneAt(pos,tracks)
        if track and (not found or track.id<found.id) then return track,branch,x end
    end
    return found
end
function P.PowerZoneForEntity(ent)
    if #ordered==0 or not IsValid(ent) or type(ent.GetPos)~="function" then return end
    local pos=ent:GetPos()
    if not pos or type(pos)~="table" and type(pos)~="Vector" and not (isvector and isvector(pos)) then return end
    if type(pos.x)~="number" or type(pos.y)~="number" or type(pos.z)~="number"
        or pos.x~=pos.x or pos.y~=pos.y or pos.z~=pos.z then return end
    if hasTrackZones and P.PowerTrackIndexStatus then P.PowerTrackIndexStatus() end
    local record=entityZones[ent]
    local sameGeometry=record and record.geometry==P.PowerTrackGeometryRevision
    if sameGeometry and record.x==pos.x and record.y==pos.y and record.z==pos.z and record.expires>CurTime()
        and (not record.zone or not record.zone.track or P.TrackZoneUsable and P.TrackZoneUsable(record.zone))
        and record.geometry==P.PowerTrackGeometryRevision then return record.zone,record.branch,record.trackX end
    local zone=sameGeometry and record.zone
    local branch,x
    -- Reuse the owner while moving inside its strict interior. Faces use the
    -- common deterministic lookup, including touching neighbouring zones.
    if not (zone and not zone.track and pos.x>zone.min.x and pos.x<zone.max.x and pos.y>zone.min.y and pos.y<zone.max.y
        and pos.z>zone.min.z and pos.z<zone.max.z) then zone,branch,x=P.PowerZoneAt(pos) end
    record=record or {};record.x,record.y,record.z,record.zone=pos.x,pos.y,pos.z,zone;record.expires=CurTime()+1
    record.geometry,record.branch,record.trackX=P.PowerTrackGeometryRevision,branch,x
    entityZones[ent]=record
    return zone,branch,x
end
function P.EnsureZoneSection(zone)
    local id="zone:"..zone.id
    local state=P.Sections[id]
    local record=configs[zone.id]
    if not record or record.base~=P.Config or record.zone~=zone then
        local config=P.ValidateConfig(zone.settings,P.Config)
        if not config then config=P.ValidateConfig(zone.settings,P.Defaults) end
        config.rail_ohm_km=zone.settings.rail_ohm_km or 0
        config.rail_feed_end=zone.settings.rail_feed_end or 0
        record={base=P.Config,zone=zone,config=assert(config)};configs[zone.id]=record
    end
    if not state then
        state=P.NewState(record.config,CurTime());state.id=id;state.zone=zone.id;state.mapOwned=true
        if P.AllEvent and P.AllEvent.untilTime>CurTime() then state.event=P.AllEvent end
        P.Sections[id]=state
    end
    state.label="Зона: "..zone.name;state.zoneOff=not zone.powered;state.zoneConfig=record.config;state.lastUsed=CurTime()
    return state
end
function P.ResolvePowerSection(ent,feeder)
    local zone,branch,x=P.PowerZoneForEntity(ent)
    if not zone then return P.EnsureSection(feeder) end
    local state=P.EnsureZoneSection(zone)
    if not branch or state.zoneConfig.rail_ohm_km==0 then return state end
    local track=P.TrackPart(zone,branch)
    return state,branch,state.zoneConfig.rail_feed_end==1 and (track.to-x) or (x-track.from)
end
function P.SyncZoneSections()
    local live={}
    for _,zone in ipairs(ordered) do live[P.EnsureZoneSection(zone).id]=true end
    for id,state in pairs(P.Sections) do
        if state.zone and not live[id] then
            if P.RetiredTotals then
                for _,key in ipairs({"kwh_draw","kwh_regen","trips"}) do P.RetiredTotals[key]=P.RetiredTotals[key]+P.Finite(state[key]) end
            end
            P.Sections[id]=nil
        end
    end
end
local subscribers=setmetatable({},{__mode="k"})
local requests=setmetatable({},{__mode="k"})
local actions=setmetatable({},{__mode="k"})
local tools=setmetatable({},{__mode="k"})
local toolRequests=setmetatable({},{__mode="k"})
for _,name in ipairs({"atg_zones_request","atg_zones_action","atg_zones_data","atg_zones_reply","atg_zone_tool","atg_zones_tool_request"}) do util.AddNetworkString(name) end
local function allowed(ply) return IsValid(ply) and P.IsOperator(ply) and (not P.DispatchCan or P.DispatchCan(ply, "configure")) end
local function reply(ply,ok,message,id)
    if not allowed(ply) then return end
    net.Start("atg_zones_reply");net.WriteString(util.TableToJSON({ok=ok,message=message,request_id=id,revision=P.ZoneRevision}));net.Send(ply)
end
function P.SendPowerZones(ply)
    if not allowed(ply) then return end
    subscribers[ply]=true
    local status={}
    for _,zone in ipairs(ordered) do
        if zone.track and P.TrackZoneUsable then
            local ok,reason=P.TrackZoneUsable(zone)
            status[tostring(zone.id)]={ok=ok and true or false,reason=not ok and (tostring(reason).." Работает фидер карты.") or nil}
        end
    end
    local raw=util.TableToJSON({map=P.Map,revision=P.ZoneRevision,zones=ordered,read_only=P.ZoneReadOnly,
        active=P.Active and true or false,reason=P.Reason,origin=P.ZoneLayoutOrigin,track_status=status})
    if not raw or #raw>60000 then reply(ply,false,"Список зон слишком велик для передачи.");return end
    net.Start("atg_zones_data");net.WriteString(raw);net.Send(ply)
end
local function broadcast()
    for ply in pairs(subscribers) do if allowed(ply) then P.SendPowerZones(ply) else subscribers[ply]=nil end end
end
local function beginMutation(ply,revision)
    if not allowed(ply) then return false,"Только для администраторов." end
    if CurTime()<(actions[ply] or 0) then return false,"Подождите перед следующим изменением зоны." end
    actions[ply]=CurTime()+0.6
    if P.ZoneReadOnly then return false,"Файл зон повреждён или не поддерживается; запись заблокирована." end
    if revision~=P.ZoneRevision then return false,"Список зон изменился. Обновите его и повторите действие." end
    if P.ZoneRevision>=2147483647 then return false,"Исчерпан счётчик изменений зон." end
    return true
end
local function writeLayout(list,nextID,origin,ply,reason)
    local valid,err=P.ValidatePowerZones(list)
    if not valid then return false,err end
    if P.CheckSupplyZoneEdit then
        local compatible, message = P.CheckSupplyZoneEdit(valid)
        if not compatible then return false, message end
    end
    if not integer(nextID) or nextID<P.NextZoneID then return false,"Некорректный счётчик зон." end
    for _,zone in ipairs(valid)do if zone.id>=nextID then return false,"Некорректный номер зоны в наборе." end end
    if origin~=nil then
        origin=P.ValidateLayoutOrigin and P.ValidateLayoutOrigin(origin)
        if not origin then return false,"Некорректный источник набора." end
    end
    local old=file.Read(path,"DATA")
    local api=P.TrackZoneNeedsAPI and P.TrackZoneNeedsAPI(valid) or 1
    local format=api+1
    local zoneJSON=util.TableToJSON(valid)
    if not zoneJSON or #zoneJSON>49000 then return false,"Разметка превышает допустимый размер. Сократите названия или число отрезков." end
    local ok,message=persist({format=format,map=P.Map,revision=P.ZoneRevision+1,next_id=nextID,zones=valid,origin=origin},decode(old) and old or nil)
    if not ok then return false,message end
    P.PowerZones,P.ZoneRevision,P.NextZoneID=valid,P.ZoneRevision+1,nextID
    P.ZoneLayoutOrigin,P.LayoutHadLocalFile=origin,true
    rebuild();P.SyncZoneSections();P.SnapshotCache=nil;P.NextStep=0
    P.Log("Зоны питания: "..reason..", ревизия "..P.ZoneRevision,ply)
    broadcast()
    return true,"Зоны сохранены."
end
function P.CommitPowerZoneLayout(ply,zones,nextID,origin,revision,reason)
    local ok,err=beginMutation(ply,revision);if not ok then return false,err end
    return writeLayout(zones,nextID,origin,ply,reason or "набор разметки")
end
function P.BootstrapPowerZoneLayout(zones,nextID,origin)
    if P.LayoutHadLocalFile or P.ZoneReadOnly or #ordered>0 or P.ZoneRevision>=2147483647 then return false,"Локальная разметка уже существует." end
    return writeLayout(zones,nextID,origin,nil,"начальный набор разметки")
end
function P.ReadZoneLayoutBackup()
    local raw=file.Read(path..".backup.json","DATA")
    return decode(raw),raw
end
local function checkTrackEdit(previous, proposed)
    if previous and P.SamePowerZoneGeometry(previous,proposed) then return true end
    if proposed.track then return P.TrackZoneUsable(proposed,true) end
    if previous and previous.track then return false,"Тип границ нельзя менять при сохранении параметров." end
    return true
end

function P.HandleZoneAction(ply,data)
    local ok,err=beginMutation(ply,type(data)=="table" and data.revision)
    if not ok then return false,err end
    local nextID=P.NextZoneID
    local list={}
    for i,zone in ipairs(ordered) do list[i]=zone end
    if data.kind=="create" then
        if #list>=P.ZoneLimit or nextID>=2147483647 then return false,"Достигнут предел зон ("..P.ZoneLimit..")." end
        if type(data.zone)~="table" then return false,"Не задана зона." end
        local input={}
        for k,v in pairs(data.zone) do input[k]=v end
        input.id=nextID
        local valid,validation=P.ValidatePowerZone(input)
        if not valid then return false,validation end
        local usable,reason=checkTrackEdit(nil,valid)
        if not usable then return false,reason end
        list[#list+1]=valid;nextID=nextID+1
    elseif data.kind=="update" or data.kind=="delete" then
        if not integer(data.id) then return false,"Не выбрана зона." end
        local index
        for i,zone in ipairs(list) do if zone.id==data.id then index=i break end end
        if not index then return false,"Зона не найдена." end
        if data.kind=="delete" then table.remove(list,index)
        else
            if type(data.zone)~="table" or data.zone.id~=data.id then return false,"Некорректная зона." end
            local valid,validation=P.ValidatePowerZone(data.zone)
            if not valid then return false,validation end
            local usable,reason=checkTrackEdit(list[index],valid)
            if not usable then return false,reason end
            list[index]=valid
        end
    else return false,"Неизвестное действие с зонами." end
    local origin=P.ZoneLayoutOrigin and table.Copy(P.ZoneLayoutOrigin)
    if origin then origin.edited=true end
    return writeLayout(list,nextID,origin,ply,data.kind)
end
net.Receive("atg_zones_request",function(length,ply)
    if not allowed(ply) or length~=0 or CurTime()<(requests[ply] or 0) then return end
    requests[ply]=CurTime()+0.5;P.SendPowerZones(ply)
end)
net.Receive("atg_zones_action",function(length,ply)
    if not allowed(ply) or length>65536 then return end
    local rawAction=net.ReadString()
    if #rawAction>8192 then return end
    local decoded,data=pcall(util.JSONToTable,rawAction,false,true)
    if not decoded or type(data)~="table" then return end
    local id=data.request_id
    if not integer(id) then id=nil end
    local ok,message=P.HandleZoneAction(ply,data);reply(ply,ok,message,id)
end)
local function toolState(ply,state)
    tools[ply]=state
    net.Start("atg_zone_tool");net.WriteString(util.TableToJSON(state or {}));net.Send(ply)
end
function P.ZoneToolReset(ply)
    if not allowed(ply) then return false end
    toolState(ply,nil);return true
end
function P.ZoneToolSelect(ply,pos)
    if not allowed(ply) then return false end
    local zone=P.PowerZoneAt(pos)
    if zone and zone.track then
        reply(ply,false,"Это путевой участок. Измените его через «Зоны питания → Границы → Выбрать светофоры».");return false
    end
    toolState(ply,zone and {edit_id=zone.id,edit_name=zone.name} or nil)
    P.SendPowerZones(ply)
    reply(ply,true,zone and ("Изменение границ: "..zone.name..". Укажите два новых угла; R — отмена.") or "Создание новой зоны: укажите два угла.")
    return true
end
function P.ZoneToolClick(ply,pos,name,height)
    if not allowed(ply) or not pos then return false end
    local first=tools[ply] or {}
    name,height=first.new_name or name,first.height or height
    local point=P.ZonePoint({x=pos.x,y=pos.y,z=pos.z})
    if not point then return false end
    if type(height)~="number" or height~=height or height<64 or height>2048 then return false end
    if not first.corner then
        first.corner,first.revision=point,P.ZoneRevision;toolState(ply,first)
        reply(ply,true,"Первый угол установлен. ЛКМ — второй угол; R — отмена.")
        return true
    end
    local box,err=P.ZoneBox(first.corner,point,height)
    if not box then reply(ply,false,err) return false end
    local zone
    if first.edit_id then
        for _,existing in ipairs(ordered) do if existing.id==first.edit_id then zone=table.Copy(existing) break end end
        if not zone then reply(ply,false,"Выбранная зона удалена.");toolState(ply,nil);return false end
    else
        zone={name=name,min=box.min,max=box.max,powered=true,settings={}}
    end
    zone.min,zone.max=box.min,box.max
    local ok,message=P.HandleZoneAction(ply,{kind=first.edit_id and "update" or "create",revision=first.revision,id=first.edit_id,zone=zone})
    reply(ply,ok,message)
    if ok or first.revision~=P.ZoneRevision then toolState(ply,nil) end
    return ok
end
net.Receive("atg_zones_tool_request",function(length,ply)
    if not allowed(ply) or length>8192 or CurTime()<(toolRequests[ply] or 0) then return end
    toolRequests[ply]=CurTime()+0.3
    local raw=net.ReadString()
    if #raw>1024 then return end
    local data=util.JSONToTable(raw,false,true)
    if type(data)~="table" then return end
    if data.kind=="cancel" then P.ZoneToolReset(ply);return end
    if P.ZoneReadOnly then reply(ply,false,"Файл зон не загружен; разметка заблокирована.");return end
    if data.revision~=P.ZoneRevision then reply(ply,false,"Список зон изменился. Обновите его и повторите выбор.");return end
    if data.kind=="new" then
        local name,err=P.ValidatePowerZoneName(data.name)
        if not name then reply(ply,false,err);return end
        if type(data.height)~="number" or data.height~=data.height or data.height<64 or data.height>2048 then
            reply(ply,false,"Высота новой зоны: 64–2048 единиц.");return
        end
        if #ordered>=P.ZoneLimit then reply(ply,false,"Достигнут предел зон ("..P.ZoneLimit..").");return end
        for _,zone in ipairs(ordered)do if zone.name==name then reply(ply,false,"Зона с таким названием уже существует.");return end end
        toolState(ply,{new_name=name,height=data.height});P.SendPowerZones(ply)
        reply(ply,true,"Новая зона «"..name.."»: укажите два противоположных угла.")
    elseif data.kind=="edit" and integer(data.id) then
        for _,zone in ipairs(ordered) do
            if zone.id==data.id then
                if zone.track then reply(ply,false,"Границы путевого участка задаются светофорами в диспетчере зон.");return end
                toolState(ply,{edit_id=zone.id,edit_name=zone.name});P.SendPowerZones(ply)
                reply(ply,true,"Изменение границ: "..zone.name..". ЛКМ — два угла, R — отмена.");return
            end
        end
        reply(ply,false,"Выбранная зона уже удалена.")
    end
end)
hook.Add("PlayerDisconnected","ATG_ZoneTool",function(ply) tools[ply],subscribers[ply],requests[ply],actions[ply],toolRequests[ply]=nil,nil,nil,nil,nil end)
