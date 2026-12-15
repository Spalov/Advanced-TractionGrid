-- Standalone Lua 5.1 / LuaJIT regression test. Run from the repository root.
-- The fake backend is only for deterministic protocol faults. Real electrical
-- comparisons are run against the C++ DLL using the same salix_cases.lua.
local source = (arg and arg[1] or ".") .. "/lua/pan_metropower/"
local cases = dofile("tests/salix_cases.lua")
local selected, luaCalls, nativeCalls, releases, attempts, events, checks = 0,0,0,0,0,0,0
local lease, fault, host = 0, nil, nil
local function check(value, message)
    assert(value, message)
    checks = checks + 1
end
local function copy(t)
    local result = {}
    for k,v in pairs(t) do result[k]=v end
    return result
end
table.Copy = copy
SERVER = true
PanMetroPower = {Log=function() events=events+1 end}
function GetConVar() return nil end
function CreateConVar(name,default)
    assert(name=="atg_gslpe_native" and default=="0")
    return {GetInt=function() return selected end}
end
system = {IsWindows=function() return true end}
jit = jit or {arch="x64"}
file = {Exists=function() attempts=attempts+1 return false end}
hook = {Run=function(name)
    assert(name=="ATG_SalixBridgeReady")
    if host=="veto" then return false end
    if host=="throws" then error("private host exception") end
end}
dofile(source.."sh_gslpe.lua")
dofile(source.."sv_gslpe.lua")
local E=PanMetroPower.Physics
local reference=E.SolveBranch
function E.SolveBranch(...)
    luaCalls=luaCalls+1
    assert(lease~=2,"native lease still held while Lua runs")
    return reference(...)
end
local module={abi=1}
function module.SetMode(mode)
    if mode==0 and fault=="close" then return nil,"busy" end
    if mode>0 and fault=="refused" then return nil,"busy" end
    if mode>0 and fault=="raise" then error("private host exception") end
    if mode==0 then releases=releases+1 end
    lease=mode
    return true
end
function module.GetStatus()
    return {version="0.7.0-alpha",mode=lease,shared=true,dc=true,thermal=true,electrothermal=true}
end
function module.SolveBranch(nodes,...)
    nativeCalls=nativeCalls+1
    assert(lease==1 or lease==2)
    if fault=="busy" then return nil,"busy",3 end
    if fault=="busy_legacy" then return nil,"busy" end
    if fault=="busy_numeric" then return nil,"network unavailable",3 end
    if fault=="busy_thrown" then error("busy") end
    if fault=="busy_exception_code" then error(3,0) end
    if fault=="error" then error("fixture") end
    local samples={}
    for i,node in ipairs(nodes) do
        local entry=copy(node)
        entry.index=i
        samples[i]=entry
    end
    local loss,limited=reference(samples,...)
    local first=samples[1]
    if fault=="diff" then first.raw=first.raw+1 first.voltage=first.voltage+1 end
    if fault=="duplicate" then samples[2].index=first.index end
    if fault=="order" then samples[2],samples[1]=samples[1],samples[2] end
    if fault=="nan" then first.voltage=0/0 end
    if fault=="infinity" then first.through=math.huge end
    if fault=="index" then first.index=.5 end
    if fault=="metres" then first.metres=first.metres+1 end
    if fault=="outside" then first.voltage=2000 end
    if fault=="raw" then first.raw=first.raw-20 end
    if fault=="loss" then loss=-1 end
    if fault=="limited" then limited="false" end
    if fault=="partial" then samples[2]=nil end
    if fault=="invalid" or fault=="close" then return nil,"invalid argument",1 end
    return samples,loss,limited
end
local function set(mode,status)
    selected=mode
    local ok=E.PrepareSalix()
    local info=E.SalixStatus()
    check((ok==true)==(status~="blocked") and info.status==status and info.requested==mode,"mode "..mode.." / "..status)
    return info
end
local function branch()
    local nodes={{metres=1000,draw=500,regen=0},{metres=500,draw=500,regen=0}}
    local loss,limited=E.SolveBranch(nodes,.02,799,650,805,0)
    check(not limited and math.abs(loss-12500)<1e-8 and nodes[1].voltage==789 and nodes[2].voltage==784,"published branch")
