if not CLIENT then return end
local P=PanMetroPower
local U=P.ZoneUI
if not U then return end
local C=U.colors
local MAX_SEARCH_BYTES=96
local inflight,nextSend,serial=nil,0,P.TrackRequestSerial or 0
local function admin()
    local ply=LocalPlayer();return IsValid(ply) and (ply:IsAdmin() or ply:IsSuperAdmin())
end
local function editor() return P.GetPowerZoneEditorState and P.GetPowerZoneEditorState() end
local function status(state,message,color)
    state.message,state.color=message,color or C.muted
end
local function invalidate(state)
    state.edit=state.edit+1;state.token=nil;state.zone=nil;state.paths=nil
    state.previewAt=RealTime()+0.45
end
local function request(state,kind,extra)
    if inflight or RealTime()<nextSend or not admin() then return false end
    serial=serial%2147483646+1;P.TrackRequestSerial=serial
    local value=extra or {};value.kind=kind;value.request_id=serial
    value.revision=state.revision
    inflight={state=state,kind=kind,id=serial,time=RealTime(),edit=state.edit,query=state.query,path=state.filterPath}
    nextSend=RealTime()+0.35
    net.Start("atg_track_request");net.WriteString(util.TableToJSON(value));net.SendToServer()
    return true
end
local function validReply(raw)
    if type(raw)~="string" or #raw>48000 then return end
    local ok,value=pcall(util.JSONToTable,raw,false,true)
    if ok and type(value)=="table" and type(value.ok)=="boolean" and type(value.request_id)=="number" then return value end
