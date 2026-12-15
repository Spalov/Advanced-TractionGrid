-- Shared fixtures. Invoked by the Lua 5.1 tests and the private GMod test map.
-- No live wagons, sections or map files are modified.
return function(E, randomCases)
    local checks = 0
    local function check(ok, label)
        assert(ok, label)
        checks = checks + 1
    end
    local function near(a,b,label)
        check(math.abs(a-b) <= 1e-9 + 1e-10 * math.abs(b), label)
    end
    local function row()
        return {share=0, regen=0, current=0, line_kw=0, line_voltage=0}
    end
    local front, rear = row(), row()
    local config = {floor_voltage=650,source_max=805,rail_ohm_km=.02,resistance=.001}
    local state = {id="test",voltage=799,current=1000,draw_current=1000,regen_current=0,
        kwh_draw=0,kwh_regen=0,zoneConfig=config}
    local loads = {}
    E.AddLoad(loads,state,500,0,"test",1000,rear,1)
    E.AddLoad(loads,state,500,0,"test",500,front,1)
    local nodes = loads.test.branches.test
    local first, last = nodes[2], nodes[1]
    E.Deliver(state,config,loads.test,.25,800)
    check(nodes[1] == first and nodes[2] == last,"identity and order")
    check(front.current == 500 and rear.current == 500 and first.through == 1000 and last.through == 500,"current")
    check(front.share == 1 and rear.share == 1 and not first.row and not last.row,"exactly one writeback")
    near(front.line_voltage,789,"front voltage")
    near(rear.line_voltage,784,"rear voltage")
    near(state.railLoss,12500,"rail losses")
    near(state.feederLoss,1000,"feeder losses")
    near(state.inputWatts,800000,"input power")
    near(state.kwh_draw*3600000,196625,"single energy meter")
    near(E.VoltageAt(state,"test",750),786.5,"cached pickup voltage")
    state.voltage=790
    near(E.VoltageAt(state,"test",750),790,"stale cache rejected")
    local tied={{metres=100,draw=10,regen=0},{metres=100,draw=20,regen=0}}
    local loss,limited=E.SolveBranch(tied,.02,799,650,805,0)
    near(loss,1.8,"tied loads")
    check(not limited and tied[1].voltage==tied[2].voltage,"one node per location")
    local regen={{metres=1000,draw=0,regen=200},{metres=500,draw=50,regen=100}}
    loss,limited=E.SolveBranch(regen,.02,790,650,791,.5)
    near(loss,100,"clamped regeneration loss")
    check(limited and regen[1].through==-100 and regen[2].through==-100,"reverse currents")
    near(regen[2].raw,792,"raw voltage")
    near(regen[2].voltage,791,"limited voltage")
    local traction, brake = row(),row()
    loads={}
    state.draw_current=300
    state.regen_current=150
    state.current=150
    state.kwh_draw,state.kwh_regen=0,0
    E.AddLoad(loads,state,300,0,"out",500,traction,1)
    E.AddLoad(loads,state,0,300,"back",500,brake,1)
    E.Deliver(state,config,loads.test,.25,790.15)
    near(traction.line_voltage,787,"motoring train")
    near(brake.line_voltage,791.5,"regenerating train")
    near(brake.regen,150,"accepted current")
    near(brake.current,-150,"signed current")
    near(state.kwh_regen*3600000,791.5*150*.25,"returned energy")
    near(state.inputWatts,790.15*150,"regeneration power balance")
    local cut={{metres=1000,draw=5000,regen=0}}
    loss,limited=E.SolveBranch(cut,.1,800,650,805,0)
    check(limited and cut[1].voltage==650,"low bound")
    near(loss,750000,"delivered loss at low bound")
    local seed=48271
    local function random(n)
        seed=(seed*48271)%2147483647
        return seed%n
    end
    for i=1,randomCases or 0 do
        local branch={}
        for j=1,1+random(32) do
            branch[j]={metres=random(48)*62.5,draw=random(5001)/8,regen=random(4001)/8}
        end
        local voltage=730+random(90)
        local ohms=random(101)/1000
        local fraction=random(17)/16
        local watts,capped=E.SolveBranch(branch,ohms,voltage,650,840,fraction)
        check(watts>=0 and watts<math.huge and type(capped)=="boolean","random branch "..i)
    end
    return checks
end
