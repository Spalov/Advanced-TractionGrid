if not CLIENT then return end
local P=PanMetroPower
if IsValid(P.LayoutLibraryFrame)then P.LayoutLibraryFrame:Remove()end
local U=P.ZoneUI;local C=U.colors
local label,box,button,text,enabled=U.label,U.box,U.button,U.text,U.enabled
local frame,pending,queued,preview,selected,temporary
local lateSaves={}
local catalog={items={}};local personal={};local entries={}
local status={revision=0,count=0};local lastStatus,nextSend,lastCode=-math.huge,0,-math.huge
local serial=P.LayoutRequestSerial or 0;local mode="replace"
local message,messageOK="Получение разметки…",true
local refresh,update,requestPreview,saveDialog,importDialog
local function admin()local p=LocalPlayer();return IsValid(p)and(p:IsAdmin()or p:IsSuperAdmin())end
local function integer(n,a,b)return type(n)=="number"and n==n and n%1==0 and n>=a and n<=b end
local function hash(s)return type(s)=="string"and#s==64 and s:match("^[a-f0-9]+$")~=nil end
local function mapName()return game.GetMap():lower():gsub("[^a-z0-9_%-]","_")end
local function fresh()return status.revision>0 and RealTime()-lastStatus<=9 end
local function notice(ok,value)
    message,messageOK=tostring(value or ""),ok
    notification.AddLegacy(message,ok and NOTIFY_GENERIC or NOTIFY_ERROR,6)