end
net.Receive("atg_track_reply",function()
    local value=validReply(net.ReadString())
    local sent=inflight
    if not value or not sent or value.request_id~=sent.id or value.kind~=sent.kind then return end
    inflight=nil
    local s=sent.state
    if sent.kind=="commit" then
        notification.AddLegacy(tostring(value.message or "Нет результата сохранения."),value.ok and NOTIFY_GENERIC or NOTIFY_ERROR,6)
        if P.RequestPowerZones then P.RequestPowerZones(true) end
        if IsValid(s.frame) then
            s.saving=false;s.token=nil
            if value.ok then s.frame:Close()
            else status(s,value.message or "Не удалось сохранить участок.",C.red) end
        end
        return
    end
    if not IsValid(s.frame) then return end
    if not value.ok then
        s.token=nil;status(s,tostring(value.message or "Ошибка ответа сервера."),C.red);return
    end
    if sent.kind=="list" then
        if sent.query~=s.query or sent.path~=s.filterPath then s.listAt=RealTime()+0.1;return end
        if type(value.items)~="table" or #value.items>160 or type(value.total)~="number" then return end
        s.list:Clear()
        for _,item in ipairs(value.items) do
            if type(item)=="table" and P.ValidTrackSignalName(item.name) and type(item.path)=="number" and item.path%1==0 and item.path>=1 and item.path<=65535
                and type(item.x)=="number" and item.x==item.x and item.x>=0 and item.x<=1000000 then
                local row=s.list:AddLine(item.name,tostring(item.path),string.format("%.1f м",item.x));row.Signal=item
                for _,cell in ipairs(row.Columns or {}) do cell:SetFont("ATG.Zone.Text");cell:SetTextColor(C.text) end
            end
        end
        U.text(s.found,value.limited and ("Показано 160 из "..value.total.." · уточните поиск") or ("Найдено: "..value.total))
        if not s.zone then status(s,value.total==0 and "Подходящих светофоров нет. Проверьте поиск и загрузку путевой схемы." or "Выберите светофор в списке для выделенной границы.") end
    elseif sent.kind=="preview" then
        if sent.edit~=s.edit then return end
        local zone=P.ValidatePowerZone(value.zone)
        if not zone or not zone.track or type(value.token)~="string" or #value.token~=64 or not value.token:match("^[a-f0-9]+$")
            or value.revision~=s.revision or type(value.paths)~="table" or #value.paths~=P.TrackPartCount(zone) then return end
        local paths={}
        local length=0
        for index,segment in ipairs(value.paths) do
            if type(segment)~="table" or #segment<2 or #segment>128 then return end
            local points={}
            for i,pos in ipairs(segment) do points[i]=P.ZonePoint(pos);if not points[i] then return end end
            paths[index]=points
            local track=P.TrackPart(zone,index)
            length=length+track.to-track.from
        end
        s.zone,s.token,s.paths=zone,value.token,paths;s.previewTime=RealTime()
        status(s,string.format("Отрезков: %d · %.1f м · границы проверены. Можно сохранить.",#paths,length),C.green)
    end
end)
local function drawScheme(s,w,h)
    draw.RoundedBox(6,0,0,w,h,C.bg)
    if not s.paths then draw.SimpleText("Здесь появится схема зоны","ATG.Zone.Small",w/2,h/2,C.muted,TEXT_ALIGN_CENTER,TEXT_ALIGN_CENTER);return end
    local lowX,lowY,highX,highY=math.huge,math.huge,-math.huge,-math.huge
    for _, points in ipairs(s.paths) do
        for _,pos in ipairs(points) do lowX=math.min(lowX,pos.x);highX=math.max(highX,pos.x);lowY=math.min(lowY,pos.y);highY=math.max(highY,pos.y) end
    end
    local scale=math.min((w-56)/math.max(1,highX-lowX),(h-46)/math.max(1,highY-lowY))
    local function xy(pos) return w/2+(pos.x-(lowX+highX)/2)*scale,h/2-(pos.y-(lowY+highY)/2)*scale end
    for index, points in ipairs(s.paths) do
        local color=index==s.partIndex and C.blue or C.green
        surface.SetDrawColor(color)
        for i=2,#points do local x,y=xy(points[i-1]);local a,b=xy(points[i]);surface.DrawLine(x,y,a,b) end
        for _,pos in ipairs({points[1],points[#points]}) do
            local x,y=xy(pos);draw.RoundedBox(4,x-3,y-3,6,6,color)
        end
    end
    draw.SimpleText("Вид сверху · синий — выбранный отрезок","ATG.Zone.Small",10,6,C.muted)
end
function P.OpenSignalZones(zone)
    if not admin() then return end
    if IsValid(P.SignalZoneFrame) then P.SignalZoneFrame:MakePopup();return end
    if zone and not zone.track then return end
    local snapshot=editor()
    if not snapshot or snapshot.revision<1 or snapshot.read_only or snapshot.stale then
        notification.AddLegacy("Дождитесь актуального списка зон.",NOTIFY_ERROR,5);return
    end
    local frame=vgui.Create("DFrame");P.SignalZoneFrame=frame
    frame:SetSize(math.min(840,ScrW()-32),math.min(790,ScrH()-40));frame:SetMinWidth(640);frame:SetMinHeight(600)
    frame:SetSizable(true);frame:Center();frame:SetTitle(zone and "ATG · Границы путевого участка" or "ATG · Новый участок по светофорам")
    frame:SetDeleteOnClose(true);frame:DockPadding(16,36,16,14);frame:MakePopup()
    frame.Paint=function(_,w,h)draw.RoundedBox(8,0,0,w,h,C.panel)end
    local s={frame=frame,id=zone and zone.id,revision=snapshot.revision,edit=0,target="start_signal",query="",listAt=RealTime(),message="Загрузка светофоров…"}
    frame.TrackState=s
    frame.OnRemove=function()
        -- A closed editor no longer needs its read. Keep writes serialized
        -- until their acknowledgement or timeout, even if the window closed.
        if inflight and inflight.state==s and inflight.kind~="commit" then
            inflight=nil
        end
    end
    s.parts={{}}
    if zone then
        for index=1,P.TrackPartCount(zone) do
            local part=P.TrackPart(zone,index)
            s.parts[index]={path=part.path,start_signal=part.start_signal,end_signal=part.end_signal,
                start_x=part.min and part.from or nil,end_x=part.max and part.to or nil}
        end
    end
    s.partIndex=1
    local function loadPart()
        local part=s.parts[s.partIndex]
        s.start_signal,s.end_signal=part.start_signal,part.end_signal
        s.startPath,s.filterPath,s.target=part.path,nil,"start_signal"
        s.listAt=RealTime()+0.05
    end
    loadPart()
    local title=U.label(frame,"Участок по светофорам","Heading",C.blue);title:Dock(TOP);title:SetTall(25)
    local help=U.label(frame,"Выберите две границы для каждого отрезка. Отрезки одной зоны питаются и отключаются вместе.","Small",C.muted)
    help:Dock(TOP);help:SetTall(38);help:SetWrap(true)
    local nameRow=vgui.Create("DPanel",frame);nameRow:Dock(TOP);nameRow:SetTall(32);nameRow:DockMargin(0,0,0,10);nameRow.Paint=function()end
    local nameLabel=U.label(nameRow,"Название зоны","Text",C.muted);nameLabel:Dock(LEFT);nameLabel:SetWide(135)
    local name=vgui.Create("DTextEntry",nameRow);name:Dock(FILL);U.styleEntry(name);name:SetPlaceholderText("Например, Линия · первый путь")
    name:SetValue(zone and zone.name or "");name:SetEnabled(not zone);s.name=name
    name.OnChange=function() invalidate(s) end
    local partRow=vgui.Create("DPanel",frame)
    partRow:Dock(TOP);partRow:SetTall(30);partRow:DockMargin(0,0,0,7);partRow.Paint=function()end
    local partPicker=vgui.Create("DComboBox",partRow)
    local function showParts()
        partPicker:Clear()
        for i,part in ipairs(s.parts) do
            local label="Отрезок "..i..(part.path and (" · путь "..part.path) or " · без границ")
            partPicker:AddChoice(label,i)
            if i==s.partIndex then partPicker:SetValue(label) end
        end
    end
    local removePart=U.button(partRow,"Убрать",function()
        if s.saving or #s.parts<=1 then return end
        table.remove(s.parts,s.partIndex);s.partIndex=math.min(s.partIndex,#s.parts)
        loadPart();showParts();invalidate(s)
    end,C.muted)
    removePart:Dock(RIGHT);removePart:SetWide(85);removePart:DockMargin(6,0,0,0)
    local addPart=U.button(partRow,"Добавить отрезок",function()
        if s.saving or #s.parts>=P.TrackPartLimit then return end
        s.parts[#s.parts+1]={};s.partIndex=#s.parts
        loadPart();showParts();invalidate(s)
    end,C.blue)
    addPart:Dock(RIGHT);addPart:SetWide(150);addPart:DockMargin(6,0,0,0)
    partPicker:Dock(FILL)
    partPicker.OnSelect=function(_,_,_,index)
        if not s.saving and s.parts[index] then s.partIndex=index;loadPart() end
    end
    showParts()
    local endpoints=vgui.Create("DPanel",frame);endpoints:Dock(TOP);endpoints:SetTall(52);endpoints:DockMargin(0,0,0,8);endpoints.Paint=function()end
    local sides={}
    for i,key in ipairs({"start_signal","end_signal"}) do
        local target=key
        local item=U.button(endpoints,"",function()
            if s.saving then return end
            s.target=target;s.filterPath=target=="end_signal" and s.startPath or nil;s.listAt=RealTime()+0.05
        end,C.blue)
        sides[i]=item
        item.Paint=function(self,w,h)
            draw.RoundedBox(5,0,0,w,h,s.target==target and C.line or C.raised)
            draw.SimpleText(i==1 and "НАЧАЛО" or "КОНЕЦ","ATG.Zone.Small",10,6,s.target==target and C.blue or C.muted)
            draw.SimpleText(s[target] or "Нажмите и выберите в списке","ATG.Zone.Text",10,28,C.text)
        end
    end
    endpoints.PerformLayout=function(_,w,h) for i,item in ipairs(sides) do item:SetPos((i-1)*(w+8)/2,0);item:SetSize((w-8)/2,h) end end
    local searchRow=vgui.Create("DPanel",frame);searchRow:Dock(TOP);searchRow:SetTall(32);searchRow:DockMargin(0,0,0,5);searchRow.Paint=function()end
    local reload=U.button(searchRow,"Обновить",function()
        if s.saving then return end
        local latest=editor();if latest then s.revision=latest.revision end
        invalidate(s);s.listAt=RealTime();status(s,"Обновление списка и проверка границ…")
        P.RequestPowerZones(true)
    end,C.muted);reload:Dock(RIGHT);reload:SetWide(110);reload:DockMargin(8,0,0,0);s.reload=reload
    local clear=U.button(searchRow,"Сбросить границы",function()
        if s.saving then return end
        s.parts[s.partIndex]={};loadPart();showParts()
        invalidate(s);s.listAt=RealTime();status(s,"Выберите новое начало и конец отрезка.")
    end,C.muted);clear:Dock(RIGHT);clear:SetWide(155);clear:DockMargin(8,0,0,0);s.clear=clear
    local search=vgui.Create("DTextEntry",searchRow);search:Dock(FILL);U.styleEntry(search);search:SetPlaceholderText("Найти светофор по имени…")
    search.OnChange=function()s.query=search:GetValue();s.listAt=RealTime()+0.45 end;s.search=search
    s.found=U.label(frame,"Загрузка…","Small",C.muted);s.found:Dock(TOP);s.found:SetTall(22)
    local footer=vgui.Create("DPanel",frame);footer:Dock(BOTTOM);footer:SetTall(105);footer:DockMargin(0,8,0,0);footer.Paint=function()end
    local note=U.label(footer,"Границы питания назначаете вы: они могут отличаться от блок-участков сигнализации.","Small",C.muted)
    note:Dock(TOP);note:SetTall(28);note:SetWrap(true)
    local message=U.label(footer,"","Small",C.muted);message:Dock(TOP);message:SetTall(38);message:SetWrap(true)
    local apply=U.button(footer,zone and "Сохранить границы" or "Создать участок",function()
        if not s.token or s.saving then return end
        local latest=editor()
        if not latest or latest.revision~=s.revision or latest.read_only or latest.stale then s.token=nil;status(s,"Зоны изменились. Нажмите «Обновить».",C.amber);return end
        if request(s,"commit",{token=s.token}) then s.saving=true;status(s,"Сохранение участка на сервере…",C.blue) end
    end,C.blue,true);apply:Dock(RIGHT);apply:SetWide(190);s.apply=apply
    local cancel=U.button(footer,"Закрыть",function()if not s.saving then frame:Close()end end,C.muted);cancel:Dock(LEFT);cancel:SetWide(110);s.cancel=cancel
    local scheme=vgui.Create("DPanel",frame);scheme:Dock(BOTTOM);scheme:SetTall(120);scheme:DockMargin(0,8,0,0)
    scheme.Paint=function(_,w,h)drawScheme(s,w,h)end;s.scheme=scheme
    local list=vgui.Create("DListView",frame);list:Dock(FILL);list:SetMultiSelect(false);list:SetDataHeight(28);list:SetHeaderHeight(25);s.list=list
    list.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.bg)end
    for _,item in ipairs({{"Светофор"},{"Путь",65},{"Координата",100}}) do
        local column=list:AddColumn(item[1]);if item[2] then column:SetFixedWidth(item[2]) end
        if IsValid(column.Header) then column.Header:SetTextColor(C.muted);column.Header:SetFont("ATG.Zone.Small");column.Header.Paint=function(_,w,h)draw.RoundedBox(0,0,0,w,h,C.raised)end end
    end
    list.OnRowSelected=function(_,_,row)
        if s.saving or not row.Signal then return end
        local item=row.Signal
        if s.target=="end_signal" and s.startPath and item.path~=s.startPath then return end
        local part=s.parts[s.partIndex]
        s[s.target]=item.name
        part[s.target]=item.name
        if s.target=="start_signal" then
            if s.startPath~=item.path then s.end_signal=nil;part.end_signal=nil;part.end_x=nil end
            part.path,part.start_x=item.path,item.x
            s.startPath=item.path;s.filterPath=item.path;s.target="end_signal";s.listAt=RealTime()+0.1
        else part.end_x=item.x end
        showParts();invalidate(s);status(s,"Проверка выбранного участка…",C.blue)
    end
    if zone then invalidate(s) end
    frame.Think=function()
        local current=editor()
        if not admin() then frame:Close();return end
        if not s.saving and P.RequestPowerZones and RealTime()>=(s.nextZonePoll or 0) then
            s.nextZonePoll=RealTime()+3
            P.RequestPowerZones()
        end
        if inflight and RealTime()-inflight.time>15 then
            local lost=inflight;inflight=nil
            if lost.state==s then s.saving=false;s.token=nil;status(s,lost.kind=="commit" and "Ответ о сохранении не получен. Закройте окно и проверьте список зон перед повтором." or "Сервер не ответил. Нажмите «Обновить».",C.amber) end
        end
        if current and current.revision~=s.revision and not s.saving then s.token=nil;status(s,"Зоны изменены. Нажмите «Обновить» для новой проверки.",C.amber) end
        if s.token and RealTime()-s.previewTime>75 then invalidate(s) end
        if not s.saving and not inflight and RealTime()>=nextSend then
            if s.listAt and RealTime()>=s.listAt then
                if #s.query>MAX_SEARCH_BYTES then
                    s.listAt=nil
                    s.list:Clear()
                    U.text(s.found,"Сократите запрос до "..MAX_SEARCH_BYTES.." байт.")
                elseif request(s,"list",{query=s.query,path=s.filterPath}) then
                    s.listAt=nil
                end
            elseif s.previewAt and RealTime()>=s.previewAt then
                local missing
                for i,part in ipairs(s.parts) do
                    if not part.start_signal or not part.end_signal then missing=i;break end
                end
                if missing then
                    s.previewAt=nil;status(s,"Выберите обе границы отрезка "..missing..".")
                elseif current and current.revision==s.revision and not current.read_only and not current.stale then
                    local value,err=P.ValidatePowerZoneName(name:GetValue())
                    if not value then s.previewAt=nil;status(s,err,C.amber)
                    elseif request(s,"preview",{id=s.id,name=value,parts=s.parts})then
                        s.previewAt=nil;status(s,"Проверка пути и пересечений…",C.blue)
                    end
                elseif current and current.revision==s.revision then
                    status(s,"Ожидание актуального списка зон. Предпросмотр продолжится после ответа сервера.",C.amber)
                end
            end
        end
        U.enabled(apply,s.token and not s.saving and not inflight and current and current.revision==s.revision and not current.read_only and not current.stale)
        for _,control in ipairs({name,search,clear,reload,list,cancel,sides[1],sides[2]}) do U.enabled(control,not s.saving and (control~=name or not zone)) end
        U.enabled(partPicker,not s.saving)
        U.enabled(addPart,not s.saving and #s.parts<P.TrackPartLimit)
        U.enabled(removePart,not s.saving and #s.parts>1)
        U.text(message,s.message);message:SetTextColor(s.color or C.muted)
        local height=frame:GetTall()<680 and 76 or 120;if scheme:GetTall()~=height then scheme:SetTall(height)end
    end
    frame:Think()
    return frame
end
concommand.Add("atg_signal_zones",function()
    if not admin() then return end
    P.OpenZones()
    local current=editor()
    if current and current.revision>0 and not current.read_only then P.OpenSignalZones()
    else P.SignalZoneOpenQueued=true end
end)
