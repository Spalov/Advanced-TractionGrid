-- Portable layouts contain JSON data only. Nothing from a pack is executed.
local P=PanMetroPower
P.LayoutAPI=4
P.LayoutMaxBytes=49152
P.LayoutCatalogLimit=48
P.LayoutExportRoot="pan_metropower/layout_exports"
local function integer(n,min,max)return type(n)=="number" and n==n and n%1==0 and n>=min and n<=max end
local function keys(t,allowed)
    if type(t)~="table" then return false end
    for k in pairs(t)do if not allowed[k]then return false end end
    return true
end
local function plain(s,max,empty,multiline)
    return type(s)=="string" and #s<=max and (empty or s:find("%S")~=nil)
        and not s:find(multiline and "[%z\1-\8\11\12\14-\31\127]" or "[%z\1-\31\127]")
end
function P.LayoutSlug(s)
    return type(s)=="string" and #s>=1 and #s<=64 and s:match("^[a-z0-9][a-z0-9_%-]*$")~=nil
end
local function hash(s)return type(s)=="string" and #s==64 and s:match("^[a-f0-9]+$")~=nil end
function P.ValidateLayoutMetadata(t)
    if not keys(t,{id=true,title=true,author=true,version=true,description=true,map_workshop_id=true})then return nil,"Неизвестные поля описания набора." end
    if not P.LayoutSlug(t.id)then return nil,"ID: 1–64 символа a–z, 0–9, дефис или подчёркивание." end
    if not plain(t.title,128,false)then return nil,"Название набора: 1–128 байт без управляющих символов." end
    if not plain(t.author or "",96,true)then return nil,"Имя автора: до 96 байт без управляющих символов." end
    if not integer(t.version,1,2147483646)then return nil,"Версия набора должна быть целым положительным числом." end
    if not plain(t.description or "",1024,true,true)then return nil,"Описание: до 1024 байт." end
    local workshop=t.map_workshop_id or ""
    if type(workshop)~="string" or #workshop>20 or workshop~="" and not workshop:match("^[1-9][0-9]*$")then
        return nil,"Workshop ID карты: только цифры либо пустое поле."
    end
    return {id=t.id,title=t.title,author=t.author or "",version=t.version,description=t.description or "",map_workshop_id=workshop}
end
function P.ValidateLayoutMapIdentity(t)
    if not keys(t,{revision=true,version=true,bytes=true,header_sha256=true})
        or not integer(t.revision,0,2147483647) or not integer(t.version,1,10000)
        or not integer(t.bytes,1036,4294967295) or not hash(t.header_sha256)then return nil,"Некорректная версия BSP карты." end
    return {revision=t.revision,version=t.version,bytes=t.bytes,header_sha256=t.header_sha256}
end
function P.ValidatePowerLayoutPack(t)
    if not keys(t,{kind=true,format=true,requires_api=true,id=true,title=true,author=true,version=true,description=true,
        map_workshop_id=true,map=true,bsp=true,zones=true,supply=true})then return nil,"Неизвестные поля набора разметки." end
    if t.kind~="atg_power_layout" or t.format~=1 then return nil,"Формат набора не поддерживается." end
    if not integer(t.requires_api,1,P.LayoutAPI) then return nil,"Набору нужна другая версия формата ATG." end
    if not P.LayoutSlug(t.map)then return nil,"Некорректное имя карты." end
    local meta,err=P.ValidateLayoutMetadata({id=t.id,title=t.title,author=t.author,version=t.version,
        description=t.description,map_workshop_id=t.map_workshop_id})
    if not meta then return nil,err end
    local identity,identityError=P.ValidateLayoutMapIdentity(t.bsp);if not identity then return nil,identityError end
    local zones,zoneError=P.ValidatePowerZones(t.zones);if not zones then return nil,zoneError end
    if #zones==0 then return nil,"В наборе должна быть хотя бы одна зона." end
    local required=P.TrackZoneNeedsAPI and P.TrackZoneNeedsAPI(zones) or 1
    if t.supply~=nil then
        required=math.max(required,3)
        local supply, supplyError=P.ValidateSupplyLayout(t.supply)
        if not supply then return nil,supplyError end
        if supply.enabled or #supply.links==0 then return nil,"Схема в наборе должна быть выключена и содержать привязки." end
        local byID={}
        for _,zone in ipairs(zones) do byID[zone.id]=true end
        for _,link in ipairs(supply.links) do
            if not byID[link.zone] or link.dispatch then return nil,"Некорректная привязка или права в переносимой схеме." end
        end
        meta.supply=supply
    end
    if t.requires_api<required then return nil,"Эти данные требуют формат ATG "..required.."." end
    meta.kind,meta.format,meta.requires_api="atg_power_layout",1,t.requires_api
    meta.map,meta.bsp,meta.zones=t.map,identity,zones
    return meta
end
function P.DecodePowerLayoutPack(raw)
    if type(raw)~="string" or #raw>P.LayoutMaxBytes then return nil,"Файл набора слишком большой." end
    local ok,value=pcall(util.JSONToTable,raw,false,true)
    if not ok or type(value)~="table" then return nil,"Не удалось прочитать JSON набора." end
    return P.ValidatePowerLayoutPack(value)
end
local function jsonScalar(value)
    local encoded=util.TableToJSON({value},false)
    return encoded:sub(2,-2)
