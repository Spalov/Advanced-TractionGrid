if not SERVER then return end
local P=PanMetroPower
local pathCache={}
function P.InvalidatePowerTrackPaths()
    pathCache = {}
end
local stages=setmetatable({},{__mode="k"})
local requests=setmetatable({},{__mode="k"})
local sequence=0
local function finite(n) return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function integer(n,min,max) return finite(n) and n%1==0 and n>=min and n<=max end
local function point(v)
    if type(v)~="table" and not (isvector and isvector(v)) and type(v)~="Vector" then return end
    if not finite(v.x) or not finite(v.y) or not finite(v.z) or math.abs(v.x)>32768 or math.abs(v.y)>32768 or math.abs(v.z)>32768 then return end
    return {x=v.x,y=v.y,z=v.z}
end
local function cachePath(id,record)
    if not pathCache[id] then
        local count,oldest,deadline=0,nil,math.huge
        for key,value in pairs(pathCache) do
            count=count+1
            if value.expires<deadline then oldest,deadline=key,value.expires end
        end
        if count>=64 and oldest then pathCache[oldest]=nil end
    end
    pathCache[id]=record
end
local function pathFor(id)
    local paths=Metrostroi and Metrostroi.Paths
    return type(paths)=="table" and (paths[id] or paths[tostring(id)]) or nil