end
dofile(source.."sv_salix.lua")
local installed=E.SolveBranch
dofile(source.."sv_salix.lua")
check(E.SolveBranch==installed,"idempotent install")
selected=7
check(E.PrepareSalix() and E.SalixStatus().requested==0,"invalid pre-existing convar")
set(0,"lua")
check(cases(E,0)==25 and luaCalls==6 and nativeCalls==0 and attempts==0,"default Lua, no module lookup")
set(2,"fallback")
branch()
set(1,"fallback")
branch()
check(events==1 and attempts==1 and E.SalixStatus().fallbacks==2,"no repeated load or log spam")
for _,invalid in ipairs({{abi=0},{abi=1,SolveBranch=module.SolveBranch},{abi=1,SetMode=module.SetMode}}) do
    set(0,"lua")
    GSLPE_ATG=invalid
    set(2,"fallback")
    branch()
end
set(0,"lua")
GSLPE_ATG=module
lease=2 -- Another user of this exact DLL already has a live reservation.
for _,mode in ipairs({0,1,2}) do
    set(mode,"blocked")
    check(not pcall(branch) and E.StopSalix() and lease==2 and releases==0,"foreign lease must be left alone")
end
lease=0
module.CanUseLua=function() return nil,"occupied",3 end
local priorCalls=luaCalls
set(0,"blocked")
check(not pcall(branch) and luaCalls==priorCalls,"no Lua bypass while a shared host owns the network")
module.CanUseLua=nil
set(0,"lua")
local info=set(1,"shadow")
check(info.runtime=="shared" and info.electrothermal==true,"capabilities")
local before=luaCalls
check(cases(E,0)==25 and luaCalls==before+6 and nativeCalls==6,"one call per branch and backend")
fault="diff"
branch()
check(E.SalixStatus().mismatches==1 and E.SalixStatus().shadow_checks==7,"shadow keeps Lua on mismatch")
fault=nil
set(2,"native")
before=luaCalls
check(cases(E,0)==25 and luaCalls==before and E.SalixStatus().native_uses==6,"native skips Lua")
set(0,"lua")
check(releases==1 and lease==0,"release on mode zero")
for _,scenario in ipairs({"error","duplicate","order","nan","infinity","index","metres","outside","raw","loss","limited","partial","invalid"}) do
    set(2,"native")
    fault=scenario
    local a,b,c=luaCalls,nativeCalls,releases
    branch()
    branch()
    check(E.SalixStatus().status=="fallback" and luaCalls==a+2 and nativeCalls==b+1 and releases==c+1 and lease==0,scenario)
    fault=nil
    set(0,"lua")
end
for _,scenario in ipairs({"refused","raise","veto","throws"}) do
    fault,host=scenario,scenario
    before=luaCalls
    info=set(2,"blocked")
    check(info.effective==nil and not info.last_error:find("private",1,true),"host refusal diagnostic")
    check(not pcall(branch) and luaCalls==before and lease==0,"ownership refusal skips Lua")
    fault,host=nil,nil
    set(0,"lua")
end
for _,scenario in ipairs({"busy","busy_legacy","busy_numeric","busy_thrown","busy_exception_code","close"}) do
    set(2,"native")
    fault=scenario
    before=luaCalls
    check(not pcall(branch) and E.SalixStatus().status=="blocked" and luaCalls==before,scenario)
    if scenario=="close" then
        check(not E.StopSalix() and lease==2,"lease retained until release confirmed")
        set(0,"blocked")
        check(not pcall(branch) and luaCalls==before,"no overlapping fallback on retry")
    end
    fault=nil
    check(E.StopSalix() and lease==0,"controller stop")
    set(0,"lua")
end
module.GetStatus=nil
info=set(1,"shadow")
check(not info.runtime and not info.version,"legacy diagnostics are not invented")
branch()
check(E.StopSalix() and lease==0,"final release")
print("Salix adapter checks: "..checks)
