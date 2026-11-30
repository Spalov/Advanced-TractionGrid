if not SERVER then return end
local P=PanMetroPower
local function allowed(ply)return IsValid(ply) and P.IsOperator(ply) and (not P.DispatchCan or P.DispatchCan(ply, "configure"))end
local identity,identityError,identityChecked
function P.GetLayoutMapIdentity()
    if identityChecked then return identity,identityError end
    identityChecked=true
    if not P.LayoutSlug(P.Map) or type(game.GetMapVersion)~="function" or type(file.Open)~="function" or type(util.SHA256)~="function"then
        identityError="Сведения о файле карты недоступны.";return nil,identityError
    end
    local size=file.Size("maps/"..P.Map..".bsp","GAME")
    local handle=file.Open("maps/"..P.Map..".bsp","rb","GAME")
    if not handle then identityError="Не удалось открыть BSP карты.";return nil,identityError end
    local header=handle:Read(1036);handle:Close()
    if type(header)~="string" or #header~=1036 or header:sub(1,4)~="VBSP"then
        identityError="Некорректный заголовок BSP карты.";return nil,identityError
    end
    local revision,version=game.GetMapVersion()
    identity,identityError=P.ValidateLayoutMapIdentity({revision=revision,version=version,bytes=size,header_sha256=util.SHA256(header)})
    return identity,identityError