end
function P.GetPowerTrackPath(id,force)
    if not integer(id,1,65535) then return nil,"Некорректный номер пути." end
    local path=pathFor(id)
    if type(path)~="table" or #path<2 or #path>8192 then return nil,"Путевая схема Metrostroi ещё не загружена или путь недоступен." end
    local cached=pathCache[id]
    if not force and cached and cached.path==path and cached.count==#path and cached.expires>CurTime() then
        if cached.error then return nil,cached.error end
        return cached
    end
    local nodes,signature={},{}
    local previous
    for i=1,#path do
        local node=path[i]
        local pos=type(node)=="table" and point(node.pos)
        if not pos or not finite(node.x) or node.x<0 or node.x>1000000 or previous and node.x<=previous then
            if P.InvalidatePowerTrackIndex then P.InvalidatePowerTrackIndex() end
            local err="Некорректная геометрия пути."
            cachePath(id,{path=path,count=#path,error=err,expires=CurTime()+1});return nil,err
        end
        nodes[i]={x=node.x,pos=pos};previous=node.x
        signature[i]=string.format("%.6f:%.6f:%.6f:%.6f",node.x,pos.x,pos.y,pos.z)
    end
    local digest=util.SHA256(table.concat(signature,";"))
    local record={path=path,count=#path,nodes=nodes,hash=digest,expires=CurTime()+5}
    if cached and (cached.hash~=digest or cached.path~=path) and P.InvalidatePowerTrackIndex then P.InvalidatePowerTrackIndex() end
    cachePath(id,record)
    return record
end
local function at(nodes,x)
    for i=1,#nodes-1 do
        local a,b=nodes[i],nodes[i+1]
        if x>=a.x and x<=b.x then
            local f=(x-a.x)/(b.x-a.x)
            return {x=a.pos.x+(b.pos.x-a.pos.x)*f,y=a.pos.y+(b.pos.y-a.pos.y)*f,z=a.pos.z+(b.pos.z-a.pos.z)*f}
        end
    end
end
P.PowerTrackPoint=at
local function geometry(record,low,high)
    local points={at(record.nodes,low)}
    if not points[1] then return end
    for _,node in ipairs(record.nodes) do if node.x>low and node.x<high then points[#points+1]=node.pos end end
    local last=at(record.nodes,high);if not last then return end
    points[#points+1]=last
    local lo,hi={x=32768,y=32768,z=32768},{x=-32768,y=-32768,z=-32768}
    for _,pos in ipairs(points) do
        for _,axis in ipairs({"x","y","z"}) do lo[axis]=math.min(lo[axis],pos[axis]);hi[axis]=math.max(hi[axis],pos[axis]) end
    end
    -- Broad phase only. Actual ownership always checks the nearest rail path.
    for _,axis in ipairs({"x","y","z"}) do
        local pad=axis=="z" and 160 or 96
        lo[axis]=math.max(-32768,lo[axis]-pad);hi[axis]=math.min(32768,hi[axis]+pad)
    end
    local preview={}
    local count=math.min(128,#points)
    for i=1,count do preview[i]=points[math.floor((i-1)*(#points-1)/(count-1))+1] end
    return {min=lo,max=hi},preview
end
local partChecks=setmetatable({}, {__mode="k"})
function P.TrackZoneUsable(zone,force)
    if not zone.track then return true end
    if not Metrostroi or type(Metrostroi.NearestNodes)~="function" and type(Metrostroi.GetPositionOnTrack)~="function" then
        return false,"На сервере недоступен поиск положения на пути Metrostroi."
    end
    local records=force and {}
    for i=1,P.TrackPartCount(zone) do
        local part=P.TrackPart(zone,i)
        local record,err=records and records[part.path]
        if not record then
            record,err=P.GetPowerTrackPath(part.path,force)
            if records then records[part.path]=record end
        end
        if not record then return false,"Отрезок "..i..": "..err end
        if part.path_hash~=record.hash then return false,"Путь отрезка "..i.." изменился. Перевыберите его границы." end
        if part.from<record.nodes[1].x or part.to>record.nodes[#record.nodes].x then return false,"Границы отрезка выходят за пределы пути." end
        if part.min and partChecks[part]~=record.hash then
            local bounds=geometry(record,part.from,part.to)
            if not bounds then return false,"Не удалось проверить границы отрезка." end
            for _,axis in ipairs({"x","y","z"}) do
                if math.abs(bounds.min[axis]-part.min[axis])>0.01 or math.abs(bounds.max[axis]-part.max[axis])>0.01 then
                    return false,"Границы отрезка не совпадают с путём. Перевыберите светофоры."
                end
            end
            partChecks[part]=record.hash
        end
    end
    if P.PowerTrackIndexStatus then
        local ok,reason=P.PowerTrackIndexStatus();if not ok then return false,reason end
    end
    return true
end

local function nearestPosition(pos)
    local segments=P.GetPowerTrackSegments and P.GetPowerTrackSegments(pos)
    if not segments then return end
    local nearest,second
    for _,segment in ipairs(segments) do
        local a=segment.a
        local dx,dy,dz=pos.x-a.x,pos.y-a.y,pos.z-a.z
        local t=(dx*segment.vx+dy*segment.vy+dz*segment.vz)/segment.length2
        local tolerance=.001/math.sqrt(segment.length2)
        if t>=-tolerance and t<=1+tolerance then
            t=math.max(0,math.min(1,t))
            local rx,ry,rz=dx-segment.vx*t,dy-segment.vy*t,dz-segment.vz*t
            local horizontal=math.sqrt(segment.vx*segment.vx+segment.vy*segment.vy)
            local lateral=horizontal>0 and math.abs(dx*segment.vy-dy*segment.vx)/horizontal or math.sqrt(rx*rx+ry*ry)
            if lateral<96 and math.abs(rz)<160 then
                local record={path=segment.path,x=segment.x+segment.span*t,distance=math.sqrt(rx*rx+ry*ry+rz*rz)}
                if not nearest then nearest=record
                elseif record.path==nearest.path then
                    if record.distance<nearest.distance then nearest=record end
                elseif record.distance<nearest.distance then second,nearest=nearest,record
                elseif not second or record.distance<second.distance then second=record end
            end
        end
    end
    return nearest,second
end
function P.PowerTrackZoneAt(pos,candidates)
    if not Metrostroi or type(Metrostroi.GetPositionOnTrack)~="function" and type(Metrostroi.NearestNodes)~="function" then return end
    -- Resolve the nearest rail before checking interval bounds. Nearby unzoned rails still compete.
    local ok,nearest,other=pcall(nearestPosition,pos)
    if not ok or type(nearest)~="table" or type(nearest.path)~="table" or not finite(nearest.x) or not finite(nearest.distance) then return end
    if other and other.path~=nearest.path and math.abs(other.distance-nearest.distance)<1 then return end
    local found, branch
    for _, zone in ipairs(candidates) do
        if not found or zone.id<found.id then
            for i=1,P.TrackPartCount(zone) do
                local track=P.TrackPart(zone,i)
                if pathFor(track.path)==nearest.path and nearest.x>=track.from and nearest.x<=track.to and P.TrackZoneUsable(zone) then
                    found,branch=zone,i
                    break
                end
            end
        end
    end
    return found,branch,nearest.x
end

local function signalIndex()
    local all, byName = {}, {}
    if not Metrostroi or type(Metrostroi.Paths)~="table" then return all, byName end
    for _, ent in ipairs(ents.FindByClass("gmod_track_signal")) do
        local name=ent.Name
        if IsValid(ent) and P.ValidTrackSignalName(name) then
            local pos=Metrostroi.SignalEntityPositions and Metrostroi.SignalEntityPositions[ent] or ent.TrackPosition
            if type(pos)=="table" and type(pos.path)=="table" and finite(pos.x) and pos.x>=0 and pos.x<=1000000 then
                local id=tonumber(pos.path.id)
                if integer(id,1,65535) and pathFor(id)==pos.path then
                    local record={name=name,path=id,x=pos.x}
                    all[#all+1]=record
                    byName[name]=byName[name] or {}
                    byName[name][#byName[name]+1]=record
                end
            end
        end
    end
    return all,byName
end

local function pickSignal(byName,name,path,x)
    if not P.ValidTrackSignalName(name) or path~=nil and not integer(path,1,65535)
        or x~=nil and (not finite(x) or x<0 or x>1000000) then return end
    local found
    for _,record in ipairs(byName[name] or {}) do
        if (not path or record.path==path) and (not x or math.abs(record.x-x)<=0.01) then
            if found then return end
            found=record
        end
    end
    return found
end

local function existing(id)
    for _,zone in ipairs(P.PowerZones or {}) do if zone.id==id then return zone end end
end

function P.BuildSignalPowerZone(data)
    if type(data)~="table" then return nil,"Укажите границы участка." end
    local requested=data.parts or {{start_signal=data.start_signal,end_signal=data.end_signal,path=data.path}}
    if type(requested)~="table" then return nil,"Некорректный список отрезков." end
    local count=0
    for index in pairs(requested) do
        if not integer(index,1,P.TrackPartLimit) then return nil,"Слишком много отрезков." end
        count=count+1
    end
    if count==0 then return nil,"Добавьте хотя бы один отрезок." end
    local old=existing(data.id)
    if data.id~=nil and (not old or not old.track) then return nil,"Выбранный путевой участок уже удалён или изменён." end
    local zone=old and table.Copy(old) or {id=P.NextZoneID,name=data.name,powered=true,settings={}}
    if not old then
        for _,key in ipairs(P.ZoneSettings) do zone.settings[key]=P.Config[key] end
        zone.settings.rail_ohm_km=(P.Config.gslpe or P.EngineDefaults).track_resistance
    end
    local _, byName=signalIndex()
    local parts, previews, records={}, {}, {}
    for i=1,count do
        local spec=requested[i]
        if type(spec)~="table" then return nil,"Укажите границы отрезка "..i.."." end
        local first=pickSignal(byName,spec.start_signal,spec.path,spec.start_x)
        local last=pickSignal(byName,spec.end_signal,spec.path,spec.end_x)
        if not first or not last then return nil,"Отрезок "..i..": выберите светофоры из списка с указанием пути и координаты." end
        if first.path~=last.path then return nil,"Границы каждого отрезка должны находиться на одном пути." end
        local record,err=records[first.path]
        if not record then record,err=P.GetPowerTrackPath(first.path,true);records[first.path]=record end
        if not record then return nil,err end
        local low,high=math.min(first.x,last.x),math.max(first.x,last.x)
        if high-low<1 then return nil,"Расстояние между границами должно быть не меньше метра." end
        local bounds,preview=geometry(record,low,high)
        if not bounds then return nil,"Светофоры находятся за пределами пути." end
        parts[i]={path=first.path,from=low,to=high,path_hash=record.hash,
            start_signal=first.name,end_signal=last.name}
        if count>1 or first.name==last.name then
            parts[i].min,parts[i].max=bounds.min,bounds.max
            if first.x>last.x then parts[i].start_signal,parts[i].end_signal=last.name,first.name end
        end
        previews[i]=preview
        if i==1 then zone.min,zone.max=bounds.min,bounds.max end
    end
    zone.track=parts[1]
    table.remove(parts,1)
    zone.extra_tracks=#parts>0 and parts or nil
    local valid,err=P.ValidatePowerZone(zone)
    if not valid then return nil,err end
    local usable,reason=P.TrackZoneUsable(valid)
    if not usable then return nil,reason end
    local complete={valid}
    for _, other in ipairs(P.PowerZones or {}) do
        if other.id~=valid.id then complete[#complete+1]=other end
    end
    local all, validation=P.ValidatePowerZones(complete)
    if not all then return nil,validation end
    return valid,previews
end
local function allowed(ply) return IsValid(ply) and P.IsOperator(ply) and (not P.DispatchCan or P.DispatchCan(ply, "configure")) end
local function reply(ply,request,value)
    value.request_id=request.request_id;value.kind=request.kind
    local raw=util.TableToJSON(value)
    if not raw or #raw>48000 then return end
    net.Start("atg_track_reply");net.WriteString(raw);net.Send(ply)
end
function P.HandlePowerTrackRequest(ply,data)
    if not allowed(ply) then return end
    if type(data)~="table" or not integer(data.request_id,1,2147483646) then return end
    if data.kind=="list" then
        if type(data.query)~="string" or #data.query>96 then return end
        local query=P.PowerSignalSearch(data.query)
        local all={}
        local signals=signalIndex()
        for _,record in ipairs(signals) do
            if (not data.path or data.path==record.path) and (query=="" or P.PowerSignalSearch(record.name):find(query,1,true)) then all[#all+1]=record end
        end
        table.sort(all,function(a,b)
            if a.name~=b.name then return a.name<b.name end
            if a.path~=b.path then return a.path<b.path end
            return a.x<b.x
        end)
        local items={};for i=1,math.min(#all,160) do items[i]=all[i] end
        reply(ply,data,{ok=true,items=items,total=#all,limited=#all>160});return
    end
    if data.kind=="cancel" then stages[ply]=nil;return end
    if P.ZoneReadOnly or data.revision~=P.ZoneRevision then reply(ply,data,{ok=false,message="Список зон изменился или запись заблокирована. Обновите редактор."});return end
    if data.kind=="preview" then
        stages[ply]=nil
        if data.id==nil and #(P.PowerZones or {})>=P.ZoneLimit then reply(ply,data,{ok=false,message="Достигнут предел зон."});return end
        local zone,preview=P.BuildSignalPowerZone(data)
        if not zone then reply(ply,data,{ok=false,message=preview});return end
        sequence=sequence+1
        local token=util.SHA256(tostring(sequence)..":"..CurTime()..":"..util.TableToJSON(zone))
        stages[ply]={zone=zone,request=table.Copy(data),token=token,revision=P.ZoneRevision,expires=CurTime()+90}
        reply(ply,data,{ok=true,zone=zone,paths=preview,token=token,revision=P.ZoneRevision});return
    end
    if data.kind=="commit" then
        local stage=stages[ply];stages[ply]=nil
        if not stage or data.token~=stage.token or stage.revision~=P.ZoneRevision or stage.expires<CurTime() then
            reply(ply,data,{ok=false,message="Предпросмотр устарел. Проверьте участок ещё раз."});return
        end
        local current=P.BuildSignalPowerZone(stage.request)
        if not current or not P.SamePowerZoneGeometry(stage.zone,current) then
            reply(ply,data,{ok=false,message="Положение светофоров или путь изменились. Обновите предпросмотр."});return
        end
        local ok,message=P.HandleZoneAction(ply,{kind=stage.request.id and "update" or "create",id=stage.request.id,zone=stage.zone,revision=stage.revision})
        reply(ply,data,{ok=ok,message=message,id=ok and stage.zone.id or nil,revision=P.ZoneRevision})
    end
end
util.AddNetworkString("atg_track_request");util.AddNetworkString("atg_track_reply")
net.Receive("atg_track_request",function(length,ply)
    if not allowed(ply) or length>32768 or CurTime()<(requests[ply] or 0) then return end
    requests[ply]=CurTime()+0.3
    local raw=net.ReadString();if #raw>4096 then return end
    local ok,data=pcall(util.JSONToTable,raw,false,true)
    if ok then P.HandlePowerTrackRequest(ply,data) end
end)
hook.Add("PlayerDisconnected","ATG_TrackZones",function(ply) stages[ply],requests[ply]=nil,nil end)
