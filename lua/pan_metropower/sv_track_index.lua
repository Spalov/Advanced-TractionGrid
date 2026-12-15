-- ATG's bounded spatial index covers complete rail segments, including sparse
-- native graphs whose start nodes are outside Metrostroi's nearby cells.
if not SERVER then return end
local P=PanMetroPower
local index, structureCheckedAt
P.PowerTrackGeometryRevision=(P.PowerTrackGeometryRevision or 0)+1
local MAX_PATHS,MAX_NODES,MAX_REFS=1024,65536,262144
local function finite(n)return type(n)=="number" and n==n and math.abs(n)<math.huge end
local function point(v)
    if type(v)~="table" and not (isvector and isvector(v)) and type(v)~="Vector" then return end
    if not finite(v.x) or not finite(v.y) or not finite(v.z) or math.abs(v.x)>32768 or math.abs(v.y)>32768 or math.abs(v.z)>32768 then return end
    return v
end
local function cell(x,y,z)return x..":"..y..":"..z end
function P.InvalidatePowerTrackIndex()
    index,structureCheckedAt=nil,nil
    P.PowerTrackGeometryRevision=P.PowerTrackGeometryRevision+1
end

local function invalidateGeometry()
    P.InvalidatePowerTrackIndex()
    if P.InvalidatePowerTrackPaths then P.InvalidatePowerTrackPaths() end
end

local function readNode(path, offset, previousX)
    local node = path[offset]
    if type(node) ~= "table" or not finite(node.x) or node.x < 0 or node.x > 1000000
        or node.x <= previousX then return end
    return point(node.pos), node.x
end

