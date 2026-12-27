-- Standalone Lua 5.1 / LuaJIT. Run from the addon root.
local root="lua/pan_metropower/"
SERVER=true
dofile(root.."sh_model.lua")
local P=PanMetroPower
P.TrackTotalLimit,P.ZoneLimit=8,8
dofile(root.."sh_infrastructure.lua")
local clock, input, received, checks=0,nil,nil,0
local function check(expr,why)
    assert(expr,why)
    checks=checks+1
end
function CurTime() return clock end
function IsValid(o) return o and o.valid end
local function person(name,rights)
    return {valid=true,rights=rights,Nick=function() return name end,Alive=function() return true end,
        InVehicle=function() return false end,ChatPrint=function() end}
end
local admin=person("Admin",{configure=true,training=true,service=true,view=true})
local field=person("Worker",{service=true})
local viewer=person("Viewer",{view=true})
local other=person("Other",{})
local humans={admin,field}
player={GetHumans=function() return humans end}
local callbacks, timers={},{}
hook={Add=function(k,_,f) callbacks[k]=f end}
timer={Create=function(k,_,_,f) timers[k]=f end,Remove=function(k) timers[k]=nil end}
util={AddNetworkString=function() end,JSONToTable=function(v) return v end,TableToJSON=function(v) return v end}
net={Receive=function(k,f) callbacks[k]=f end, ReadString=function() return input end,
    Start=function() end,WriteString=function(d) received=d end,Send=function() end}
P.DispatchCan=function(p,k) return p.rights[k] or false end
P.IsOperator=function(p) return p==admin end
P.Log=function() end
P.DispatchRecordEvent=function() end
local route,hasReserve="primary",true
P.DispatchSupplyStatus=function() return route,1 end
P.DispatchPlanSupplySwitch=function() if hasReserve then return {} end end
P.Active=true
P.Config=P.Defaults
local section=P.NewState(P.Config,0)
section.voltage,section.zone,section.zoneConfig=775,1,P.Config
P.Sections={["zone:1"]=section}
local site={label="Test",section="zone:1",binding="stable"}
local id="zone:1:1"
local ent={valid=true,GetPos=function() return {x=0,y=0,z=0} end}
local settings={enabled=true,night=false,random=false,lamps=true}
local near=true
local I=P.Infrastructure
I.NightSettings=function() return settings end
I.NightSite=function() return site,ent,"01",false end
I.NightNear=function() return near end
I.RandomNightSite=function() return id end
I.SameNightSite=function(key,r,t) return key==id and r==1 and t==2 end
dofile(root.."sv_night.lua")
local N=P.Night
local function request(p,op,token,kind)
    clock=clock+.4
    received=nil
    input={op=op,token=token,kind=kind,serial=token,id=id,revision=1,topology=2}
    callbacks.atg_night(200,p)
    return assert(received)
end
local function start(kind)
    local n=request(admin,"view").serial
    local d=request(admin,"start",n,kind)
    check(d.token and not d.message and d.kind==kind,kind)
    return d.token
end
local function cancel(token)
    check(not request(admin,"cancel",token).token,"cancel")
    check(not section.nightConfig and not section.nightOff,"restore")
end
check(not request(admin,"start",0,"cable").enabled and not section.nightOff,"default")
settings.night=true
check(not request(field,"start",0,"cable").token,"worker cannot start")
check(not request(admin,"start",1,"cable").token,"old revision")
check(not request(admin,"start",0,"unknown").token,"invalid kind")
local token=start("indicator")
check(N.Lamp(id,1)==0 and N.Lamp("unrelated",2)==2 and not section.nightOff,"lamp isolation")
check(not request(other,"view").token,"no information without permissions")
check(not request(viewer,"take",token).worker,"dispatcher cannot repair")
check(not request(field,"take",token-1).worker,"stale token")
check(request(field,"take",token).mine,"claimed")
callbacks.PlayerSay(field,"!night")
check(received.open and received.mine,"chat opens even during automatic polling")
check(not request(admin,"take",token).mine,"single owner")
check(not request(field,"repair",token).action,"no skipped inspection")
local function work(op,duration)
    check(request(field,op,token).action==op,op)
    clock=clock+duration
    timers["ATG.Night.Work"]()