end
local function chosen()for _,item in ipairs(entries)do if item.key==selected then return item end end end
local function reloadPersonal()personal=P.GetPersonalLayouts(mapName())end
local function retirePending()
    if pending and pending.kind=="save_copy"then
        lateSaves[pending.id]=pending
        local ids={};for id,request in pairs(lateSaves)do if RealTime()-request.time>120 then lateSaves[id]=nil else ids[#ids+1]=id end end
        table.sort(ids,function(a,b)return lateSaves[a].time<lateSaves[b].time end)
        for i=1,#ids-4 do lateSaves[ids[i]]=nil end
    end
    pending=nil
end
local function saveReceivedCopy(source,pack,request)
    local newer=P.GetStoredPersonalLayout(pack.map,pack.id,true)
    if newer and not newer.invalid and newer.pack.version>pack.version then return end
    local item,err=P.StorePersonalLayout(source,true)
    if item then
        P.LastSavedLayout=item;reloadPersonal()
        if request.owner==frame then selected="my:"..item.pack.id;preview=nil end
        notice(true,"Копия сохранена. Теперь можно скопировать её код.")
    else notice(false,"На сервере копия сохранена, на компьютере — нет: "..tostring(err))end
end
local function schedule(kind,args,context,commit)
    if not admin()or not IsValid(frame)or queued and queued.commit then return false end
    queued={kind=kind,args=args or {},context=context or {},commit=commit,owner=frame}
    return true
end
local function pump()
    if not queued or pending or RealTime()<nextSend then return end
    if queued.kind=="incoming_preview"and RealTime()<lastCode+1.1 then return end
    local request=queued;queued=nil
    if request.owner~=frame or not IsValid(frame)or not admin()then return end
    if request.commit and(request.args.revision~=status.revision or not fresh()or status.read_only)then notice(false,"Разметка изменилась. Повторите действие.");return end
    serial=serial%2147483646+1;P.LayoutRequestSerial=serial
    request.id,request.time=serial,RealTime();pending=request
    nextSend=RealTime()+.4;if request.kind=="incoming_preview"then lastCode=RealTime()end
    local data=table.Copy(request.args);data.kind,data.request_id=request.kind,serial
    net.Start("atg_layout_request");net.WriteString(util.TableToJSON(data));net.SendToServer()
end
local function validStatus(v)
    if type(v)~="table"or v.map~=mapName()or not integer(v.revision,1,2147483647)or not integer(v.count,0,P.ZoneLimit)
        or type(v.read_only)~="boolean"or type(v.local_saved)~="boolean"or type(v.backup)~="boolean"then return end
    if v.bsp~=nil and not P.ValidateLayoutMapIdentity(v.bsp)then return end
    if v.origin~=nil and not P.ValidateLayoutOrigin(v.origin)then return end
    return v
end
local function validCatalog(v)
    if type(v)~="table"or type(v.items)~="table"or type(v.truncated)~="boolean"then return end
    local count=0;for key in pairs(v.items)do if not integer(key,1,P.LayoutCatalogLimit)then return end;count=count+1 end
    for i=1,count do local item=v.items[i]
        if type(item)~="table"or type(item.key)~="string"or#item.key>256 or type(item.title)~="string"or#item.title>256
            or type(item.reason)~="string"or#item.reason>512 or type(item.valid)~="boolean"or type(item.compatible)~="boolean"then return end
        if item.valid and(not hash(item.handle)or not P.LayoutSlug(item.id)or not integer(item.version,1,2147483646)or not integer(item.count,1,P.ZoneLimit))then return end
    end
    return v
end
local function validPreview(v)
    if type(v)~="table"or not hash(v.handle)or not integer(v.revision,1,2147483647)or not integer(v.before,0,P.ZoneLimit)
        or not integer(v.after,0,P.ZoneLimit)or(v.mode~="replace"and v.mode~="merge"and v.mode~="supply")or type(v.pack)~="table"
        or type(v.pack.title)~="string"or#v.pack.title>128 then return end
    if v.incoming~=nil and type(v.incoming)~="boolean"or v.backup~=nil and type(v.backup)~="boolean"then return end
    if v.supply_count~=nil and not integer(v.supply_count,1,P.SupplyLinkLimit) then return end
    if v.mode=="supply" and not integer(v.supply_revision,1,2147483647) then return end
    local zones=P.ValidatePowerZones(v.zones);if not zones or#zones~=v.after then return end
    v.zones=zones;return v
end
local function modal(title,w,h)
    if not IsValid(frame)then return end
    local dialog=vgui.Create("DFrame");dialog:SetSize(math.min(w,ScrW()-32),math.min(h,ScrH()-40));dialog:Center()
    dialog:SetTitle(title);dialog:SetDeleteOnClose(true);dialog:DockPadding(14,34,14,14);dialog:MakePopup()
    dialog.Paint=function(_,a,b)draw.RoundedBox(7,0,0,a,b,C.bg)end
    frame.Dialogs[#frame.Dialogs+1]=dialog;return dialog
end
local function readyFile(raw)
    local info,err=P.SaveLayoutGMA(raw);if not info then notice(false,err);return end
    local dialog=modal("ATG · Файл для Мастерской",540,250);if not dialog then return end
    local heading=label(dialog,"Аддон уже собран — один файл .gma","Heading",C.blue);heading:Dock(TOP);heading:SetTall(28)
    local guide=label(dialog,"Откройте этот файл в издателе аддонов для загрузки в Steam. Создавать и упаковывать папки не требуется.","Text",C.muted)
    guide:Dock(TOP);guide:SetTall(48);guide:SetWrap(true)
    local entry=vgui.Create("DTextEntry",dialog);entry:Dock(TOP);entry:SetTall(34);U.styleEntry(entry);entry:SetEditable(false)
    entry:SetValue("garrysmod/data/"..info.path)
    local copy=button(dialog,"Копировать путь к файлу",function()SetClipboardText("garrysmod/data/"..info.path);notice(true,"Путь к готовому файлу скопирован.")end,C.blue,true)
    copy:Dock(BOTTOM);copy:SetTall(34)
    P.LastLayoutGMA=info
end
local function shareResult(raw,action)
    if action=="gma"then readyFile(raw);return end
    local code,err=P.EncodeLayoutCode(raw);if not code then notice(false,err);return end
    SetClipboardText(code);notice(true,"Код скопирован. Другой администратор вставит его в ATG → «Вставить код».")
end
net.Receive("atg_layout_reply",function()
    if not admin()then return end
    local raw=net.ReadString();if#raw>60000 then return end
    local ok,data=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(data)~="table"or type(data.request_id)~="number"or type(data.ok)~="boolean"then return end
    local request=pending and data.request_id==pending.id and pending or lateSaves[data.request_id]
    if not request then return end
    local late=request~=pending
    if late then lateSaves[data.request_id]=nil;if RealTime()-request.time>120 then return end else pending=nil end
    local checked=validStatus(data.status)
    if not checked then notice(false,"Не удалось проверить ответ сервера.");return end
    if data.kind~=request.kind then notice(false,"Не совпал тип ответа сервера.");return end
    if late or checked.revision<status.revision then
        if request.kind=="save_copy"and data.ok then
            local value=data.transfer;local source,pack
            if type(value)=="table"and type(value.code)=="string"and hash(value.hash)then source,pack=P.DecodeLayoutCode(value.code)end
            if source and util.SHA256(source)==value.hash then saveReceivedCopy(source,pack,request);if refresh then refresh()end end
        end
        return
    end
    local changed=checked.revision~=status.revision;status,lastStatus=checked,RealTime()
    if not data.ok then
        if request.kind~="status"then preview=nil end
        notice(false,type(data.message)=="string"and data.message:sub(1,512)or"Не удалось выполнить действие.")
    elseif request.kind=="catalog"then
        local list=validCatalog(data.catalog)
        if list then catalog=list;message,messageOK="Сохраните копию или выберите готовую разметку.",true else notice(false,"Список разметок повреждён.")end
    elseif request.kind=="preview"or request.kind=="incoming_preview"or request.kind=="backup_preview"then
        if request.kind=="backup_preview"or request.context.key==selected and request.context.mode==mode then
            preview=validPreview(data.preview)
            if preview then message,messageOK="Проверьте зоны перед применением.",true else notice(false,"Предпросмотр повреждён.")end
        end
    elseif request.kind=="apply"or request.kind=="incoming_apply"or request.kind=="restore"then
        preview=nil;notice(true,type(data.message)=="string" and data.message or "Разметка применена и сохранена на сервере.")
        if request.context.raw then
            local item,err=P.StorePersonalLayout(request.context.raw,false)
            if not item then notice(false,"На сервере сохранено, но копия на компьютере не записана: "..tostring(err))end
            temporary=nil;reloadPersonal()
        end
        if P.RequestPowerZones then P.RequestPowerZones(true)end
    elseif request.kind=="save_copy"or request.kind=="share"then
        local value=data.transfer;local source,pack
        if type(value)=="table"and type(value.code)=="string"and hash(value.hash)then source,pack=P.DecodeLayoutCode(value.code)end
        if not source or util.SHA256(source)~=value.hash then notice(false,"Не удалось проверить код разметки.")
        elseif request.kind=="save_copy"then
            saveReceivedCopy(source,pack,request)
        elseif request.owner==frame and IsValid(frame)then shareResult(source,request.context.action)end
    end
    if refresh then refresh()end
    if data.ok and(request.kind=="catalog"or request.kind=="status"and changed and preview)and chosen()then requestPreview()end
end)
requestPreview=function()
    local item=chosen();preview=nil
    if not item or not item.compatible or not fresh()or status.read_only then if refresh then refresh()end;return end
    local context={key=selected,mode=mode}
    if item.raw then
        local code,err=P.EncodeLayoutCode(item.raw);if not code then notice(false,err);return end
        schedule("incoming_preview",{code=code,mode=mode},context)
    else schedule("preview",{handle=item.handle,mode=mode},context)end
    if refresh then refresh()end
end
local function choose(key)
    if queued and queued.commit or pending and pending.commit then return end
    selected=key;requestPreview()
end
saveDialog=function()
    if not fresh()or status.read_only or status.count<1 then return end
    local owner=frame;local dialog=modal("ATG · Сохранить копию",460,236)
    local form=vgui.Create("DPanel",dialog);form:Dock(FILL);form.Paint=function()end
    local nameLabel=label(form,"Имя копии","Text",C.muted);nameLabel:SetPos(0,0);nameLabel:SetTall(22)
    local entry=vgui.Create("DTextEntry",form);entry:SetPos(0,25);entry:SetTall(34);U.styleEntry(entry)
    local item=chosen();entry:SetValue(item and item.owned and not item.invalid and item.pack.title or "Разметка "..game.GetMap());dialog.NameEntry=entry
    local hint=label(form,"","Small",C.muted);hint:SetPos(0,66);hint:SetTall(45);hint:SetWrap(true)
    form.PerformLayout=function(_,w)nameLabel:SetWide(w);entry:SetWide(w);hint:SetWide(w)end
    local function check()
        if frame~=owner or not IsValid(owner)or not fresh()or status.read_only then return nil,"Нет свежего ответа сервера." end
        local title=entry:GetValue();local valid,err=P.ValidateLayoutMetadata({id="check",title=title,version=1})
        if not valid then return nil,err end
        local previous
        for _,saved in ipairs(personal)do if saved.owned and not saved.invalid and U.searchKey(saved.pack.title)==U.searchKey(title)then previous={id=saved.pack.id,version=saved.pack.version};break end end
        if not previous and#personal>=P.LayoutCatalogLimit then return nil,"Удалите ненужную копию через это меню перед новым сохранением." end
        return {title=title,previous=previous,revision=status.revision}
    end
    dialog.Save=button(dialog,"Сохранить",function()
        local data=check();if not data then return end
        schedule("save_copy",data,nil,true);dialog:Close()
    end,C.blue,true);dialog.Save:Dock(BOTTOM);dialog.Save:SetTall(34)
    dialog.Think=function()
        local data,err=check();enabled(dialog.Save,data~=nil)
        text(hint,err or data.previous and "Обновится ваша копия. Номер версии увеличится автоматически." or "Сохранится отдельная копия всей текущей разметки.")
        hint:SetTextColor(data and C.muted or C.amber)
    end
    dialog:Think();entry:RequestFocus();owner.SaveDialog=dialog
end
importDialog=function()
    local owner=frame;local dialog=modal("ATG · Вставить код",560,320)
    local guide=label(dialog,"Вставьте код, который скопировал другой администратор. Сначала вы увидите разметку; питание пока не изменится.","Text",C.muted)
    guide:Dock(TOP);guide:SetTall(45);guide:SetWrap(true)
    local input=vgui.Create("DPanel",dialog);input:Dock(TOP);input:SetTall(120);input.Paint=function()end
    local entry=vgui.Create("DTextEntry",input);entry:Dock(FILL);entry:SetMultiline(true);U.styleEntry(entry);entry:SetValue("")
    local hint=label(dialog,"","Small",C.muted);hint:Dock(TOP);hint:SetTall(45);hint:SetWrap(true)
    local last,decoded,pack,decodeError
    local function check()
        local value=entry:GetValue()
        if value~=last then last=value;decoded,pack=P.DecodeLayoutCode(value);decodeError=not decoded and pack or nil end
        if frame~=owner or not IsValid(owner)or not fresh()or status.read_only then return nil,"Нет свежего ответа сервера." end
        if not decoded then return nil,value==""and"Ожидание кода ATG1…"or decodeError end
        local compatible,reason=P.LayoutCompatibility(pack,mapName(),status.bsp);if not compatible then return nil,reason end
        return decoded
    end
    dialog.Preview=button(dialog,"Показать разметку",function()
        local raw=check();if not raw then return end
        temporary={key="code:"..util.SHA256(raw),handle=util.SHA256(raw),pack=pack,raw=raw,kind="code",title=pack.title,version=pack.version,count=#pack.zones,compatible=true,reason="Карта и версия совпадают."}
        selected=temporary.key;dialog:Close();refresh();requestPreview()
    end,C.blue,true);dialog.Preview:Dock(BOTTOM);dialog.Preview:SetTall(34)
    dialog.Think=function()
        local value,err=check();enabled(dialog.Preview,value~=nil)
        text(hint,err or pack.title.." · зон: "..#pack.zones);hint:SetTextColor(value and C.green or C.muted)
    end
    dialog.CodeEntry=entry;dialog:Think();owner.ImportDialog=dialog
end
local function confirmApply()
    local plan=preview;local owner=frame;local item=chosen()
    if not plan or not fresh()or status.read_only or plan.revision~=status.revision or queued and queued.commit then return end
    if plan.incoming and(not item or item.handle~=plan.handle)then return end
    local details
    if plan.mode=="supply" then
        details="Сохранить схему питания ("..plan.supply_count.." привязок)? Она будет выключена до проверки в диспетчерской."
    else
        details=(plan.backup and "Восстановить предыдущее сохранение?" or plan.mode=="merge" and "Добавить эти зоны к разметке сервера?" or "Заменить разметку сервера?")
            .."\nЗон сейчас: "..plan.before.." → после применения: "..plan.after..".\nТекущее сохранение останется в резервной копии."
    end
    local dialog=Derma_Query(details,"ATG · Применить разметку",
        "Применить",function()
            if frame~=owner or not IsValid(owner)or preview~=plan or plan.revision~=status.revision or not fresh()then return end
            schedule(plan.backup and "restore"or plan.incoming and "incoming_apply"or"apply",
                {handle=plan.handle,mode=plan.mode,revision=plan.revision,supply_revision=plan.supply_revision},{raw=plan.incoming and item and item.raw or nil},true)
        end,"Отмена",function()end)
    if IsValid(dialog)then owner.Dialogs[#owner.Dialogs+1]=dialog end
end
local function share(action)
    local item=chosen();if not item or not(item.raw or item.compatible)then return end
    if item.raw then shareResult(item.raw,action)else schedule("share",{handle=item.handle},{action=action,key=selected})end
end
refresh=function()
    if not IsValid(frame)then return end
    entries={}
    for _,item in ipairs(personal)do
        local compatible,reason=false,item.error
        if not item.invalid then compatible,reason=P.LayoutCompatibility(item.pack,mapName(),status.bsp)end
        if item.recovered then reason="Восстановлено из резервной копии. "..tostring(reason)end
        entries[#entries+1]={key=(item.owned and"my:"or"copy:")..item.pack.id,handle=item.hash,kind="local",pack=item.pack,raw=item.raw,storage=item,
            owned=item.owned,invalid=item.invalid,title=item.pack.title,version=item.pack.version,count=#item.pack.zones,compatible=compatible,reason=reason}
    end
    if temporary then entries[#entries+1]=temporary end
    for _,item in ipairs(catalog.items)do
        entries[#entries+1]={key="ws:"..item.key,kind="workshop",handle=item.handle,title=item.title,version=item.version,count=item.count,
            compatible=item.valid and item.compatible,reason=item.reason,pack=nil}
    end
    local query=U.searchKey(frame.Search:GetValue()or"");local visible,signature={},{}
    for _,item in ipairs(entries)do if query==""or U.searchKey(item.title):find(query,1,true)then visible[#visible+1]=item;signature[#signature+1]=item.key end end
    local stamp=table.concat(signature,":");if frame.ListSignature~=stamp then frame.List:Clear();frame.Rows={};frame.ListSignature=stamp end
    for _,item in ipairs(visible)do
        local row=frame.Rows[item.key];local source=item.kind=="workshop"and"Мастерская"or item.kind=="code"and"Из кода"or item.owned and"Моя копия"or"Полученная"
        if not IsValid(row)then
            row=frame.List:AddLine(item.title,source);row.LayoutKey=item.key;frame.Rows[item.key]=row
            row.Paint=function(self,w,h)if self.LayoutKey==selected then draw.RoundedBox(3,0,0,w,h,C.raised)elseif self:IsHovered()then draw.RoundedBox(3,0,0,w,h,C.panel)end end
            for _,cell in ipairs(row.Columns or{})do cell:SetFont("ATG.Zone.Small");cell:SetTextColor(C.text)end
        end
        row:SetColumnText(1,item.title);row:SetColumnText(2,source);row:SetSelected(item.key==selected);row:SetTooltip(item.reason)
    end
    if selected and not chosen()then selected=nil;preview=nil end
    local replaced=preview and preview.incoming and chosen()and chosen().handle~=preview.handle
    if replaced then preview=nil end
    frame.List.EmptyText=#entries==0 and"Сохраните первую копию"or#visible==0 and"Ничего не найдено"or nil
    if frame.PreviewValue~=preview then
        frame.PreviewValue=preview;frame.PreviewList:Clear()
        if preview then for _,zone in ipairs(preview.zones)do
            local row=frame.PreviewList:AddLine(zone.name,zone.settings.source_min.."–"..zone.settings.source_max,zone.powered and"Вкл."or"Выкл.")
            for _,cell in ipairs(row.Columns or{})do cell:SetFont("ATG.Zone.Small");cell:SetTextColor(C.text)end
        end end
    end
    frame.PreviewPlan=preview;frame.SelectedEntry=chosen();update()
    if replaced and not(pending and pending.commit or queued and queued.commit)then requestPreview()end
end
update=function()
    if not IsValid(frame)then return end
    local item=chosen();local busy=pending~=nil or queued~=nil
    text(frame.Current,game.GetMap().." · на сервере сохранено зон: "..status.count)
    text(frame.Title,item and item.title or"Сохранения и обмен разметкой")
    text(frame.Meta,item and("Зон: "..tostring(item.count or"—").." · версия "..tostring(item.version or"—"))or"Сохраните текущую разметку либо вставьте чужой код.")
    text(frame.Compatibility,item and item.reason or"Сохранения находятся в этом меню. Открывать папки не требуется.")
    frame.Compatibility:SetTextColor(item and item.compatible and C.green or C.muted)
    local summary="Выберите разметку для предпросмотра"
    if preview then
        if preview.mode=="supply" then summary="Схема: "..preview.supply_count.." привязок · будет сохранена выключенной"
        else
            summary="Зон сейчас: "..preview.before.." → станет: "..preview.after
            if preview.supply_count then summary=summary.." · доступна схема питания" end
        end
    end
    text(frame.Plan,summary)
    local ready=fresh()and not status.read_only
    enabled(frame.SaveCopy,ready and status.count>0 and not busy);enabled(frame.Import,ready and not busy)
    enabled(frame.Refresh,not busy);enabled(frame.Share,item and(item.raw or item.compatible)and not busy)
    enabled(frame.Workshop,item and(item.raw or item.compatible)and not busy);enabled(frame.Backup,ready and status.backup and not busy)
    enabled(frame.Apply,ready and preview and preview.revision==status.revision and not busy)
    enabled(frame.Merge,not(queued and queued.commit or pending and pending.commit))
    frame.Delete:SetVisible(item~=nil and item.kind=="local");enabled(frame.Delete,item and item.kind=="local"and not busy)
    local info,color=message,messageOK and C.muted or C.red
    if status.read_only then info,color="Местный файл не загружен. Изменения заблокированы.",C.red
    elseif not fresh()then info,color="Нет свежего ответа сервера. Нажмите «Обновить».",C.amber
    elseif busy then info,color=queued and queued.commit and"Действие подтверждено. Ожидание сервера…"or"Получение данных…",C.blue end
    text(frame.Status,info);frame.Status:SetTextColor(color)
end
function P.OpenLayoutLibrary()
    if not admin()then return end
    if IsValid(frame)then frame:MakePopup();return end
    if pending and RealTime()-pending.time>8 then retirePending();preview=nil;lastStatus=-math.huge end
    frame=vgui.Create("DFrame");P.LayoutLibraryFrame=frame;local owner=frame
    frame:SetSize(math.min(1000,ScrW()-32),math.min(660,ScrH()-40));frame:SetMinWidth(820);frame:SetMinHeight(540)
    frame:SetSizable(true);frame:Center();frame:SetTitle("ATG · Сохранения разметки");frame:SetDeleteOnClose(true);frame:MakePopup()
    frame:DockPadding(12,30,12,12);frame.Dialogs={};frame.Rows={}
    frame.Paint=function(_,w,h)draw.RoundedBox(8,0,0,w,h,C.bg)end
    frame.OnRemove=function()
        if queued and queued.owner==owner then queued=nil end
        if pending and pending.owner==owner and not pending.commit then pending=nil end
        for _,dialog in ipairs(owner.Dialogs)do if IsValid(dialog)then dialog:Remove()end end
    end
    local header=box(frame);header:Dock(TOP);header:SetTall(59);header:DockPadding(12,6,12,6);header:DockMargin(0,0,0,8)
    local title=label(header,"Разметка карты","Title");title:Dock(TOP);title:SetTall(28)
    frame.Current=label(header,"","Small",C.muted);frame.Current:Dock(FILL)
    local toolbar=vgui.Create("DPanel",frame);toolbar:Dock(TOP);toolbar:SetTall(34);toolbar:DockMargin(0,0,0,8);toolbar.Paint=function()end
    frame.SaveCopy=button(toolbar,"Сохранить копию",saveDialog,C.blue,true);frame.SaveCopy:Dock(LEFT);frame.SaveCopy:SetWide(180)
    frame.Import=button(toolbar,"Вставить код",importDialog,C.blue);frame.Import:Dock(LEFT);frame.Import:SetWide(145);frame.Import:DockMargin(8,0,0,0)
    frame.Refresh=button(toolbar,"Обновить",function()reloadPersonal();preview=nil;schedule("catalog");refresh()end,C.muted);frame.Refresh:Dock(RIGHT);frame.Refresh:SetWide(110)
    local footer=box(frame);footer:Dock(BOTTOM);footer:SetTall(73);footer:DockPadding(8,4,8,8);footer:DockMargin(0,8,0,0)
    frame.Status=label(footer,"","Small",C.muted);frame.Status:Dock(TOP);frame.Status:SetTall(27);frame.Status:SetWrap(true)
    frame.Apply=button(footer,"Применить…",confirmApply,C.blue,true);frame.Apply:Dock(RIGHT);frame.Apply:SetWide(160)
    frame.Share=button(footer,"Копировать код",function()share("code")end,C.green);frame.Share:Dock(RIGHT);frame.Share:SetWide(155);frame.Share:DockMargin(0,0,8,0)
    local back=button(footer,"К зонам",function()owner:Close();P.OpenZones()end,C.muted);back:Dock(LEFT);back:SetWide(105)
    frame.Backup=button(footer,"Предыдущее сохранение",function()schedule("backup_preview")end,C.muted);frame.Backup:Dock(LEFT);frame.Backup:SetWide(205);frame.Backup:DockMargin(8,0,0,0)
    local body=vgui.Create("DPanel",frame);body:Dock(FILL);body.Paint=function()end
    local sidebar=box(body);sidebar:Dock(LEFT);sidebar:SetWide(300);sidebar:DockMargin(0,0,8,0);sidebar:DockPadding(9,9,9,9)
    frame.Search=vgui.Create("DTextEntry",sidebar);frame.Search:Dock(TOP);frame.Search:SetTall(31);frame.Search:DockMargin(0,0,0,7)
    U.styleEntry(frame.Search);frame.Search:SetPlaceholderText("Найти разметку…");frame.Search.OnChange=function()refresh()end
    frame.Delete=button(sidebar,"Удалить копию…",function()
        local item=chosen();if not item or item.kind~="local"then return end
        local dialog=Derma_Query("Удалить копию «"..item.title.."» с этого компьютера?\nРазметка сервера останется сохранённой.","ATG · Удалить копию",
            "Удалить",function()
                if frame~=owner or not IsValid(owner)then return end
                if P.RemovePersonalLayout(item.storage)then selected=nil;preview=nil;reloadPersonal();refresh();notice(true,"Копия удалена.")else notice(false,"Копия изменилась. Обновите список.")end
            end,"Отмена",function()end)
        if IsValid(dialog)then owner.Dialogs[#owner.Dialogs+1]=dialog end
    end,C.red);frame.Delete:Dock(BOTTOM);frame.Delete:SetTall(30);frame.Delete:DockMargin(0,7,0,0)
    frame.List=vgui.Create("DListView",sidebar);frame.List:Dock(FILL);frame.List:SetMultiSelect(false);frame.List:SetDataHeight(38)
    frame.List.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.bg)end
    frame.List.PaintOver=function(self,w,h)if self.EmptyText then draw.SimpleText(self.EmptyText,"ATG.Zone.Small",w/2,math.max(45,h/2),C.muted,TEXT_ALIGN_CENTER)end end
    local function column(list,caption,width)
        local value=list:AddColumn(caption);if width then value:SetFixedWidth(width)end
        if IsValid(value.Header)then value.Header:SetFont("ATG.Zone.Small");value.Header:SetTextColor(C.muted);value.Header.Paint=function(_,w,h)draw.RoundedBox(0,0,0,w,h,C.raised)end end
    end
    column(frame.List,"Разметка");column(frame.List,"Источник",90)
    frame.List.OnRowSelected=function(_,_,row)choose(row.LayoutKey)end
    local detail=box(body);detail:Dock(FILL);detail:DockPadding(10,9,10,9)
    frame.Title=label(detail,"","Heading");frame.Title:Dock(TOP);frame.Title:SetTall(27)
    frame.Meta=label(detail,"","Small",C.muted);frame.Meta:Dock(TOP);frame.Meta:SetTall(22)
    frame.Compatibility=label(detail,"","Small",C.muted);frame.Compatibility:Dock(TOP);frame.Compatibility:SetTall(35);frame.Compatibility:SetWrap(true)
    frame.Merge=vgui.Create("DComboBox",detail);frame.Merge:Dock(TOP);frame.Merge:SetTall(29)
    for _,choice in ipairs({{"Заменить разметку","replace"},{"Добавить зоны","merge"},{"Загрузить схему питания","supply"}}) do
        frame.Merge:AddChoice(choice[1],choice[2],mode==choice[2])
    end
    frame.Merge.OnSelect=function(_,_,_,value)mode=value;requestPreview()end
    frame.Plan=label(detail,"","Small",C.blue);frame.Plan:Dock(TOP);frame.Plan:SetTall(25)
    frame.Workshop=button(detail,"Файл для Мастерской",function()share("gma")end,C.muted);frame.Workshop:Dock(BOTTOM);frame.Workshop:SetTall(29);frame.Workshop:DockMargin(0,7,0,0)
    frame.PreviewList=vgui.Create("DListView",detail);frame.PreviewList:Dock(FILL);frame.PreviewList:SetMultiSelect(false);frame.PreviewList:SetDataHeight(29)
    frame.PreviewList.Paint=function(_,w,h)draw.RoundedBox(4,0,0,w,h,C.bg)end
    column(frame.PreviewList,"Зона после применения");column(frame.PreviewList,"В",90);column(frame.PreviewList,"Питание",65)
    local baseThink=frame.Think;frame.NextPoll=RealTime()+3
    frame.Think=function(self)
        if not admin()then self:Close();return end
        if baseThink then baseThink(self)end
        if pending and RealTime()-pending.time>8 then retirePending();queued=nil;preview=nil;lastStatus=-math.huge;notice(false,"Сервер не ответил. Нажмите «Обновить».")end
        pump()
        if not queued and not pending and RealTime()>=self.NextPoll and RealTime()>=nextSend then self.NextPoll=RealTime()+3;schedule("status")end
        update()
    end
    reloadPersonal();refresh();schedule("catalog");pump()
end
concommand.Add("atg_layouts",P.OpenLayoutLibrary)