end
local function canonical(value)
    if type(value)~="table"then return jsonScalar(value)end
    local result={}
    if #value>0 then
        for i=1,#value do result[i]=canonical(value[i])end
        return "["..table.concat(result,",").."]"
    end
    local ordered={};for key in pairs(value)do ordered[#ordered+1]=key end;table.sort(ordered)
    for _,key in ipairs(ordered)do result[#result+1]=jsonScalar(key)..":"..canonical(value[key])end
    return "{"..table.concat(result,",").."}"
end
function P.EncodePowerLayoutPack(value)
    local pack,err=P.ValidatePowerLayoutPack(value);if not pack then return nil,err end
    local raw=canonical(pack)
    if #raw>P.LayoutMaxBytes then return nil,"Файл набора слишком большой." end
    return raw
end
function P.LayoutCompatibility(pack,map,identity)
    if pack.map~=map then return false,"Набор предназначен для другой карты." end
    if not identity then return false,"Не удалось проверить файл текущей карты." end
    if pack.bsp.revision~=identity.revision then return false,"Другая ревизия карты. Нужна разметка для этой версии." end
    if pack.bsp.version~=identity.version or pack.bsp.bytes~=identity.bytes or pack.bsp.header_sha256~=identity.header_sha256 then
        return false,"Файл карты отличается от карты автора набора."
    end
    return true,"Карта и её версия совпадают."
end
function P.ValidateLayoutOrigin(t)
    if t==nil then return nil end
    if not keys(t,{id=true,title=true,author=true,version=true,hash=true,edited=true})
        or not P.LayoutSlug(t.id) or not plain(t.title,128,false) or not plain(t.author or "",96,true)
        or not integer(t.version,1,2147483646) or not hash(t.hash) or type(t.edited)~="boolean"then return nil,"Некорректный источник локальной разметки." end
    return {id=t.id,title=t.title,author=t.author or "",version=t.version,hash=t.hash,edited=t.edited}
end
function P.LayoutFilename(pack,digest)
    if not P.LayoutSlug(pack.id) or not integer(pack.version,1,2147483646) or not hash(digest)then return end
    return pack.id:sub(1,20).."_v"..pack.version.."_"..digest:sub(1,16)..".json"
end
function P.LayoutPublishInstructions(pack,folder)
    local version=({[1]="1.5",[2]="1.6",[3]="1.7",[4]="1.8"})[pack.requires_api] or P.Version
    return "ATG · Публикация набора разметки\n\n"..
        "1. Папка аддона: garrysmod/data/"..folder.."\n"..
        "Внутри уже есть addon.json и data_static с разметкой. Сохранённые JSON не переименовывайте.\n\n"..
        "2. Упакуйте именно эту папку штатным gmad либо откройте её в выбранном издателе аддонов. "..
        "Для gmpublish потребуется собственная обложка 512×512 JPG.\n\n"..
        "3. Название: ATG Layouts | "..pack.title.."\nКарта: "..pack.map.." · ревизия "..pack.bsp.revision.."\n"..
        "Версия набора: "..pack.version.."\nАвтор: "..(pack.author~="" and pack.author or "укажите автора").."\n\n"..
        "4. В необходимых предметах Мастерской укажите ATG и саму карту.\n"..
        "ATG: https://steamcommunity.com/sharedfiles/filedetails/?id=3802158656\n"..
        (pack.map_workshop_id~="" and "Карта: https://steamcommunity.com/sharedfiles/filedetails/?id="..pack.map_workshop_id.."\n" or "Workshop ID карты автор не указал; найдите страницу используемой карты.\n")..
        "Для этого набора нужен ATG "..version.."+ с совместимой путевой схемой.\n\n"..
        "5. На выделенном сервере набор должен быть установлен на сервер, например через его Workshop-коллекцию. "..
        "Личной подписки игрока для изменения сервера недостаточно. Перезапустите карту/сервер.\n"..
        "На чистой карте один совместимый набор применится автоматически. При нескольких наборах администратор выбирает его в ATG → Наборы разметки. "..
        "Существующая локальная разметка сохраняется; обновления предлагаются для ручного применения.\n\n"..
        "6. Для обновления своего набора сохраните прежний ID и увеличьте версию. Для независимой переработки выберите новый ID и укажите авторство исходной разметки.\n\n"..
        "Официальная инструкция: https://wiki.facepunch.com/gmod/Workshop_Addon_Creation\n"
end
function P.BuildLayoutAddon(raw)
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    local digest=util.SHA256(raw);local filename=P.LayoutFilename(pack,digest)
    if not filename then return nil,"Не удалось сформировать имя набора." end
    local folder=P.LayoutExportRoot.."/atg_"..pack.id:sub(1,16).."_"..digest:sub(1,12)
    local relative="data_static/atg_layouts/"..pack.map.."/"..filename
    local manifest='{"title":'..jsonScalar("ATG Layouts | "..pack.title)..',"type":"ServerContent","tags":["realism"]}'
    local files={['addon.json']=manifest,[relative]=raw}
    return {pack=pack,hash=digest,folder=folder,filename=filename,files=files,
        instructions=P.LayoutPublishInstructions(pack,folder)}
end
function P.SaveLayoutAddonBundle(raw)
    local bundle,err=P.BuildLayoutAddon(raw);if not bundle then return nil,err end
    -- Do not replace a manually edited export or an unrelated existing file.
    for name,contents in pairs(bundle.files)do
        local old=file.Read(bundle.folder.."/"..name,"DATA")
        if old and old~=contents then return nil,"Папка экспорта уже содержит другие данные. Увеличьте версию набора." end
    end
    for name,contents in pairs(bundle.files)do
        local target=bundle.folder.."/"..name
        file.CreateDir(target:match("^(.*)/[^/]+$"));file.Write(target,contents)
        if file.Read(target,"DATA")~=contents then return nil,"Не удалось записать папку экспорта. Повторите попытку." end
    end
    bundle.guide=bundle.folder.."_publish.txt"
    if not file.Read(bundle.guide,"DATA")then file.Write(bundle.guide,bundle.instructions)end
    return bundle
end