local function build(paths)
    local result={root=paths,refs={},counts={},buckets={},queries={},queryOrder={},queryNext=1,
        snapshots={},routes={},checkPath=1,checkNode=1}
    local nodes,refs,pathsCount=0,0,0
    for key,path in pairs(paths)do
        local id=tonumber(key)
        if id and id%1==0 and id>=1 and id<=65535 and type(path)=="table" then
            pathsCount=pathsCount+1
            if pathsCount>MAX_PATHS then return nil,"Слишком много путей в схеме Metrostroi." end
            result.refs[key],result.counts[key]=path,#path
            nodes=nodes+#path
            if nodes>MAX_NODES then return nil,"Путевая схема превышает безопасный предел узлов ATG." end
            local points,valid={},#path>=2 and #path<=8192
            if valid then
                result.snapshots[#result.snapshots+1] = {path=path, points=points}
                local previousX = -1
                for i = 1, #path do
                    local pos, x = readNode(path, i, previousX)
                    if not pos then
                        points[i] = false -- Recheck the first invalid node for repairs.
                        valid = false
                        break
                    end
                    points[i] = {pos={x=pos.x, y=pos.y, z=pos.z}, x=x}
                    previousX = x
                end
            end
            -- A malformed path is isolated; other paths keep their power.
            if valid then
                if path == (paths[id] or paths[tostring(id)]) then
                    result.routes[id] = points
                end
                for i=1,#points-1 do
                    local a,b=points[i],points[i+1]
                    local vx,vy,vz=b.pos.x-a.pos.x,b.pos.y-a.pos.y,b.pos.z-a.pos.z
                    local length2=vx*vx+vy*vy+vz*vz
                    if length2>0 then
                        local segment={path=path,a=a.pos,vx=vx,vy=vy,vz=vz,length2=length2,x=a.x,span=b.x-a.x}
                        -- Sampling is at most half a cell. Queries include the
                        -- adjacent cells, covering thin diagonal crossings and
                        -- the pickup's 96 HU lateral / 160 HU height envelope.
                        local steps=math.max(1,math.ceil(math.max(math.abs(vx)/512,math.abs(vy)/512,math.abs(vz)/128)))
                        local previous
                        for step=0,steps do
                            local t=step/steps
                            local key=cell(math.floor((a.pos.x+vx*t)/1024),math.floor((a.pos.y+vy*t)/1024),math.floor((a.pos.z+vz*t)/256))
                            if key~=previous then
                                refs=refs+1;if refs>MAX_REFS then return nil,"Путевая схема превышает безопасный размер пространственного индекса ATG." end
                                local bucket=result.buckets[key]
                                if not bucket then bucket={};result.buckets[key]=bucket end
                                bucket[#bucket+1]=segment;previous=key
                            end
                        end
                    end
                end
            end
        end
    end
    result.pathCount=pathsCount
    return result
end

-- Addons can change nodes in place without replacing Paths or changing counts.
-- Check up to 4096 nodes per timer tick, outside pickup queries.
timer.Create("ATG_TrackGeometryAudit", 0.25, 0, function()
    if not index or index.error or not Metrostroi or index.root ~= Metrostroi.Paths then return end
    for _ = 1, 4096 do
        local snapshot = index.snapshots[index.checkPath]
        if not snapshot then
            index.checkPath, index.checkNode = 1, 1
            return
        end
        local offset = index.checkNode
        local previous = snapshot.points[offset-1]
        local pos, x = readNode(snapshot.path, offset, previous and previous.x or -1)
        local saved = snapshot.points[offset]
        if (pos ~= nil) ~= (saved ~= false) or pos and (x ~= saved.x
            or pos.x ~= saved.pos.x or pos.y ~= saved.pos.y or pos.z ~= saved.pos.z) then
            invalidateGeometry()
            return
        end
        if offset == #snapshot.points then
            index.checkPath, index.checkNode = index.checkPath + 1, 1
        else
            index.checkNode = offset + 1
        end
    end
end)

local function ensure()
    local paths=Metrostroi and Metrostroi.Paths
    if index and index.root~=paths then invalidateGeometry() end
    if type(paths)~="table" then return nil,"Путевая схема Metrostroi ещё не загружена." end
    local now=CurTime()
    if index then
        if index.error then
            if now<index.nextCheck then return nil,index.error end
            invalidateGeometry()
        else
            if structureCheckedAt==now then return index end
            structureCheckedAt=now
            local count,same=0,true
            for key,path in pairs(paths)do
                local id=tonumber(key)
                if id and id%1==0 and id>=1 and id<=65535 and type(path)=="table" then
                    count=count+1
                    if index.refs[key]~=path or index.counts[key]~=#path then same=false;break end
                end
            end
            if same and count==index.pathCount then return index end
            invalidateGeometry()
        end
    end
    local ok,value,err=pcall(build,paths)
    if not ok then value,err=nil,"Не удалось прочитать путевую схему; используется фидер карты." end
    if not value then index={root=paths,error=err,nextCheck=now+2};return nil,err end
    index,structureCheckedAt=value,now
    return index
end
function P.PowerTrackIndexStatus()
    local value,err=ensure();return value~=nil,err
end
function P.GetPowerTrackRoutes()
    local value=ensure()
    return value and value.routes
end
function P.GetPowerTrackSegments(pos)
    local value,err=ensure();if not value then return nil,err end
    local x,y,z=math.floor(pos.x/1024),math.floor(pos.y/1024),math.floor(pos.z/256)
    local key=cell(x,y,z)
    if value.queries[key]then return value.queries[key]end
    local result,seen={},{}
    for ax=x-1,x+1 do for ay=y-1,y+1 do for az=z-1,z+1 do
        local bucket=value.buckets[cell(ax,ay,az)]
        for i=1,bucket and #bucket or 0 do
            local segment=bucket[i]
            if not seen[segment]then
                if #result>=4096 then return nil,"Слишком много путевых отрезков рядом с тележкой." end
                seen[segment]=true;result[#result+1]=segment
            end
        end
    end end end
    -- Nearby bogies reuse the same candidate list. Bound both the number of
    -- cells and list length; the cache belongs to this immutable index only.
    if #result<=512 then
        local old=value.queryOrder[value.queryNext]
        if old then value.queries[old]=nil end
        value.queries[key]=result;value.queryOrder[value.queryNext]=key
        value.queryNext=value.queryNext%128+1
    end
    return result
end
