if not CLIENT then return end
local P=PanMetroPower
if IsValid(P.ZoneEditorFrame) then P.ZoneEditorFrame:Remove() end
local C={bg=Color(7,15,23),panel=Color(12,26,39),raised=Color(17,37,54),line=Color(34,59,79),
    text=Color(231,238,246),muted=Color(149,169,189),blue=Color(36,166,255),green=Color(57,223,169),
    amber=Color(255,197,95),red=Color(248,113,113)}
for _,font in ipairs({{"Title",24,700},{"Heading",17,700},{"Text",14,400},{"Small",12,400},{"Value",21,600}}) do
    surface.CreateFont("ATG.Zone."..font[1],{font="Tahoma",size=font[2],weight=font[3],extended=true})
end
local data={revision=0,zones={},read_only=false}
local frame,selected,draft,draftRevision,pending
local dirty,editSerial=false,0
local draftValidation
local fields,renderBounds={},{}
local lastReceived,nextRequest,serial=-math.huge,0,P.ZoneRequestSerial or 0
local receiveError,inlineError,toast,toastUntil=false,nil,nil,0
local refresh,writeFields,updateState,openTool,setPage,newZoneDialog,boundsDialog
local function admin()
    local ply=LocalPlayer()
    return IsValid(ply) and (ply:IsAdmin() or ply:IsSuperAdmin())
end
local function fresh()return data.revision>0 and not receiveError and RealTime()-lastReceived<=9 end
function P.GetPowerZoneEditorState() return {revision=data.revision,read_only=data.read_only,stale=not fresh()} end
local function mapName()return game.GetMap():lower():gsub("[^a-z0-9_%-]","_")end
local function notice(ok,message)
    toast,toastUntil=tostring(message),RealTime()+5
    notification.AddLegacy(toast,ok and NOTIFY_GENERIC or NOTIFY_ERROR,6)
end
local function text(panel,value)
    value=tostring(value or "")
    if panel.ZoneText~=value then panel:SetText(value);panel.ZoneText=value end
end
local function enabled(panel,value)
    value=value and true or false
    if panel.ZoneEnabled~=value then panel:SetEnabled(value);panel.ZoneEnabled=value end
end
local function label(parent,value,font,color)
    local item=vgui.Create("DLabel",parent)
    item:SetFont("ATG.Zone."..(font or "Text"));item:SetTextColor(color or C.text);text(item,value)
    return item