end
check(request(field,"inspect",token).action=="inspect","begin")
near=false
clock=clock+4
timers["ATG.Night.Work"]()
check(not request(field,"view").checked,"distance")
near=true
work("inspect",3)
check(request(field,"view").checked,"inspected")
check(not request(field,"leave",token).worker,"hand off")
request(field,"take",token)
check(not request(field,"view").checked,"new worker must inspect")
callbacks.PlayerDisconnected(field)
check(not request(admin,"view").worker,"disconnect")
request(field,"take",token)
field.rights.service=false
N.Tick()
check(not request(admin,"view").worker,"permission revoked")
field.rights.service=true
request(field,"take",token)
work("inspect",3)
work("repair",7)
local done=request(field,"view")
check(not done.token and done.report and N.Lamp(id,1)==1,"completed")
local base=P.Config.resistance
token=start("contact")
check(section.nightConfig.resistance==base+.012 and section.nightConfig.enabled,"resistance overlay")
check(P.Config.resistance==base,"original intact")
cancel(token)
token=start("heat")
check(section.nightConfig.current_limit==P.Config.current_limit*.55,"overheat")
cancel(token)
token=start("breaker")
check(section.nightOff and N.SwitchIssue(1,"reserve") and not N.SwitchIssue(1,"off") and not N.SwitchIssue(2,"primary"),"breaker")
cancel(token)
token=start("cable")
check(section.nightOff and N.Lamp(id,0)==4,"cable")
check(request(field,"cancel",token).token==token,"worker cannot cancel")
settings.night=false
N.Tick()
check(not section.nightOff,"disabled")
settings.night=true
token=start("cable")
site.binding="other"
N.Tick()
check(not section.nightOff,"remap")
token=start("cable")
clock=clock+601
N.Tick()
check(not section.nightOff,"timeout")
token=start("indicator")
request(field,"take",token)
work("inspect",3)
clock=clock+590
work("repair",7)
check(request(field,"view").report:find("Время вышло",1,true),"deadline during repair")
hasReserve=false
check(not request(admin,"start",token,"last").token,"no reserve")
hasReserve=true
token=start("last")
check(section.nightOff,"primary failed")
route="reserve"
N.Switched(1,route)
check(not section.nightOff,"reserve")
local function wagon()
    return {valid=true,x=0,GetPos=function(self)
        return {x=self.x,DistToSqr=function(pos,origin) return (pos.x-origin.x)^2 end}
    end}
end
local a,b=wagon(),wagon()
P.RowsByTrain={[a]={contacts={site.section},line_voltage=750},[b]={contacts={site.section},line_voltage=750}}
local parked=next(P.RowsByTrain)
local moving=parked==a and b or a
N.Tick()
N.Tick()
check(request(viewer,"view").token==token,"stationary")
P.RowsByTrain[moving].contacts={"other"}
N.Tick()
moving.x=500
P.RowsByTrain[moving].contacts={site.section}
N.Tick()
check(request(viewer,"view").token==token,"returning to section resets distance")
moving.x=800
N.Tick()
check(request(viewer,"view").token==token,"short trip")
moving.x=900
N.Tick()
check(not request(viewer,"view").token and route=="reserve","run and preserve switch")
settings.random=true
humans={}
N.Tick()
clock=clock+2401
N.Tick()
check(not request(viewer,"view").token,"no staff")
humans={field}
N.Tick()
clock=clock+2401
N.Tick()
local auto=request(field,"view")
check(auto.kind=="indicator" or auto.kind=="contact","soft events only")
N.Cancel()
check(not next(timers) and not section.nightOff and not section.nightConfig,"cleanup")
print("Night shift checks: "..checks)