end
local catalog,byHash,uniquePacks,scanAfter=nil,{},{},0
local root="data_static/atg_layouts/"..P.Map.."/"
function P.GetLayoutCatalog(force)
    if catalog and not force and CurTime()<scanAfter then return catalog end
    scanAfter=CurTime()+2;catalog={items={},truncated=false};byHash={};uniquePacks={}
    local mapIdentity=P.GetLayoutMapIdentity()
    local identities={}
    local files=type(file.Find)=="function" and file.Find(root.."*.json","GAME") or {}
    files=files or {};table.sort(files);catalog.truncated=#files>P.LayoutCatalogLimit
    for i=1,math.min(#files,P.LayoutCatalogLimit)do
        local filename=files[i]
        local item={key=filename,title=filename,valid=false,compatible=false}
        catalog.items[#catalog.items+1]=item
        if type(filename)~="string" or #filename>128 or not filename:match("^[a-z0-9][a-z0-9_%-]*%.json$")then
            item.reason="Некорректное имя файла набора."
        else
            local path=root..filename;local size=file.Size(path,"GAME")
            local raw=size and size>=1 and size<=P.LayoutMaxBytes and file.Read(path,"GAME") or nil
            local pack,err=P.DecodePowerLayoutPack(raw)
            if not pack then item.reason=err
            else
                local digest=util.SHA256(raw)
                item.handle,item.valid,item.title,item.author,item.version,item.id=digest,true,pack.title,pack.author,pack.version,pack.id
                item.count=#pack.zones;item.compatible,item.reason=P.LayoutCompatibility(pack,P.Map,mapIdentity)
                local key=pack.id..":"..pack.version
                local group=identities[key]
                if not group then group={raw=raw,pack=pack,items={}};identities[key]=group end
                if raw~=group.raw and not group.conflict then
                    group.canonical=group.canonical or P.EncodePowerLayoutPack(group.pack)
                    group.conflict=P.EncodePowerLayoutPack(pack)~=group.canonical
                end
                group.items[#group.items+1]=item
                if not byHash[digest]then byHash[digest]={path=path,pack=pack,item=item}end
            end
        end
    end
    for _,group in pairs(identities) do
        if group.conflict then
            for _,item in ipairs(group.items) do
                item.compatible=false;item.reason="Конфликт: один ID и версия содержат разные схемы."
            end
        else
            for _,item in ipairs(group.items) do
                if item.compatible then uniquePacks[#uniquePacks+1]=item.handle;break end
            end
        end
    end
    return catalog
end
local function selected(handle)
    if type(handle)~="string" or #handle~=64 or not handle:match("^[a-f0-9]+$")then return nil,"Не выбран набор разметки." end
    P.GetLayoutCatalog()
    local record=byHash[handle];if not record then return nil,"Набор больше не найден. Обновите список." end
    if not record.item.compatible then return nil,record.item.reason end
    local size=file.Size(record.path,"GAME")
    local raw=size and size>=1 and size<=P.LayoutMaxBytes and file.Read(record.path,"GAME") or nil
    if type(raw)~="string" or util.SHA256(raw)~=handle then return nil,"Файл набора изменился. Обновите список." end
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    local compatible,reason=P.LayoutCompatibility(pack,P.Map,P.GetLayoutMapIdentity())
    if not compatible then return nil,reason end
    return pack,nil,raw
end
local function sameZone(a,b)
    if not P.SamePowerZoneGeometry(a,b) or a.powered~=b.powered then return false end
    for _,key in ipairs(P.ZoneSettings) do if a.settings[key]~=b.settings[key] then return false end end
    return true
end

function P.PlanLayoutZones(zones,mode)
    if mode~="replace" and mode~="merge" then return nil,"Неизвестный способ применения набора." end
    local valid,err=P.ValidatePowerZones(zones);if not valid then return nil,err end
    local nextID,list,byName=P.NextZoneID,{},{}
    for _,zone in ipairs(P.PowerZones) do
        byName[zone.name]=zone
        if mode=="merge" then list[#list+1]=table.Copy(zone) end
    end
    local imported,reused=0,0
    for _,zone in ipairs(valid) do
        local localZone=byName[zone.name]
        if P.TrackZoneUsable then
            local ok,reason=P.TrackZoneUsable(zone,true)
            if not ok then return nil,"Участок «"..zone.name.."»: "..tostring(reason) end
        end
        if mode=="merge" and localZone then
            if not sameZone(localZone,zone) then return nil,"Зона «"..zone.name.."» уже есть и отличается от набора." end
            reused=reused+1
        else
            if localZone and P.SamePowerZoneGeometry(localZone,zone) then
                zone.id=localZone.id
                if sameZone(localZone,zone) then reused=reused+1 else imported=imported+1 end
            else
                if nextID>=2147483647 then return nil,"Исчерпан счётчик зон." end
                zone.id=nextID;nextID=nextID+1;imported=imported+1
            end
            list[#list+1]=zone
        end
    end
    if #list>P.ZoneLimit then return nil,"Для набора недостаточно свободных зон." end
    local result,validation=P.ValidatePowerZones(list);if not result then return nil,validation end
    if P.CheckSupplyZoneEdit then
        local ok,message=P.CheckSupplyZoneEdit(result)
        if not ok then return nil,message end
    end
    local unchanged=imported==0 and #result==#P.PowerZones
    return {zones=result,next_id=nextID,revision=P.ZoneRevision,before=#P.PowerZones,after=#result,
        imported=imported,reused=reused,unchanged=unchanged,mode=mode}
end

local function planPack(pack, mode)
    local supply=pack.supply
    if mode~="supply" then
        local plan,err=P.PlanLayoutZones(pack.zones,mode)
        if plan and supply then plan.supply_count=#supply.links end
        return plan,err
    end
    if not supply then return nil,"В выбранной копии нет схемы питания." end
    local current, revision, readOnly=P.DispatchSupplyLayout()
    if current.enabled or readOnly then return nil,"Сначала выключите действующую схему в диспетчерской." end
    local byName, importedZones={},{}
    for _,zone in ipairs(P.PowerZones) do byName[zone.name]=zone end
    for _,zone in ipairs(pack.zones) do importedZones[zone.id]=zone end
    local value=table.Copy(supply)
    for _,link in ipairs(value.links) do
        local from=importedZones[link.zone]
        local to=byName[from.name]
        if not to or not P.SamePowerZoneGeometry(from,to) then
            return nil,"Сначала примените границы зоны «"..from.name.."» из этого набора."
        end
        if P.TrackZoneUsable and not P.TrackZoneUsable(to,true) then
            return nil,"Проверьте путевые границы зоны «"..to.name.."»."
        end
        link.zone=to.id
    end
    local count=#P.PowerZones
    return {zones=P.PowerZones,mode=mode,revision=P.ZoneRevision,before=count,after=count,
        supply=value,supply_count=#value.links,supply_revision=revision}
end

local function attachSupply(pack)
    local supply=P.DispatchPortableSupply and P.DispatchPortableSupply()
    if supply then pack.supply=supply;pack.requires_api=math.max(pack.requires_api,3) end
end
local function origin(pack,digest,edited)
    return {id=pack.id,title=pack.title,author=pack.author,version=pack.version,hash=digest,edited=edited}
end
function P.PreviewPowerLayout(handle,mode)
    local pack,err=selected(handle);if not pack then return nil,err end
    local plan,message=planPack(pack,mode);if not plan then return nil,message end
    plan.handle=handle;plan.pack={id=pack.id,title=pack.title,author=pack.author,version=pack.version,
        description=pack.description,map=pack.map,map_workshop_id=pack.map_workshop_id}
    return plan
end
function P.ApplyPowerLayout(ply,handle,mode,revision,supplyRevision)
    if not allowed(ply)then return false,"Только для администраторов." end
    if revision~=P.ZoneRevision then return false,"Локальная разметка изменилась. Повторите предпросмотр." end
    local plan,err=P.PreviewPowerLayout(handle,mode);if not plan then return false,err end
    if mode=="supply" then
        if supplyRevision~=plan.supply_revision then return false,"Схема изменилась. Повторите предпросмотр." end
        local ok,message=P.DispatchSaveSupplyLayout(plan.supply,supplyRevision,revision)
        return ok,ok and "Схема сохранена выключенной. Откройте диспетчерскую для настройки." or message
    end
    if plan.unchanged then return true,"Такая разметка уже применяется." end
    return P.CommitPowerZoneLayout(ply,plan.zones,plan.next_id,origin(plan.pack,handle,mode=="merge"),revision,"применён набор "..plan.pack.id)
end
function P.PreviewLayoutBackup()
    local backup,raw=P.ReadZoneLayoutBackup();if not backup then return nil,"Корректной резервной копии пока нет." end
    local plan,err=P.PlanLayoutZones(backup.zones,"replace");if not plan then return nil,err end
    plan.handle=util.SHA256(raw);plan.backup=true;plan.origin=backup.origin
    plan.pack={title="Предыдущая сохранённая разметка",version=backup.revision,author="",description="Текущая разметка будет сохранена в резервной копии перед восстановлением.",map=P.Map}
    return plan
end
function P.RestoreLayoutBackup(ply,handle,revision)
    if not allowed(ply)then return false,"Только для администраторов." end
    if revision~=P.ZoneRevision then return false,"Локальная разметка изменилась. Повторите предпросмотр." end
    local plan,err=P.PreviewLayoutBackup();if not plan then return false,err end
    if handle~=plan.handle then return false,"Резервная копия изменилась. Повторите предпросмотр." end
    return P.CommitPowerZoneLayout(ply,plan.zones,plan.next_id,plan.origin,revision,"восстановлена резервная копия")
end
local backupRevision,backupAvailable
function P.GetLayoutStatus()
    if backupRevision~=P.ZoneRevision then backupRevision=P.ZoneRevision;backupAvailable=P.ReadZoneLayoutBackup()~=nil end
    local mapIdentity,mapError=P.GetLayoutMapIdentity()
    return {map=P.Map,bsp=mapIdentity,map_error=mapError,revision=P.ZoneRevision,count=#P.PowerZones,
        origin=P.ZoneLayoutOrigin,read_only=P.ZoneReadOnly,local_saved=P.LayoutHadLocalFile,backup=backupAvailable}
end
function P.ExportPowerLayout(ply,metadata,revision)
    if not allowed(ply)then return nil,"Только для администраторов." end
    if revision~=P.ZoneRevision then return nil,"Разметка изменилась. Обновите данные перед экспортом." end
    if P.ZoneReadOnly then return nil,"Локальный файл разметки не загружен." end
    local pack,err=P.ValidateLayoutMetadata(metadata);if not pack then return nil,err end
    local mapIdentity,mapError=P.GetLayoutMapIdentity();if not mapIdentity then return nil,mapError end
    pack.kind,pack.format,pack.requires_api="atg_power_layout",1,P.TrackZoneNeedsAPI and P.TrackZoneNeedsAPI(P.PowerZones) or 1
    pack.map,pack.bsp,pack.zones=P.Map,mapIdentity,table.Copy(P.PowerZones)
    attachSupply(pack)
    pack,err=P.ValidatePowerLayoutPack(pack);if not pack then return nil,err end
    local raw=P.EncodePowerLayoutPack(pack)
    if not raw or #raw>24576 then return nil,"Набор слишком велик для экспорта через меню." end
    local bundle,message=P.SaveLayoutAddonBundle(raw);if not bundle then return nil,message end
    return {raw=raw,hash=bundle.hash,folder=bundle.folder}
end
local requests=setmetatable({},{__mode="k"})
local incoming=setmetatable({},{__mode="k"})
local codeRequests=setmetatable({},{__mode="k"})
local copySerial=0
function P.SaveFriendlyLayout(ply,title,hint,revision)
    if not allowed(ply)then return nil,"Только для администраторов." end
    if revision~=P.ZoneRevision then return nil,"Разметка изменилась. Повторите сохранение." end
    if P.ZoneReadOnly then return nil,"Местная разметка не загружена." end
    local id,version
    if hint~=nil then
        if type(hint)~="table" or not P.LayoutSlug(hint.id) or type(hint.version)~="number" or hint.version%1~=0 or hint.version<1 or hint.version>=2147483646 then return nil,"Некорректная предыдущая копия." end
        id,version=hint.id,hint.version+1
        local saved=P.GetStoredPersonalLayout(P.Map,id,true)
        if saved and not saved.invalid then version=math.max(version,saved.pack.version+1)end
    else
        copySerial=copySerial+1
        id="layout_"..util.SHA256(P.Map..":"..tostring(os.time())..":"..tostring(SysTime())..":"..copySerial):sub(1,24);version=1
    end
    if version>2147483646 then return nil,"Исчерпан номер версии копии. Сохраните под новым именем." end
    local pack,err=P.ValidateLayoutMetadata({id=id,title=title,version=version})
    if not pack then return nil,err end
    local identity,message=P.GetLayoutMapIdentity();if not identity then return nil,message end
    pack.kind,pack.format,pack.requires_api="atg_power_layout",1,P.TrackZoneNeedsAPI and P.TrackZoneNeedsAPI(P.PowerZones) or 1
    pack.map,pack.bsp,pack.zones=P.Map,identity,table.Copy(P.PowerZones)
    attachSupply(pack)
    local raw,validation=P.EncodePowerLayoutPack(pack);if not raw then return nil,validation end
    local code,codeError=P.EncodeLayoutCode(raw);if not code then return nil,codeError end
    local ready,gmaError=P.SaveLayoutGMA(raw);if not ready then return nil,gmaError end
    local saved,saveError=P.StorePersonalLayout(raw,true);if not saved then return nil,saveError end
    return {code=code,hash=ready.hash}
end
function P.PreviewIncomingLayout(ply,code,mode)
    if not allowed(ply)then return nil,"Только для администраторов." end
    if CurTime()<(codeRequests[ply] or 0)then return nil,"Подождите перед проверкой следующего кода." end
    codeRequests[ply]=CurTime()+1
    local raw,pack=P.DecodeLayoutCode(code);if not raw then return nil,pack end
    local compatible,reason=P.LayoutCompatibility(pack,P.Map,P.GetLayoutMapIdentity());if not compatible then return nil,reason end
    local plan,err=planPack(pack,mode);if not plan then return nil,err end
    local hash=util.SHA256(raw);incoming[ply]={pack=pack,raw=raw,hash=hash,mode=mode,revision=plan.revision,supply_revision=plan.supply_revision,expires=CurTime()+300}
    plan.handle,plan.incoming=hash,true;plan.pack={id=pack.id,title=pack.title,author=pack.author,version=pack.version,description=pack.description}
    return plan
end
function P.ApplyIncomingLayout(ply,handle,mode,revision,supplyRevision)
    if not allowed(ply)then return false,"Только для администраторов." end
    if revision~=P.ZoneRevision then return false,"Разметка изменилась. Повторите предпросмотр." end
    local staged=incoming[ply]
    if not staged or staged.hash~=handle or CurTime()>staged.expires then return false,"Предпросмотр истёк. Выберите копию ещё раз." end
    if staged.mode~=mode or staged.revision~=revision then return false,"Способ применения или разметка изменились. Повторите предпросмотр."end
    local compatible,reason=P.LayoutCompatibility(staged.pack,P.Map,P.GetLayoutMapIdentity());if not compatible then return false,reason end
    local plan,err=planPack(staged.pack,mode);if not plan then return false,err end
    if mode=="supply" then
        if supplyRevision~=staged.supply_revision or supplyRevision~=plan.supply_revision then
            return false,"Схема изменилась. Повторите предпросмотр."
        end
        local ok,message=P.DispatchSaveSupplyLayout(plan.supply,supplyRevision,revision)
        if ok then incoming[ply]=nil end
        return ok,ok and "Схема сохранена выключенной. Откройте диспетчерскую для настройки." or message
    end
    if plan.unchanged then incoming[ply]=nil;return true,"Такая разметка уже применяется." end
    local ok,message=P.CommitPowerZoneLayout(ply,plan.zones,plan.next_id,origin(staged.pack,handle,mode=="merge"),revision,"применена копия "..staged.pack.id)
    if ok then incoming[ply]=nil end
    return ok,message
end
function P.ShareInstalledLayout(ply,handle)
    if not allowed(ply)then return nil,"Только для администраторов." end
    local pack,err,raw=selected(handle);if not pack then return nil,err end
    local code,message=P.EncodeLayoutCode(raw);if not code then return nil,message end
    return {code=code,hash=handle}
end
util.AddNetworkString("atg_layout_request");util.AddNetworkString("atg_layout_reply")
local function respond(ply,data)
    local raw=util.TableToJSON(data)
    if not raw or #raw>60000 then raw=util.TableToJSON({ok=false,message="Ответ слишком большой.",request_id=data.request_id})end
    net.Start("atg_layout_reply");net.WriteString(raw);net.Send(ply)
end
function P.HandleLayoutRequest(ply,data)
    if not allowed(ply)then return {ok=false,message="Только для администраторов."}end
    if type(data)~="table"then return {ok=false,message="Некорректный запрос."}end
    local result={ok=true,kind=data.kind,status=P.GetLayoutStatus()}
    if data.kind=="status"then return result
    elseif data.kind=="catalog"then result.catalog=P.GetLayoutCatalog()
    elseif data.kind=="preview"then result.preview,result.message=P.PreviewPowerLayout(data.handle,data.mode)
    elseif data.kind=="backup_preview"then result.preview,result.message=P.PreviewLayoutBackup()
    elseif data.kind=="apply"then result.ok,result.message=P.ApplyPowerLayout(ply,data.handle,data.mode,data.revision,data.supply_revision)
    elseif data.kind=="restore"then result.ok,result.message=P.RestoreLayoutBackup(ply,data.handle,data.revision)
    elseif data.kind=="export"then result.export,result.message=P.ExportPowerLayout(ply,data.metadata,data.revision)
    elseif data.kind=="save_copy"then result.transfer,result.message=P.SaveFriendlyLayout(ply,data.title,data.previous,data.revision)
    elseif data.kind=="share"then result.transfer,result.message=P.ShareInstalledLayout(ply,data.handle)
    elseif data.kind=="incoming_preview"then result.preview,result.message=P.PreviewIncomingLayout(ply,data.code,data.mode)
    elseif data.kind=="incoming_apply"then result.ok,result.message=P.ApplyIncomingLayout(ply,data.handle,data.mode,data.revision,data.supply_revision)
    else result.ok=false;result.message="Неизвестное действие с наборами."end
    if (data.kind=="preview" or data.kind=="backup_preview") and not result.preview or data.kind=="export" and not result.export then result.ok=false end
    if (data.kind=="save_copy" or data.kind=="share") and not result.transfer or data.kind=="incoming_preview" and not result.preview then result.ok=false end
    if result.preview then result.preview.supply=nil end
    result.status=P.GetLayoutStatus();return result
end
net.Receive("atg_layout_request",function(length,ply)
    if not allowed(ply) or length>393216 or CurTime()<(requests[ply] or 0)then return end
    requests[ply]=CurTime()+0.35
    local raw=net.ReadString();if #raw>49152 then return end
    local ok,data=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(data)~="table" or type(data.request_id)~="number" or data.request_id%1~=0 or data.request_id<1 or data.request_id>2147483646 then return end
    if data.kind~="incoming_preview" and #raw>4096 then return end
    local result=P.HandleLayoutRequest(ply,data);result.request_id=data.request_id;respond(ply,result)
end)
hook.Add("PlayerDisconnected","ATG_LayoutRequests",function(ply)requests[ply],incoming[ply],codeRequests[ply]=nil,nil,nil end)
function P.BootstrapLayoutPacks()
    if P.LayoutHadLocalFile or P.ZoneReadOnly or #P.PowerZones>0 then return false,"Локальная разметка сохранена." end
    local list=P.GetLayoutCatalog(true)
    local eligible=uniquePacks
    if list.truncated or #eligible~=1 then
        if #eligible>1 or list.truncated then P.Log("Установлено несколько наборов разметки; выберите нужный в диспетчере ATG.")end
        return false,"Однозначный подходящий набор не выбран."
    end
    local plan,err=P.PreviewPowerLayout(eligible[1],"replace");if not plan then return false,err end
    return P.BootstrapPowerZoneLayout(plan.zones,plan.next_id,origin(plan.pack,plan.handle,false))
end
hook.Add("InitPostEntity","ATG_LayoutBootstrap",function()
    local ok,err=P.BootstrapLayoutPacks()
    if not ok and not P.LayoutHadLocalFile and #P.GetLayoutCatalog().items>0 then P.Log("Наборы разметки: "..tostring(err))end
    -- Metrostroi may load its rail graph after this hook. Retry only while the
    -- map has no local layout; never replace an administrator's edits.
    if not ok and not P.LayoutHadLocalFile then
        local attempts=0
        timer.Create("ATG_TrackLayoutBootstrap",2,5,function()
            attempts=attempts+1
            if P.LayoutHadLocalFile or P.ZoneReadOnly or #P.PowerZones>0 then timer.Remove("ATG_TrackLayoutBootstrap");return end
            local applied=P.BootstrapLayoutPacks()
            if applied or attempts>=5 then timer.Remove("ATG_TrackLayoutBootstrap") end
        end)
    end
end)
