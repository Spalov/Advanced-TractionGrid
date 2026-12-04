-- Train adapters produce one electrical balance PER WAGON, never per bogey.
-- This module reads simulation outputs. It never changes train controls/relays.
local P=PanMetroPower
local E=P.Physics
local standardPickups={"FrontBogey","RearBogey"}
local articulatedPickups={"FrontBogey","MiddleBogey"}
local rusichCollector="sys_81_740_tr_7b.lua"
P.Adapters=P.Adapters or {}
P.AdapterRevision=P.AdapterRevision or 0
P.TrainCache=setmetatable({}, {__mode="k"})
P.TrainStats={samples=0,reused=0,fallbacks=0}
local function number(v, fallback)
    if type(v)=="number" and v==v and math.abs(v)<math.huge then return v end
    return fallback
end
local function clamp(v,a,b) return math.max(a,math.min(b,number(v,0))) end
local function field(t,k) if type(t)=="table" then return t[k] end end
local function on(v)
    if type(v)=="table" then v=v.Value end
    return v==true or (number(v,0)>0)
end

-- Custom adapters register an id, priority, match(class), optional read(train,
-- now, signals), and parameter defaults. read returns signals in this module's
-- format; native_draw is TRACTION ONLY, unless includes_aux=true explicitly.
function P.RegisterTrainAdapter(id, definition)
    assert(type(id)=="string" and id:match("^[a-zA-Z0-9_]+$") and #id<=32)
    assert(type(definition)=="table" and type(definition.match)=="function")
    assert(definition.read==nil or type(definition.read)=="function","Adapter reader must be a function")
    assert(definition.priority==nil or number(definition.priority)~=nil,"Adapter priority must be finite")
    local delay=definition.compressor_start_delay
    assert(delay==nil or (number(delay) and delay>=0 and delay<=60),"Invalid compressor start delay")
    local previous=P.TrainTypes[id]
    local count=0 for _ in pairs(P.TrainTypes) do count=count+1 end
    assert(previous or count<32,"At most 32 train adapters are supported")
    local suppliedParameters=definition.parameters
    if suppliedParameters==nil then suppliedParameters=previous or {} end
    local parameters,parameterError=P.ValidateTrainParameters(suppliedParameters)
    assert(parameters, "Invalid adapter parameters: "..tostring(parameterError))
    local overrides=P.Config and P.Config.train_overrides and P.Config.train_overrides[id]
    if overrides then
        local valid,overrideError=P.ValidateTrainParameters(overrides,parameters)
        assert(valid,"Adapter conflicts with saved train parameters: "..tostring(overrideError))
    end
    -- Neither the caller's definition nor its parameter table remains live.
    -- Reusing/mutating those tables later cannot bypass validation or silently
    -- change already cached wagons without a registry revision.
    local registered={match=definition.match,read=definition.read,
        priority=definition.priority or 0,compressor_start_delay=delay,parameters=parameters}
    P.TrainTypes[id]=parameters
    P.Adapters[id]=registered
    P.AdapterRevision=P.AdapterRevision+1
end
local function matches(patterns)
    return function(class)
        for _,v in ipairs(patterns) do if class:find(v,1,true) then return true end end
        return false
    end
end
P.RegisterTrainAdapter("717",{priority=10,match=matches({"81-717","81-714"})})
P.RegisterTrainAdapter("ej",{priority=10,match=matches({"_ezh","_em508","_em509","_81-508"})})
P.RegisterTrainAdapter("540",{priority=10,match=matches({"81-540","81-541"})})
P.RegisterTrainAdapter("760",{priority=10,match=matches({"81-760"}),compressor_start_delay=5})
P.RegisterTrainAdapter("761",{priority=10,match=matches({"81-761"}),compressor_start_delay=5})
-- Some Workshop inverter systems report signed motor current plus auxiliaries.
local function splitInverter(train, s, multiplier, compressor)
    local total=number(field(train.Electric,"Itotal"))
    local amps=number(field(train.AsyncInverter,"Current"))
    local mode=number(field(train.AsyncInverter,"Mode"))
    if not total or not amps or not mode then return s end
    local motor=amps*multiplier
    local aux=math.max(0,total-motor)
    s.native_draw=mode>0 and math.max(0,motor) or 0
    s.native_compressor=compressor and clamp(compressor,0,aux) or nil
    s.native_aux=aux-(s.native_compressor or 0)
    s.brake=mode<0
    return s
end
local function readRusich(train,now,s)
    local compressor=number(field(train.Electric,"CompressorCurrent"))
    if not compressor then return s end
    splitInverter(train,s,2,compressor)
    if s.native_compressor then
        s.compressor=s.native_compressor>0
        s.native_mk_starting=s.compressor and number(field(train.Electric,"CompressorStartingTimer"),0)>now
    end
    return s
end
local function readYauza(train,_,s)
    if number(field(train.Electric,"BVKA_KM1")) then splitInverter(train,s,1) end
    return s
end
local function readModern(train,_,s)
    local mode=number(field(train.AsyncInverter,"Mode"))
    if mode then s.brake=mode<0 end
    return s
end

P.RegisterTrainAdapter("720",{priority=10,match=matches({"81-720","81-721"}),read=readYauza})
P.RegisterTrainAdapter("722",{priority=10,match=matches({"81-722","81-723","81-724"}),read=readModern})
P.RegisterTrainAdapter("740",{priority=10,match=matches({"81-740","81-741"}),read=readRusich})
P.RegisterTrainAdapter("765",{priority=11,match=matches({"81-765","81-766","81-767","81-760e","81-761e","81-763e"}),
    read=readModern,compressor_start_delay=5})
-- A 775's pneumatic timestamp can use either 0.3 or 5 seconds. Use
-- the observed start edge, not an assumed timestamp offset.
P.RegisterTrainAdapter("775",{priority=10,match=matches({"81-775","81-776","81-777"}),read=readModern})
P.RegisterTrainAdapter("generic",{priority=-1000,match=function() return true end})

function P.TrainPickupKeys(train)
    -- The 81_740_TR_7B collector uses the front and articulation bogeys.
    local source=field(train.TR,"FileName")
    if type(source)=="string" and source:sub(-#rusichCollector)==rusichCollector
        or source==nil and IsValid(train.MiddleBogey) and train:GetClass():match("^gmod_subway_81%-74[01]") then
        return articulatedPickups
    end
    return standardPickups
end

function P.ResolveAdapter(class)
    local chosen, priority="generic",-math.huge
    for id,adapter in pairs(P.Adapters) do
        local rank=number(adapter.priority,0)
        local ok,match=pcall(adapter.match,class)
        if ok and match and (rank>priority or (rank==priority and id<chosen)) then chosen,priority=id,rank end
    end
    return chosen,P.Adapters[chosen]
end

local function signals(train, now, adapter)
    local e,ps,async=train.Electric,train.PositionSwitch,train.AsyncInverter
    local mode=number(field(async,"Mode"))
    local brake=number(field(e,"EnergyChange"),0)<0 or number(field(ps,"PT"),0)>0
        or number(field(ps,"SelectedPosition"),0)>=3 or (mode~=nil and mode<0)
    local power,hasDrive=0,false
    for _,key in ipairs(P.TrainPickupKeys(train)) do
        local b=train[key]
        if IsValid(b) then
            local v=number(b.MotorPower)
            if v then power=math.max(power,v); hasDrive=true; if v<-.01 then brake=true end end
        end
    end
    local controller=number(field(train.KV,"ControllerPosition")) or number(field(train.KR,"ControllerPosition"))
    if not hasDrive and controller then power=clamp(controller/3,0,1); hasDrive=true; if controller<0 then brake=true end end
    if not hasDrive and mode~=nil then power=mode>0 and 0.5 or 0; hasDrive=true end
    -- Async.Current and bogey force may decay after the inverter enters coast.
    -- Mode=0 is an observed zero request, not a missing/dummy current signal.
    if mode==0 then power=0; hasDrive=true end
    local compressor=field(train.Pneumatic,"Compressor")
    local compressorStart
    -- 760/761 store CurTime()+5 when their motor starts. The timestamp marks
    -- air delivery after spin-up, NOT the moment the electric motor is powered.
    if adapter.compressor_start_delay and number(compressor) then
        compressorStart=compressor-adapter.compressor_start_delay
        compressor=compressor>0
    else compressor=on(compressor) end
    local gv=number(field(train.GV,"Value"))
    local auxVoltage=number(field(e,"Aux750V"))
    local speed=number(train.Speed)
    if speed==nil and type(train.GetVelocity)=="function" then
        local ok,value=pcall(function() return train:GetVelocity():Length()*0.06858 end)
        if ok then speed=number(value) end
    end
    return {native_draw=mode==0 and 0 or number(field(e,"Itotal")),native_regen=number(field(e,"Iexit")),
        power=clamp(power,0,1),hasDrive=hasDrive,brake=brake,compressor=compressor,
        compressor_start=compressorStart,aux_voltage=auxVoltage,
        powered=gv==nil or gv>0,aux_powered=auxVoltage~=nil and auxVoltage>0 or auxVoltage==nil and (gv==nil or gv>0),
        speed=math.abs(speed or 0),
        includes_aux=false}
end

local function same(a,b)
    if not a then return false end
    for k,v in pairs(a) do if b[k]~=v then return false end end
    for k,v in pairs(b) do if a[k]~=v then return false end end
    return true
end

local signalNumbers={"native_draw","native_regen","native_aux","native_compressor","power","speed","aux_voltage","compressor_start"}
local signalBooleans={"hasDrive","brake","compressor","powered","aux_powered","includes_aux","native_mk_starting"}
local function readAdapter(adapter,train,now,s)
    local result=adapter.read(train,now,s)
    if type(result)~="table" then return nil end
    local normalized={}
    for _,key in ipairs(signalNumbers) do
        local value=result[key]
        if value~=nil and number(value)==nil then return nil end
        normalized[key]=value
    end
    for _,key in ipairs(signalBooleans) do
        local value=result[key]
        if value~=nil and type(value)~="boolean" then return nil end
        normalized[key]=value
    end
    -- An absent/invalid total must not suppress modeled auxiliaries and MK.
    if normalized.includes_aux and (number(normalized.native_draw)==nil or normalized.native_draw<0) then return nil end
    if (normalized.native_aux or 0)<0 or (normalized.native_compressor or 0)<0 then return nil end
    return normalized
end

function P.TrainLoad(train, voltage, now)
    local cache=P.TrainCache[train]
    if not cache then cache={}; P.TrainCache[train]=cache end
    if not cache.class then cache.class=tostring(train:GetClass()) end
    if cache.revision~=P.Revision or cache.adapterRevision~=P.AdapterRevision then
        local previousAdapter=cache.adapter
        cache.adapter,cache.definition=P.ResolveAdapter(cache.class)
        cache.parameters=P.TrainParameters(cache.adapter,P.Config)
        cache.revision,cache.adapterRevision=P.Revision,P.AdapterRevision
        cache.last,cache.result,cache.badUntil,cache.pickups=nil,nil,nil,nil
        if previousAdapter~=cache.adapter then cache.mkOn,cache.mkStart,cache.mkSignalStart=nil,nil,nil end
    end
    local adapter=cache.definition
    local s=signals(train,now,adapter)
    if adapter.read and now>=(cache.badUntil or 0) then
        local ok,result=pcall(readAdapter,adapter,train,now,s)
        if ok and result then s=result; cache.badUntil=nil
        else
            cache.badUntil=now+30
            P.TrainStats.fallbacks=P.TrainStats.fallbacks+1
            if P.Log then P.Log("Ошибка адаптера; используется универсальная нагрузка: "..cache.class) end
        end
    end
    local degraded=cache.badUntil and now<cache.badUntil
    -- Restore fresh native signals after a failed reader may have mutated s,
    -- while retaining the family's timestamp interpretation for its compressor.
    if degraded then s=signals(train,now,adapter) end
    local c=P.Config
    local p=degraded and P.TrainParameters("generic",c) or cache.parameters
    local rewound=cache.time and now<cache.time
    if rewound then cache.mkOn,cache.mkStart,cache.mkSignalStart=nil,nil,nil end
    cache.time=now
    local speed=clamp(s.speed,0,250)
    -- Speed is used for counter-EMF. A downhill coast does not request traction.
    local power=clamp(s.power,0,1)
    local brake=s.brake==true
    if brake then power=0 end
    local tractionConnected=voltage>0 and s.powered~=false
    local auxAllowed=s.aux_powered
    if auxAllowed==nil then auxAllowed=s.powered~=false end
    local auxVoltage=math.min(clamp(voltage,0,2000),clamp(number(s.aux_voltage,voltage),0,2000))
    local auxConnected=auxVoltage>0 and auxAllowed~=false
    local connected=tractionConnected or auxConnected
    local mk=auxConnected and s.compressor==true and (s.native_aux~=nil or c.compressor_enabled and p.has_compressor)
    local modelCompressor=mk and s.native_aux==nil
    local signalStart=number(s.compressor_start)
    if mk and (not cache.mkOn or (signalStart and signalStart~=cache.mkSignalStart)) then
        -- A native timestamp gives the age when first observed. After a supply
        -- outage we start a new transient even if the native signal lags behind.
        cache.mkStart=not cache.observed and signalStart and math.min(now,signalStart) or now
        if cache.mkOn and signalStart then cache.mkStart=math.min(now,signalStart) end
    end
    if not mk then cache.mkStart=nil end
    cache.mkOn=mk
    cache.mkSignalStart=signalStart
    cache.observed=true
    local mkAge=mk and math.max(0,now-cache.mkStart) or 0
    local starting=modelCompressor and E.CompressorStarting(mkAge,p.mk_tau) or mk and s.native_mk_starting==true
    local native=number(s.native_draw)
    -- An adapter's declared total is authoritative, including zero. Only an
    -- unknown traction-only system may expose a dummy zero under active drive.
    local measured=native~=nil and (s.includes_aux==true or not degraded and cache.adapter~="generic" or native~=0 or power==0)
    local input={voltage=math.floor(clamp(voltage,0,2000)*2)/2,power=power,speed=math.floor(speed),starting=starting,
        brake=brake,native=number(s.native_draw),regen=number(s.native_regen),mk=mk,
        connected=connected,traction_connected=tractionConnected,aux_connected=auxConnected,
        aux_voltage=auxConnected and math.floor(auxVoltage*2)/2 or 0,
        measured=measured,includes_aux=s.includes_aux==true,degraded=degraded==true,
        native_aux=s.native_aux,native_compressor=s.native_compressor}
    P.TrainStats.samples=P.TrainStats.samples+1
    if not starting and same(cache.last,input) and cache.result then
        P.TrainStats.reused=P.TrainStats.reused+1
        return cache.result
    end
    local traction,regen,aux,compressor=0,0,0,0
    if connected then
        local scale=clamp(input.voltage/750,0,1.4)
        if measured and tractionConnected then traction=brake and not s.includes_aux and 0 or clamp(native,0,p.max_current)
        elseif not measured and tractionConnected and c.generic_enabled then
            traction=E.TractionCurrent(input.voltage,power,input.speed,p.traction_current,c.gslpe)
        end
        if auxConnected then
            aux=number(s.native_aux,(p.base_current+c.auxiliary_current*p.aux_scale)*clamp(input.aux_voltage/750,0,1.4))
            if modelCompressor then
                compressor=E.CompressorCurrent(input.aux_voltage,p.mk_start,p.mk_run,mkAge,p.mk_tau)
            elseif mk then compressor=number(s.native_compressor,0) end
        end
        if s.includes_aux then
            aux,compressor=0,0
            -- Explicit total-current adapters already include auxiliaries even
            -- when their traction switch is off; do not drop or duplicate them.
            if measured and not tractionConnected and auxConnected then aux=clamp(native,0,p.max_current) end
        end
        local nativeRegen=number(s.native_regen)
        if tractionConnected and nativeRegen~=nil then regen=clamp(nativeRegen,0,p.max_current)*p.regen_scale
        elseif tractionConnected and not measured and c.generic_enabled and p.regen_capable and brake and input.speed>3 then
            regen=p.regen_current*clamp(input.speed/50,0,1)*scale*p.regen_scale
        end
        -- Cap total draw once without destroying the component balance.
        local draw=traction+aux+compressor
        if draw>p.max_current then
            local factor=p.max_current/draw
            traction,aux,compressor=traction*factor,aux*factor,compressor*factor
        end
    end
    local result={traction=traction,aux=aux,compressor=compressor,regen=regen,
        draw=traction+aux+compressor,adapter=cache.adapter,
        model=degraded and "fallback" or (measured and "native" or "estimated"),
        quality=degraded and "fallback" or (measured and ((s.includes_aux or s.native_aux~=nil) and "native_total" or "mixed") or "estimated"),
        adapter_status=degraded and "quarantined" or "ok",
        mode=not connected and "off" or (tractionConnected and brake and "brake" or tractionConnected and (power>0 or traction>0) and "traction" or "idle"),
        mk=not mk and "off" or starting and "starting" or "running"}
    result.current=result.draw-result.regen*c.regen_efficiency
    cache.last,cache.result=input,result
    return result
end

-- Legacy helper returns raw current (before network regeneration efficiency).
function P.ReadTrainCurrent(train)
    local voltage=number(field(train.TR,"Main750V"),750)
    local balance=P.TrainLoad(train,voltage,CurTime())
    return balance.draw-balance.regen
end