end
local releaseColors,releaseNames,releaseLegend={},{},{}
for _,kind in ipairs(P.ReleaseKinds) do
    releaseColors[kind.id]=Color(unpack(kind.rgb))
    releaseNames[kind.id]=kind.name
    releaseLegend[#releaseLegend+1]=kind.colorName.." — "..kind.name
end
local legend=table.concat(releaseLegend,"\n")

function P.MakeVersionBadge(parent,font)
    local badge=vgui.Create("DPanel",parent)
    function badge:SetRelease(version,kind)
        version=type(version)=="string" and #version<=32 and version:match("^%d+%.%d+%.%d+[%w%.%-]*$") and version or P.Version
        if kind==nil and version==P.Version then kind=P.ReleaseKind end
        if self.Version==version and self.ReleaseKind==kind then return end
        self.Version,self.ReleaseKind=version,kind
        self.Caption="v"..version
        self.Dot=releaseColors[kind]
        surface.SetFont(font)
        self.TextWidth=surface.GetTextSize(self.Caption)
        self:SetWide(self.TextWidth+(self.Dot and 19 or 7))
        self:SetTooltip((self.Dot and self.Caption.." · "..releaseNames[kind].."\n\n" or "")..legend)
    end
    badge.Paint=function(self,_,h)
        draw.SimpleText(self.Caption,font,0,h/2,C.muted,TEXT_ALIGN_LEFT,TEXT_ALIGN_CENTER)
        if self.Dot then draw.RoundedBox(5,self.TextWidth+5,math.floor((h-10)/2),10,10,self.Dot) end
    end
    badge:SetRelease(P.Version,P.ReleaseKind)
    return badge
end

local function box(parent)
    local panel=vgui.Create("DPanel",parent)
    panel.Paint=function(_,w,h)draw.RoundedBox(6,0,0,w,h,C.panel)end
    return panel
end
local function button(parent,value,callback,color,primary)
    local item=vgui.Create("DButton",parent)
    item:SetFont("ATG.Zone.Text");item:SetTextColor(C.text);item:SetText(value);item:SetTall(34)
    item.Paint=function(self,w,h)
        local background=self:IsEnabled() and (primary and C.line or self:IsHovered() and C.line or C.raised) or C.panel
        draw.RoundedBox(5,0,0,w,h,background)
        draw.RoundedBox(2,0,6,3,h-12,self:IsEnabled() and (color or C.blue) or C.line)
    end
    item.DoClick=callback;return item
end
local function styleEntry(entry,numeric)
    entry:SetFont("ATG.Zone."..(numeric and "Value" or "Text"));entry:SetTextColor(C.text)
    entry.Paint=function(self,w,h)
        local border=self.ZoneError and C.red or self:HasFocus() and C.blue or C.line
        draw.RoundedBox(5,0,0,w,h,border);draw.RoundedBox(4,1,1,w-2,h-2,C.bg)
        local placeholder=self.GetPlaceholderText and self:GetPlaceholderText()
        if not numeric and self:GetValue()=="" and not self:HasFocus() and placeholder then
            draw.SimpleText(placeholder,"ATG.Zone.Text",5,h/2,C.muted,TEXT_ALIGN_LEFT,TEXT_ALIGN_CENTER)
        else self:DrawTextEntryText(C.text,C.blue,C.text)end
    end
    for _,name in ipairs({"Up","Down"}) do
        local part=entry[name]
        if IsValid(part) then
            local arrow=name=="Up" and "+" or "−"
            part.Paint=function(self,w,h)
                draw.RoundedBox(2,0,0,w,h,self:IsHovered() and C.line or C.raised)
                draw.SimpleText(arrow,"ATG.Zone.Small",w/2,h/2,C.muted,TEXT_ALIGN_CENTER,TEXT_ALIGN_CENTER)
            end
        end
    end
end
local function styleScroll(scroll)
    local bar=scroll:GetVBar();bar:SetWide(8);bar.Paint=function()end
    bar.btnUp.Paint=function()end;bar.btnDown.Paint=function()end
    bar.btnGrip.Paint=function(_,w,h)draw.RoundedBox(4,1,0,w-2,h,C.line)end
end
local function current()
    for _,zone in ipairs(data.zones)do if zone.id==selected then return zone end end
end
local function validateCandidate(candidate)
    if not candidate then return nil,"Выберите зону в списке." end
    local copy=table.Copy(candidate)
    for _,key in ipairs(P.ZoneSettings)do
        local value=copy.settings[key]
        if value~=nil then
            value=tonumber(value)
            if not value or value~=value or math.abs(value)==math.huge then return nil,"Параметры питания должны быть числами." end
            copy.settings[key]=value
        end
    end
    local valid,err=P.ValidatePowerZone(copy)
    if not valid then return nil,err end
    for _,zone in ipairs(data.zones)do
        if zone.id~=valid.id then
            if zone.name==valid.name then return nil,"Зона с таким названием уже существует." end
            if P.ZonesOverlap(zone,valid)then return nil,"Пересечение с зоной «"..zone.name.."»." end
        end
    end
    return valid
end
local function validDraft()
    if not draftValidation or draftValidation.draft~=draft or draftValidation.serial~=editSerial or draftValidation.layout~=data.zones then
        local valid,err=validateCandidate(draft)
        draftValidation={draft=draft,serial=editSerial,layout=data.zones,valid=valid,error=err}
    end
    return draftValidation.valid,draftValidation.error
end
local function changed(key,value)
    if not IsValid(frame) or frame.Loading or not draft then return end
    if key=="name" or key=="powered" then draft[key]=value else draft.settings[key]=value end
    dirty=true;editSerial=editSerial+1
    local _,err=validDraft();inlineError=err
    if updateState then updateState()end
end
local function loadDraft()
    local zone=current()
    draft=zone and table.Copy(zone) or nil;draftRevision=data.revision
    dirty=false;inlineError=nil;editSerial=editSerial+1
    if writeFields then writeFields()end
end
local function resolveAcknowledgement()
    if not pending or not pending.targetRevision or data.revision<pending.targetRevision then return end
    local completed=pending;pending=nil
    if completed.zoneID~=selected then return end
    if completed.serial==editSerial then
        dirty=false;P.ZoneEditorDraft=nil;loadDraft()
    else
        -- Edits typed after Save belong to a new draft. Rebase only to our own
        -- acknowledged revision; a later foreign revision must remain stale.
        draftRevision=completed.targetRevision;dirty=true
    end
end
local cyrillic={['А']='а',['Б']='б',['В']='в',['Г']='г',['Д']='д',['Е']='е',['Ё']='ё',['Ж']='ж',['З']='з',
    ['И']='и',['Й']='й',['К']='к',['Л']='л',['М']='м',['Н']='н',['О']='о',['П']='п',['Р']='р',['С']='с',
    ['Т']='т',['У']='у',['Ф']='ф',['Х']='х',['Ц']='ц',['Ч']='ч',['Ш']='ш',['Щ']='щ',['Ъ']='ъ',['Ы']='ы',
    ['Ь']='ь',['Э']='э',['Ю']='ю',['Я']='я',['І']='і',['Ї']='ї',['Є']='є',['Ґ']='ґ'}
local function searchKey(value)
    local latin=value:gsub("[A-Z]",function(char)return string.char(char:byte()+32)end)
    return latin:gsub("[\192-\244][\128-\191]*",cyrillic)
end
function P.RequestPowerZones(force)
    if not admin() or RealTime()<nextRequest then return end
    nextRequest=RealTime()+(force and .5 or 1)
    net.Start("atg_zones_request");net.SendToServer()
end
local function readPacket(limit)
    local raw=net.ReadString()
    if #raw>limit then return end
    local ok,value=pcall(util.JSONToTable,raw,false,true)
    if ok and type(value)=="table" then return value end
end
net.Receive("atg_zones_data",function()
    if not admin() then return end
    local packet=readPacket(65536)
    if not packet or type(packet.revision)~="number" or packet.revision%1~=0 or packet.revision<1
        or packet.revision>2147483647 or type(packet.read_only)~="boolean" or packet.map~=mapName() then
        receiveError=true;return
    end
    if packet.active~=nil and type(packet.active)~="boolean" or packet.reason~=nil and (type(packet.reason)~="string" or #packet.reason>700)then receiveError=true;return end
    local zones=P.ValidatePowerZones(packet.zones)
    if not zones then receiveError=true;return end
    if packet.revision<data.revision then return end
    local trackStatus={}
    if type(packet.track_status)=="table" then
        for _,zone in ipairs(zones)do
            local item=packet.track_status[tostring(zone.id)]
            if zone.track and type(item)=="table" and type(item.ok)=="boolean" and (item.reason==nil or type(item.reason)=="string" and #item.reason<=512)then
                trackStatus[tostring(zone.id)]={ok=item.ok,reason=item.reason}
            end
        end
    end
    data={revision=packet.revision,zones=zones,read_only=packet.read_only,active=packet.active,reason=packet.reason,track_status=trackStatus}
    receiveError=false;lastReceived=RealTime();P.ClientPowerZones=zones
    local bounds={}
    for _,zone in ipairs(zones)do
        local old=renderBounds[zone.id]
        if old and old.low.x==zone.min.x and old.low.y==zone.min.y and old.low.z==zone.min.z
            and old.high.x==zone.max.x and old.high.y==zone.max.y and old.high.z==zone.max.z then bounds[zone.id]=old
        else bounds[zone.id]={low=Vector(zone.min.x,zone.min.y,zone.min.z),high=Vector(zone.max.x,zone.max.y,zone.max.z)} end
    end
    renderBounds=bounds
    resolveAcknowledgement()
    if refresh then refresh()end
    if P.SignalZoneOpenQueued and P.OpenSignalZones then P.SignalZoneOpenQueued=nil;P.OpenSignalZones()end
end)
net.Receive("atg_zones_reply",function()
    local reply=readPacket(4096)
    if not reply or type(reply.ok)~="boolean" or type(reply.message)~="string" then return end
    notice(reply.ok,reply.message)
    if pending and reply.request_id==pending.id then
        if reply.ok then
            local revision=reply.revision or pending.revision+1
            if type(revision)~="number" or revision%1~=0 or revision<1 or revision>2147483647 then return end
            pending.targetRevision=revision;resolveAcknowledgement();P.RequestPowerZones(true)
        else pending=nil end
        if refresh then refresh()end
    end
end)
net.Receive("atg_zone_tool",function()
    local state=readPacket(1024)
    if not state then return end
    if state.corner and not P.ZonePoint(state.corner)then return end
    if state.edit_id~=nil and (type(state.edit_id)~="number" or state.edit_id<1 or state.edit_id>2147483646 or state.edit_id%1~=0)then return end
    if state.edit_name~=nil and (type(state.edit_name)~="string" or #state.edit_name>96)then return end
    if state.new_name~=nil and not P.ValidatePowerZoneName(state.new_name)then return end
    if state.height~=nil and (type(state.height)~="number" or state.height~=state.height or state.height<64 or state.height>2048)then return end
    P.ZoneToolSelection=state
end)
local function send(kind,zone)
    if pending or not admin() or not selected then return end
    if not fresh()then notice(false,"Нет свежего ответа сервера. Обновите список зон.");return end
    if draftRevision~=data.revision or data.read_only then return end
    serial=serial%2147483646+1;P.ZoneRequestSerial=serial
    pending={id=serial,time=RealTime(),serial=editSerial,zoneID=selected,revision=draftRevision}
    net.Start("atg_zones_action")
    net.WriteString(util.TableToJSON({kind=kind,id=selected,zone=zone,revision=draftRevision,request_id=serial}))
    net.SendToServer()
end
local function track(dialog)
    if IsValid(frame) and IsValid(dialog)then frame.ZoneDialogs[#frame.ZoneDialogs+1]=dialog end
    return dialog
end
local function confirmDiscard(callback,purpose)
    if not dirty then callback();return end
    local owner=frame
    track(Derma_Query("Есть несохранённые правки. Отменить их и "..(purpose or "перейти к разметке").."?","Переход из редактора",
        "Перейти",function()if IsValid(owner) and frame==owner then loadDraft();callback()end end,"Остаться",function()end))
end
openTool=function(kind)
    if pending or not fresh() or data.read_only or not admin() then return end
    if kind=="new" then confirmDiscard(newZoneDialog);return end
    if kind=="edit" and current() and current().track then
        confirmDiscard(function()if P.OpenSignalZones then track(P.OpenSignalZones(table.Copy(current())))end end,"выбрать светофоры")
        return
    end
    local id=kind=="edit" and selected or nil
    if kind=="edit" and not id then return end
    confirmDiscard(function()
        net.Start("atg_zones_tool_request");net.WriteString(util.TableToJSON({kind=kind,id=id,revision=data.revision}));net.SendToServer()
        RunConsoleCommand("gmod_tool","atg_power_zone");RunConsoleCommand("use","gmod_tool")
        if IsValid(frame)then frame:Close()end
    end)
end
local function modal(title,width,height)
    local dialog=track(vgui.Create("DFrame"))
    dialog:SetSize(math.min(width,ScrW()-32),math.min(height,ScrH()-40));dialog:Center()
    dialog:SetTitle(title);dialog:SetDeleteOnClose(true);dialog:DockPadding(16,38,16,14);dialog:MakePopup()
    dialog.Paint=function(_,w,h)draw.RoundedBox(8,0,0,w,h,C.bg)end
    return dialog
end
newZoneDialog=function()
    local owner=frame
    if not IsValid(owner) then return end
    if IsValid(owner.NewZoneDialog)then owner.NewZoneDialog:MakePopup();return end
    local dialog=modal("ATG · Подготовка новой зоны",480,352);owner.NewZoneDialog=dialog
    local names={};for _,zone in ipairs(data.zones)do names[zone.name]=true end
    local suggestion="Депо";local suffix=2
    while names[suggestion]do suggestion="Депо "..suffix;suffix=suffix+1 end
    -- Native focus can reorder sibling docked text entries. Keep both inputs
    -- in an explicitly laid-out form so the focused name stays under its label.
    local form=vgui.Create("DPanel",dialog);form:Dock(TOP);form:SetTall(210);form.Paint=function()end
    local intro=label(form,"Задайте участок перед разметкой","Heading",C.blue);intro:SetPos(0,0);intro:SetTall(28)
    local nameLabel=label(form,"Уникальное название","Text",C.muted);nameLabel:SetPos(0,31);nameLabel:SetTall(20)
    local name=vgui.Create("DTextEntry",form);name:SetPos(0,53);name:SetTall(34);styleEntry(name);name:SetValue(suggestion)
    dialog.NameEntry=name
    local heightLabel=label(form,"Высота над полом, единиц карты","Text",C.muted);heightLabel:SetPos(0,97);heightLabel:SetTall(20)
    local height=vgui.Create("DNumberWang",form);height:SetPos(0,119);height:SetTall(34)
    height:SetMinMax(64,2048);height:SetDecimals(0);styleEntry(height,true);height:SetValue(512);dialog.HeightEntry=height
    local hint=label(form,"Далее отметьте два угла в мире. На этом шаге зона ещё не создаётся.","Small",C.muted)
    hint:SetPos(0,162);hint:SetTall(42);hint:SetWrap(true)
    form.PerformLayout=function(_,w)for _,control in ipairs({intro,nameLabel,name,heightLabel,height,hint})do control:SetWide(w)end end
    local footer=box(dialog);footer:Dock(BOTTOM);footer:SetTall(72);footer:DockPadding(8,4,8,8)
    local status=label(footer,"","Small",C.muted);status:Dock(TOP);status:SetTall(24)
    local function check()
        if frame~=owner or not IsValid(owner) or not admin()then return nil,"Окно закрыто." end
        if pending or not fresh() or data.read_only then return nil,"Нет доступа к актуальному списку зон." end
        if #data.zones>=P.ZoneLimit then return nil,"Достигнут предел зон ("..P.ZoneLimit..")." end
        local value,err=P.ValidatePowerZoneName(name:GetValue());if not value then return nil,err end
        for _,zone in ipairs(data.zones)do if zone.name==value then return nil,"Это название уже занято." end end
        local h=tonumber(height:GetValue())
        if not h or h~=h or h<64 or h>2048 then return nil,"Высота: 64–2048 единиц." end
        return {kind="new",name=value,height=h,revision=data.revision}
    end
    dialog.Start=button(footer,"Перейти к разметке",function()
        local request=check();if not request then return end
        net.Start("atg_zones_tool_request");net.WriteString(util.TableToJSON(request));net.SendToServer()
        RunConsoleCommand("atg_power_zone_name",request.name);RunConsoleCommand("atg_power_zone_height",tostring(request.height))
        RunConsoleCommand("gmod_tool","atg_power_zone");RunConsoleCommand("use","gmod_tool")
        dialog:Close();if IsValid(owner)then owner:Close()end
    end,C.blue,true);dialog.Start:Dock(RIGHT);dialog.Start:SetWide(190)
    local cancel=button(footer,"Отмена",function()dialog:Close()end,C.muted);cancel:Dock(LEFT);cancel:SetWide(100)
    dialog.Think=function()
        local request,err=check();text(status,err or "Название свободно · ЛКМ — два угла")
        status:SetTextColor(request and C.green or C.amber);enabled(dialog.Start,request~=nil)
        name.ZoneError=not P.ValidatePowerZoneName(name:GetValue());height.ZoneError=tonumber(height:GetValue())==nil
    end
    dialog:Think();name:RequestFocus()
end
boundsDialog=function()
    if current() and current().track then return end
    local owner=frame
    if pending or not draft or not fresh() or data.read_only or not admin() or not IsValid(owner)then return end
    if IsValid(owner.BoundsDialog)then owner.BoundsDialog:MakePopup();return end
    local candidate=table.Copy(draft);local originalSerial,id=editSerial,selected
    local coordinateSerial,checkedSerial,checkedLayout=0,nil,nil
    local checkedValue,checkedError
    local dialog=modal("ATG · Точные границы участка",580,404);owner.BoundsDialog=dialog;dialog.Fields={}
    local title=label(dialog,"Координаты двух противоположных углов","Heading",C.blue);title:Dock(TOP);title:SetTall(26)
    for _,side in ipairs({"min","max"})do
        local caption=label(dialog,side=="min" and "Первый угол · минимум X / Y / Z" or "Второй угол · максимум X / Y / Z","Small",C.muted)
        caption:Dock(TOP);caption:SetTall(23)
        local row=vgui.Create("DPanel",dialog);row:Dock(TOP);row:SetTall(40);row:DockMargin(0,0,0,8);row.Paint=function()end
        local entries={}
        for _,axis in ipairs({"x","y","z"})do
            local entry=vgui.Create("DNumberWang",row);entry:SetMinMax(-32768,32768);entry:SetDecimals(2);entry:SetInterval(1)
            styleEntry(entry,true);entry:SetValue(candidate[side][axis]);entry:SetTooltip(string.upper(axis).." · единицы карты")
            local corner,coordinate=side,axis
            entry.OnValueChanged=function(_,value)candidate[corner][coordinate]=tonumber(value);coordinateSerial=coordinateSerial+1 end
            entries[#entries+1]=entry;dialog.Fields[side.."_"..axis]=entry
        end
        row.PerformLayout=function(_,w,h)
            local width=(w-16)/3
            for i,entry in ipairs(entries)do entry:SetPos((i-1)*(width+8),0);entry:SetSize(width,h)end
        end
    end
    local hint=label(dialog,"Границы не должны пересекать другие зоны. Минимальный размер — 16 по каждой оси. «В черновик» подготовит правки; примените их кнопкой «Сохранить зону».","Text",C.muted)
    hint:Dock(TOP);hint:SetTall(62);hint:SetWrap(true)
    local footer=box(dialog);footer:Dock(BOTTOM);footer:SetTall(78);footer:DockPadding(8,4,8,8)
    local status=label(footer,"","Small",C.muted);status:Dock(TOP);status:SetTall(30);status:SetWrap(true)
    local function check()
        if frame~=owner or not IsValid(owner) or selected~=id or editSerial~=originalSerial then return nil,"Настройки изменились. Откройте координаты заново." end
        if pending or not admin() or not fresh() or data.read_only then return nil,"Нет доступа к актуальному списку зон." end
        if draftRevision~=data.revision then return nil,"Зоны изменены. Загрузите актуальные настройки." end
        if checkedSerial~=coordinateSerial or checkedLayout~=data.zones then
            checkedValue,checkedError=validateCandidate(candidate);checkedSerial,checkedLayout=coordinateSerial,data.zones
        end
        return checkedValue,checkedError
    end
    dialog.Apply=button(footer,"В черновик",function()
        local valid=check();if not valid then return end
        draft=valid;dirty=true;editSerial=editSerial+1;inlineError=nil
        dialog:Close();writeFields();refresh()
    end,C.blue,true);dialog.Apply:Dock(RIGHT);dialog.Apply:SetWide(170)
    local cancel=button(footer,"Отмена",function()dialog:Close()end,C.muted);cancel:Dock(LEFT);cancel:SetWide(100)
    dialog.Think=function()
        local valid,err=check();enabled(dialog.Apply,valid~=nil)
        text(status,err or string.format("Объём: %.2f × %.2f × %.2f",candidate.max.x-candidate.min.x,candidate.max.y-candidate.min.y,candidate.max.z-candidate.min.z))
        status:SetTextColor(valid and C.green or C.amber)
    end
    dialog:Think()
end
local function choose(id)
    if pending or id==selected then return end
    local owner=frame
    local function apply()selected=id;loadDraft();refresh()end
    if dirty then
        track(Derma_Query("Отменить несохранённые правки и выбрать другую зону?","Выбор участка",
            "Отменить правки",function()if frame==owner and IsValid(owner)then apply()end end,
            "Остаться",function()if frame==owner and IsValid(owner)then refresh()end end))
    else apply()end
end
writeFields=function()
    if not IsValid(frame)then return end
    frame.Loading=true
    fields.name:SetValue(draft and draft.name or "")
    fields.powered:SetValue(draft and draft.powered and 1 or 0)
    for _,key in ipairs(P.ZoneSettings)do fields[key]:SetValue(draft and tonumber(draft.settings[key]) or P.Defaults[key])end
    frame.RailFields:SetVisible(draft~=nil and draft.track~=nil)
    frame.Loading=false
end
setPage=function(id)
    if not IsValid(frame)then return end
    frame.Page=id
    frame.Pages.power:SetVisible(id=="power");frame.Pages.bounds:SetVisible(id=="bounds")
end
refresh=function()
    if not IsValid(frame)then return end
    local query=searchKey(frame.Search:GetValue() or "")
    local visible,signature={},{}
    local powered=0
    for _,zone in ipairs(data.zones)do
        if zone.powered then powered=powered+1 end
        if query=="" or searchKey(zone.name):find(query,1,true)then
            visible[#visible+1]=zone;signature[#signature+1]=zone.id
        end
    end
    local stamp=table.concat(signature,":")
    if frame.ListSignature~=stamp then frame.List:Clear();frame.Rows={};frame.ListSignature=stamp end
    for i,zone in ipairs(visible)do
        local row=frame.Rows[zone.id]
        local values={zone.name,zone.powered and "Вкл." or "Выкл.",zone.settings.source_min.."–"..zone.settings.source_max}
        if not IsValid(row)then
            row=frame.List:AddLine(unpack(values));row.ZoneID=zone.id;frame.Rows[zone.id]=row
            row.Paint=function(self,w,h)
                if self.ZoneID==selected then
                    draw.RoundedBox(3,0,0,w,h,C.raised);draw.RoundedBox(1,0,5,3,h-10,C.blue)
                elseif self:IsHovered()then draw.RoundedBox(3,0,0,w,h,C.panel)end
            end
            for _,cell in ipairs(row.Columns or {})do cell:SetFont("ATG.Zone.Small");cell:SetTextColor(C.text)end
        end
        for column,value in ipairs(values)do if not row.ZoneValues or row.ZoneValues[column]~=value then row:SetColumnText(column,value)end end
        row.ZoneValues=values;row:SetSelected(zone.id==selected);row:SetTooltip(zone.name)
        if row.Columns[2]then row.Columns[2]:SetTextColor(zone.powered and C.green or C.red)end
    end
    text(frame.Count,(data.revision==0 and "—" or #data.zones).." / "..P.ZoneLimit)
    text(frame.OnCount,data.revision==0 and "Ожидание сервера" or data.active==false and "ATG выключен" or powered.." включено")
    frame.OnCount:SetTextColor(data.revision==0 and C.muted or data.active==false and C.amber or C.green);frame.OnCount:SetTooltip(data.reason or "Выключатели зон")
    text(frame.Found,"Показано: "..#visible.." из "..#data.zones)
    frame.List.EmptyText=data.revision==0 and "Ожидание ответа сервера…" or #data.zones==0 and "Создайте первую зону" or #visible==0 and "Ничего не найдено" or nil
    if data.revision>0 and selected and not current()then
        selected=nil;draft=nil;dirty=false;P.ZoneEditorDraft=nil;notice(false,"Выбранная зона удалена. Выберите другой участок.");writeFields()
    elseif not dirty and not pending and (draftRevision~=data.revision or (draft and draft.id or nil)~=selected)then loadDraft()end
    if updateState then updateState()end
end
updateState=function()
    if not IsValid(frame)then return end
    local zone=current()
    local stale=draftRevision~=data.revision
    local valid,err=validDraft();inlineError=dirty and err or nil
    local state,color
    if data.revision==0 then state,color="Подключение к серверу…",C.muted
    elseif data.read_only then state,color="Файл зон не загружен. Изменения заблокированы.",C.red
    elseif not fresh()then state,color="Нет свежих данных сервера. Нажмите «Обновить».",C.amber
    elseif pending then state,color=pending.targetRevision and "Настройки приняты. Получение актуального списка…" or "Сохранение на сервере…",C.blue
    elseif inlineError then state,color=inlineError,C.red
    elseif stale and zone then state,color="Зоны изменены другим администратором. Загрузите актуальные настройки.",C.amber
    elseif dirty then state,color="Есть несохранённые правки. Они ещё не влияют на питание.",C.amber
    elseif data.active==false then state,color="ATG выключен. Зоны будут применены после включения системы.",C.amber
    elseif toast and RealTime()<toastUntil then state,color=toast,C.green
    else state,color=zone and "Настройки сохранены на сервере." or "Выберите зону или создайте новую.",C.muted end
    text(frame.Status,state);frame.Status:SetTextColor(color)
    local writable=zone~=nil and not data.read_only
    for _,control in pairs(fields)do enabled(control,writable)end
    enabled(frame.Save,writable and dirty and valid~=nil and not stale and not pending and fresh())
    enabled(frame.Delete,writable and not stale and not pending and fresh())
    enabled(frame.Cancel,zone~=nil and not pending and (dirty or stale))
    enabled(frame.Reload,not pending);enabled(frame.New,not pending and fresh() and not data.read_only and #data.zones<P.ZoneLimit)
    enabled(frame.EditBounds,writable and not pending and fresh())
    enabled(frame.ExactBounds,writable and not zone.track and not stale and not pending and fresh())
    if IsValid(frame.BySignals)then enabled(frame.BySignals,not pending and fresh() and not data.read_only and #data.zones<P.ZoneLimit)end
    text(frame.SelectedTitle,zone and zone.name or "Отдельное питание для ваших участков")
    text(frame.SelectedState,zone and (data.active==false and "Настройки сохранены · контроллер ATG выключен"
        or "Выключатель зоны на сервере: "..(zone.powered and "включён" or "выключен")) or "Начните с разметки депо или выберите готовую зону")
    frame.SelectedState:SetTextColor(zone and (zone.powered and C.green or C.red) or C.muted)
    fields.powered:SetText(draft and draft.powered and "Включено" or "Выключено")
    fields.powered:SetTextColor(draft and draft.powered and C.green or C.muted)
    for _,key in ipairs(P.ZoneSettings)do fields[key].ZoneError=false end
    if draft then
        local low,high,floor=tonumber(draft.settings.source_min),tonumber(draft.settings.source_max),tonumber(draft.settings.floor_voltage)
        if low and high and low>high then fields.source_min.ZoneError=true;fields.source_max.ZoneError=true end
        if low and floor and floor>low then fields.floor_voltage.ZoneError=true end
    end
    local geometry=draft and P.ZonePoint(draft.min) and P.ZonePoint(draft.max) and draft or zone
    text(frame.EditBounds,zone and zone.track and "Выбрать светофоры…" or "Изменить границы выбранной")
    if IsValid(frame.BoundsInstructions)then text(frame.BoundsInstructions,zone and zone.track and "Участок следует путевой схеме Metrostroi" or "1. Выберите первый угол  →  2. Укажите противоположный  →  3. Настройте питание")end
    if geometry and geometry.track then
        local t=geometry.track
        local count=P.TrackPartCount(geometry)
        if count==1 then
            text(frame.Bounds,string.format("Путь %d · длина %.1f м",t.path,t.to-t.from))
            text(frame.Corners,t.start_signal.."  ↔  "..t.end_signal..string.format("\nКоординаты пути: %.1f–%.1f м",t.from,t.to))
        else
            local length=0
            for i=1,count do
                local part=P.TrackPart(geometry,i)
                length=length+part.to-part.from
            end
            text(frame.Bounds,string.format("Отрезков: %d · общая длина %.1f м",count,length))
            text(frame.Corners,"Откройте редактор границ для просмотра каждого отрезка.")
        end
        local state=data.track_status and data.track_status[tostring(geometry.id)]
        if state and not state.ok and not pending and not dirty then
            text(frame.Status,state.reason or "Путь недоступен. Работает штатный фидер карты.");frame.Status:SetTextColor(C.amber)
        end
    elseif geometry then
        local dx,dy,dz=geometry.max.x-geometry.min.x,geometry.max.y-geometry.min.y,geometry.max.z-geometry.min.z
        text(frame.Bounds,string.format("Объём участка: %.0f × %.0f × %.0f ед. карты",dx,dy,dz))
        text(frame.Corners,string.format("Первый угол   X %.0f   Y %.0f   Z %.0f\nВторой угол    X %.0f   Y %.0f   Z %.0f",
            geometry.min.x,geometry.min.y,geometry.min.z,geometry.max.x,geometry.max.y,geometry.max.z))
    else text(frame.Bounds,"Границы появятся после разметки");text(frame.Corners,"Укажите два противоположных угла инструментом ATG.")end
end
function P.OpenZones()
    if not admin()then return end
    if IsValid(frame)then frame:MakePopup();P.RequestPowerZones(true);return end
    local saved=P.ZoneEditorDraft
    if saved and saved.map==mapName()then
        selected,draft,draftRevision,dirty=saved.id,table.Copy(saved.draft),saved.revision,true
    end
    frame=vgui.Create("DFrame");P.ZoneEditorFrame=frame
    frame:SetSize(math.min(1180,ScrW()-32),math.min(800,ScrH()-40));frame:SetMinWidth(780);frame:SetMinHeight(600)
    frame:SetSizable(true);frame:Center();frame:SetTitle("ATG · Свои зоны питания");frame:SetDeleteOnClose(true);frame:MakePopup()
    frame:DockPadding(14,30,14,14);frame.ZoneDialogs={};frame.Rows={};frame.Fields=fields
    frame.Paint=function(_,w,h)draw.RoundedBox(8,0,0,w,h,C.bg)end
    local owner=frame
    frame.OnRemove=function()
        if dirty and draft then P.ZoneEditorDraft={map=mapName(),id=selected,draft=table.Copy(draft),revision=draftRevision}
        else P.ZoneEditorDraft=nil end
        for _,dialog in ipairs(owner.ZoneDialogs)do if IsValid(dialog)then dialog:Remove()end end
    end
    local header=box(frame);header:Dock(TOP);header:SetTall(64);header:DockMargin(0,0,0,10);header:DockPadding(12,8,12,8)
    local logo=vgui.Create("DImage",header);logo:Dock(LEFT);logo:SetWide(112);logo:SetImage("advanced_tractiongrid/logo.png");logo:SetKeepAspect(true);logo:DockMargin(0,0,14,0)
    local reload=button(header,"Обновить",function()P.RequestPowerZones(true)end,C.blue)
    reload:Dock(RIGHT);reload:SetWide(110);reload:DockMargin(8,10,0,10);frame.Reload=reload
    local packs=button(header,"Наборы разметки",function()
        if not P.OpenLayoutLibrary then return end
        confirmDiscard(function()if IsValid(owner)then owner:Close()end;P.OpenLayoutLibrary()end,"открыть наборы разметки")
    end,C.blue)
    packs:Dock(RIGHT);packs:SetWide(155);packs:DockMargin(8,10,0,10);frame.LayoutLibrary=packs
    local help=button(header,"Как разметить",function()setPage("bounds")end,C.muted)
    help:Dock(RIGHT);help:SetWide(132);help:DockMargin(0,10,0,10)
    local identity=vgui.Create("DPanel",header);identity:Dock(FILL);identity.Paint=function()end
    local title=label(identity,"Зоны питания","Title");title:Dock(TOP);title:SetTall(27)
    local subtitle=label(identity,"Свои границы · отдельное питание линии и депо","Small",C.muted);subtitle:Dock(TOP);subtitle:SetTall(19)
    local stats=vgui.Create("DPanel",frame);stats:Dock(TOP);stats:SetTall(50);stats:DockMargin(0,0,0,10);stats.Paint=function()end
    local statCards={}
    for i,caption in ipairs({"РАЗМЕТКА КАРТЫ","ЗОНЫ ПИТАНИЯ","СОСТОЯНИЕ"})do
        local tile=box(stats);statCards[i]=tile
        local name=label(tile,caption,"Small",C.muted);name:Dock(TOP);name:SetTall(20)
        local value=label(tile,i==1 and game.GetMap() or "—","Heading",i==3 and C.green or C.blue);value:Dock(FILL)
        tile:DockPadding(12,5,12,5)
        if i==2 then frame.Count=value elseif i==3 then frame.OnCount=value end
    end
    stats.PerformLayout=function(self,w,h)
        local width=(w-16)/3
        for i,tile in ipairs(statCards)do tile:SetPos((i-1)*(width+8),0);tile:SetSize(width,h)end
    end
    local footer=box(frame);footer:Dock(BOTTOM);footer:SetTall(68);footer:DockMargin(0,10,0,0);footer:DockPadding(10,4,10,8)
    frame.Status=label(footer,"Ожидание сервера…","Small",C.muted);frame.Status:Dock(TOP);frame.Status:SetTall(23)
    local actionRow=vgui.Create("DPanel",footer);actionRow:Dock(FILL);actionRow.Paint=function()end
    frame.Save=button(actionRow,"Сохранить зону",function()
        local valid,err=validDraft();if not valid then notice(false,err);return end
        send("update",valid)
    end,C.blue,true)
    frame.Save:Dock(RIGHT);frame.Save:SetWide(180)
    frame.Cancel=button(actionRow,"Отменить правки",function()loadDraft();refresh()end,C.muted)
    frame.Cancel:Dock(RIGHT);frame.Cancel:SetWide(155);frame.Cancel:DockMargin(0,0,8,0)
    frame.Delete=button(actionRow,"Удалить зону…",function()
        local zone=current();if not zone then return end
        local id=zone.id
        track(Derma_Query("Удалить зону «"..zone.name.."»? Участок вернётся к сети карты.","Удаление зоны",
            "Удалить",function()if frame==owner and IsValid(owner) and selected==id then send("delete")end end,"Отмена",function()end))
    end,C.red)
    frame.Delete:Dock(LEFT);frame.Delete:SetWide(140)
    local body=vgui.Create("DPanel",frame);body:Dock(FILL);body.Paint=function()end
    local sidebar=box(body);sidebar:Dock(LEFT);sidebar:SetWide(304);sidebar:DockMargin(0,0,10,0);sidebar:DockPadding(10,8,10,10)
    local heading=label(sidebar,"Ваши участки","Heading");heading:Dock(TOP);heading:SetTall(26)
    frame.Search=vgui.Create("DTextEntry",sidebar);frame.Search:Dock(TOP);frame.Search:SetTall(32);frame.Search:DockMargin(0,4,0,8)
    styleEntry(frame.Search);frame.Search:SetPlaceholderText("Найти зону…");frame.Search.OnChange=function()refresh()end
    frame.New=button(sidebar,"+  Разметить новую зону",function()openTool("new")end,C.blue,true)
    frame.New:Dock(BOTTOM);frame.New:DockMargin(0,8,0,0)
    frame.BySignals=button(sidebar,"+  Участок по светофорам",function()
        confirmDiscard(function()if P.OpenSignalZones then track(P.OpenSignalZones())end end,"выбрать светофоры")
    end,C.blue)
    frame.BySignals:Dock(BOTTOM);frame.BySignals:DockMargin(0,8,0,0)
    frame.Found=label(sidebar,"","Small",C.muted);frame.Found:Dock(BOTTOM);frame.Found:SetTall(22)
    frame.List=vgui.Create("DListView",sidebar);frame.List:Dock(FILL);frame.List:SetMultiSelect(false)
    frame.List:SetDataHeight(38);frame.List:SetHeaderHeight(26)
    frame.List.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.bg)end
    frame.List.PaintOver=function(self,w,h)
        if self.EmptyText then draw.SimpleText(self.EmptyText,"ATG.Zone.Small",w/2,math.max(50,h/2),C.muted,TEXT_ALIGN_CENTER,TEXT_ALIGN_CENTER)end
    end
    for _,columnData in ipairs({{"Участок"},{"Пит.",45},{"В",75}})do
        local column=frame.List:AddColumn(columnData[1]);if columnData[2]then column:SetFixedWidth(columnData[2])end
        if IsValid(column.Header)then column.Header:SetFont("ATG.Zone.Small");column.Header:SetTextColor(C.muted)
            column.Header.Paint=function(_,w,h)draw.RoundedBox(0,0,0,w,h,C.raised)end end
    end
    frame.List.OnRowSelected=function(_,_,row)choose(row.ZoneID)end
    local detail=box(body);detail:Dock(FILL);detail:DockPadding(14,10,14,10)
    frame.SelectedTitle=label(detail,"","Heading");frame.SelectedTitle:Dock(TOP);frame.SelectedTitle:SetTall(23)
    frame.SelectedState=label(detail,"","Small",C.muted);frame.SelectedState:Dock(TOP);frame.SelectedState:SetTall(20)
    local tabs=vgui.Create("DPanel",detail);tabs:Dock(TOP);tabs:SetTall(32);tabs:DockMargin(0,3,0,6);tabs.Paint=function()end
    for _,page in ipairs({{"power","Питание"},{"bounds","Границы и разметка"}})do
        local id=page[1];local tab=button(tabs,page[2],function()setPage(id)end,C.blue)
        tab:Dock(LEFT);tab:SetWide(id=="power" and 120 or 190);tab:DockMargin(0,0,8,0)
        tab.Paint=function(self,w,h)draw.RoundedBox(4,0,0,w,h,frame.Page==id and C.line or C.raised)end
    end
    local pages=vgui.Create("DPanel",detail);pages:Dock(FILL);pages.Paint=function()end
    frame.Pages={}
    for _,id in ipairs({"power","bounds"})do
        local page=vgui.Create("DScrollPanel",pages);page:Dock(FILL);styleScroll(page);frame.Pages[id]=page
    end
    local power=frame.Pages.power
    local nameLabel=label(power,"Название участка","Text",C.muted);nameLabel:Dock(TOP);nameLabel:SetTall(19)
    fields.name=vgui.Create("DTextEntry",power);fields.name:Dock(TOP);fields.name:SetTall(30);fields.name:DockMargin(0,0,0,8)
    styleEntry(fields.name);fields.name:SetPlaceholderText("Например, Депо «Северное»")
    fields.name.OnChange=function(self)changed("name",self:GetValue())end
    local switch=box(power);switch:Dock(TOP);switch:SetTall(46);switch:DockMargin(0,0,0,8);switch:DockPadding(10,5,10,5)
    fields.powered=vgui.Create("DCheckBoxLabel",switch);fields.powered:Dock(RIGHT);fields.powered:SetWide(134);fields.powered:DockMargin(0,9,0,0)
    fields.powered:SetFont("ATG.Zone.Text");fields.powered:SetText("Включено")
    fields.powered.OnChange=function(_,value)changed("powered",value==true)end
    local switchTitle=label(switch,"Питание зоны","Text");switchTitle:Dock(TOP);switchTitle:SetTall(21)
    local switchHint=label(switch,"Изменение применяется после сохранения","Small",C.muted);switchHint:Dock(FILL)
    local function fieldRow(caption,items)
        local group=vgui.Create("DPanel",power);group:Dock(TOP);group:SetTall(88);group:DockMargin(0,0,0,7);group.Paint=function()end
        local title=label(group,caption,"Text",C.blue);title:SetPos(0,0);title:SetTall(23)
        local tiles={}
        for _,item in ipairs(items)do
            local key,name,unit=item[1],item[2],item[3]
            local descriptor;for _,field in ipairs(P.Schema)do if field.key==key then descriptor=field break end end
            local tile=box(group);tiles[#tiles+1]=tile;tile:DockPadding(8,5,8,5)
            local caption=label(tile,name..", "..unit,"Small",C.muted);caption:Dock(TOP);caption:SetTall(20)
            local entry=vgui.Create("DNumberWang",tile);entry:Dock(TOP);entry:SetTall(33)
            entry:SetMinMax(descriptor.min,descriptor.max);entry:SetDecimals(descriptor.decimals or 0)
            entry:SetInterval(10^-(descriptor.decimals or 0));styleEntry(entry,true)
            entry:SetTooltip((descriptor.help or name).."\nДопустимо: "..descriptor.min.." … "..descriptor.max.." "..unit)
            entry.OnValueChanged=function(_,value)changed(key,value)end;fields[key]=entry
        end
        group.PerformLayout=function(self,w,h)
            local columns=#tiles==3 and w<560 and 2 or #tiles
            local rows=math.ceil(#tiles/columns);local height=25+63*rows
            if self:GetTall()~=height then self:SetTall(height)end
            title:SetWide(w);local width=(w-(columns-1)*8)/columns
            for i,tile in ipairs(tiles)do
                tile:SetPos(((i-1)%columns)*(width+8),25+math.floor((i-1)/columns)*63);tile:SetSize(width,63)
            end
        end
        return group
    end
    fieldRow("Источник",{{"source_min","Минимум источника","В"},{"source_max","Максимум источника","В"}})
    fieldRow("Нагрузка и защита",{{"floor_voltage","Минимум под нагрузкой","В"},{"resistance","Сопротивление","Ом"},{"current_limit","Допустимый ток","А"}})
    frame.RailFields=fieldRow("gSLPE · Путевые отрезки",{{"rail_ohm_km","Сопротивление цепи","Ом/км"},
        {"rail_feed_end","Ввод: 0 — начало, 1 — конец","код"}})
    local bounds=frame.Pages.bounds
    frame.Bounds=label(bounds,"","Small",C.muted);frame.Bounds:Dock(TOP);frame.Bounds:SetTall(23)
    local instructions=label(bounds,"1. Выберите первый угол  →  2. Укажите противоположный  →  3. Настройте питание","Text",C.blue)
    frame.BoundsInstructions=instructions
    instructions:Dock(TOP);instructions:SetTall(30);instructions:SetWrap(true)
    local guide=label(bounds,"Два клика на полу задают основание; высота настраивается в панели инструмента. ПКМ выбирает готовую зону для новых границ, R отменяет выбор. Зоны могут соприкасаться, но не пересекаться.","Text",C.muted)
    guide:Dock(TOP);guide:SetTall(50);guide:SetWrap(true)
    local tools=vgui.Create("DPanel",bounds);tools:Dock(TOP);tools:SetTall(36);tools:DockMargin(0,4,0,12);tools.Paint=function()end
    frame.EditBounds=button(tools,"Изменить границы выбранной",function()openTool("edit")end,C.blue)
    frame.EditBounds:Dock(LEFT);frame.EditBounds:SetWide(235);frame.EditBounds:DockMargin(0,0,8,0)
    frame.ExactBounds=button(tools,"Точные координаты…",boundsDialog,C.muted)
    frame.ExactBounds:Dock(FILL)
    frame.Corners=label(bounds,"","Small",C.muted);frame.Corners:Dock(TOP);frame.Corners:SetTall(38)
    local scheme=box(bounds);scheme:Dock(TOP);scheme:SetTall(120)
    scheme.Paint=function(_,w,h)
        draw.RoundedBox(5,0,0,w,h,C.bg)
        draw.SimpleText("Схема участка · вид сверху","ATG.Zone.Small",12,10,C.muted)
        local zone=draft or current();if not zone then return end
        if zone.track then
            local title=zone.extra_tracks and ("Путевых отрезков: "..P.TrackPartCount(zone))
                or ("Путевой участок · "..zone.track.start_signal.." ↔ "..zone.track.end_signal)
            draw.SimpleText(title,"ATG.Zone.Text",12,45,C.blue)
            draw.SimpleText("Схема доступна в окне выбора светофоров","ATG.Zone.Small",12,72,C.muted);return
        end
        local dx,dy=zone.max.x-zone.min.x,zone.max.y-zone.min.y
        local scale=math.min((w-100)/dx,(h-60)/dy);local bw,bh=dx*scale,dy*scale
        local x,y=(w-bw)/2,(h-bh)/2+8
        draw.RoundedBox(2,x,y,bw,bh,C.raised);surface.SetDrawColor(C.blue);surface.DrawOutlinedRect(x,y,bw,bh)
        draw.SimpleText(string.format("%.0f ед.",dx),"ATG.Zone.Small",w/2,y+bh+4,C.muted,TEXT_ALIGN_CENTER)
        draw.SimpleText(string.format("%.0f",dy),"ATG.Zone.Small",x-8,y+bh/2,C.muted,TEXT_ALIGN_RIGHT,TEXT_ALIGN_CENTER)
    end
    frame.Fields=fields
    setPage("power");writeFields();refresh();P.RequestPowerZones(true)
    frame.NextPoll=0
    local baseThink=frame.Think
    frame.Think=function(self)
        if not admin()then self:Close();return end
        if baseThink then baseThink(self)end
        if pending and RealTime()-pending.time>8 then
            pending=nil;draftRevision=nil;notice(false,"Ответ не получен. Обновите список зон перед повтором.")
        end
        if RealTime()>self.NextPoll then self.NextPoll=RealTime()+3;P.RequestPowerZones()end
        updateState()
    end
end
concommand.Add("atg_zones",P.OpenZones)
concommand.Add("atg_zone_cancel",function()
    if not admin()then return end
    net.Start("atg_zones_tool_request");net.WriteString(util.TableToJSON({kind="cancel"}));net.SendToServer()
end)
local function toolActive()
    if not admin()then return false end
    local weapon=LocalPlayer():GetActiveWeapon();local mode=GetConVar("gmod_toolmode")
    return IsValid(weapon) and weapon:GetClass()=="gmod_tool" and mode and mode:GetString()=="atg_power_zone"
end
local preview={}
local fitted={}
local function fit(value,width,slot)
    local saved=fitted[slot]
    if saved and saved.text==value and saved.width==width then return saved.value end
    surface.SetFont("ATG.Zone.Small")
    local result=value
    if surface.GetTextSize(value)>width then
        local prefix=""
        for char in value:gmatch("[%z\1-\127\194-\244][\128-\191]*")do
            if surface.GetTextSize(prefix..char.."…")>width then break end
            prefix=prefix..char
        end
        result=prefix.."…"
    end
    fitted[slot]={text=value,width=width,value=result};return result
end
local function previewBox()
    local stamp=FrameNumber and FrameNumber() or math.floor(RealTime()*1000)
    if preview.stamp==stamp then return preview.box,preview.error end
    preview={stamp=stamp}
    local selection=P.ZoneToolSelection
    if not selection or not selection.corner then return end
    local hit=LocalPlayer():GetEyeTrace();local height=GetConVar("atg_power_zone_height")
    if not hit.Hit or hit.HitSky then preview.error="Наведите инструмент на поверхность";return nil,preview.error end
    local box,err=P.ZoneBox(selection.corner,{x=hit.HitPos.x,y=hit.HitPos.y,z=hit.HitPos.z},selection.height or height and height:GetFloat() or 512)
    preview.box,preview.error=box,err
    if box then
        for _,zone in ipairs(P.ClientPowerZones or {})do
            if zone.id~=selection.edit_id and P.ZonesOverlap(box,zone)then preview.error="Пересечение с зоной «"..zone.name.."»";break end
        end
    end
    return preview.box,preview.error
end
hook.Add("PostDrawTranslucentRenderables","ATG_ZonePreview",function(_,skybox)
    if skybox or not toolActive()then return end
    local origin,angle=Vector(0,0,0),Angle(0,0,0)
    for _,zone in ipairs(P.ClientPowerZones or {})do
        local bounds=renderBounds[zone.id]
        if bounds and not zone.track then render.DrawWireframeBox(origin,angle,bounds.low,bounds.high,zone.powered and C.blue or C.red,false)end
    end
    local box,err=previewBox()
    if box then render.DrawWireframeBox(origin,angle,Vector(box.min.x,box.min.y,box.min.z),Vector(box.max.x,box.max.y,box.max.z),err and C.red or C.amber,false)end
end)
hook.Add("HUDPaint","ATG_ZoneGuide",function()
    if not toolActive()then return end
    local selection=P.ZoneToolSelection or {}
    local box,err=previewBox()
    local width=math.min(500,ScrW()-24);local x,y=(ScrW()-width)/2,ScrH()-150
    draw.RoundedBox(7,x,y,width,96,C.bg);draw.RoundedBox(2,x,y+10,3,76,err and C.red or C.blue)
    local title=selection.edit_id and "ИЗМЕНЕНИЕ ГРАНИЦ · "..(selection.edit_name or "")
        or "НОВАЯ ЗОНА ПИТАНИЯ"..(selection.new_name and " · "..selection.new_name or "")
    draw.SimpleText(fit(title,width-32,"title"),"ATG.Zone.Small",x+16,y+10,C.blue)
    draw.SimpleText(selection.corner and "2  Укажите противоположный угол" or "1  Выберите первый угол","ATG.Zone.Heading",x+16,y+30,C.text)
    local hint=err or box and string.format("Объём: %.0f × %.0f × %.0f · ЛКМ — сохранить",box.max.x-box.min.x,box.max.y-box.min.y,box.max.z-box.min.z)
        or "ЛКМ — угол  ·  ПКМ — выбрать зону  ·  R — отмена"
    draw.SimpleText(fit(hint,width-32,"hint"),"ATG.Zone.Small",x+16,y+62,err and C.red or C.muted)
end)
function P.BuildZoneToolPanel(panel)
    panel.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.bg)end
    local title=panel:Help("ATG · Зоны питания");title:SetFont("ATG.Zone.Heading");title:SetTextColor(C.blue)
    local guide=panel:Help("Два угла выделяют участок. Жёлтая рамка — предпросмотр, красная — пересечение. Изменения границ проверяет сервер.")
    guide:SetTextColor(C.muted)
    local name=panel:TextEntry("Имя новой зоны","atg_power_zone_name");styleEntry(name)
    local height=panel:NumSlider("Высота от пола","atg_power_zone_height",64,2048,0)
    if IsValid(height.Label)then height.Label:SetTextColor(C.text)end
    local help=panel:Help("ПКМ внутри зоны — новые границы. R — отмена. Питание и защита настраиваются в диспетчере зон.");help:SetTextColor(C.muted)
    local manage=panel:Button("Открыть диспетчер зон","atg_zones")
    manage:SetTextColor(C.text);manage.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.raised)end
    panel:Button("Сбросить выбор угла","atg_zone_cancel")
    P.RequestPowerZones()
end
P.ZoneUI={colors=C,label=label,box=box,button=button,styleEntry=styleEntry,styleScroll=styleScroll,
    text=text,enabled=enabled,searchKey=searchKey}
