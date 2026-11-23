-- In-game copies, clipboard transfer and a single ready-to-publish GMA.
local P=PanMetroPower
P.LayoutCopyRoot="pan_metropower/layout_copies"
P.LayoutCodeLimit=32768
local function uint32(n)
    n=math.floor(n)%4294967296
    return string.char(n%256,math.floor(n/256)%256,math.floor(n/65536)%256,math.floor(n/16777216)%256)
end
function P.EncodeLayoutCode(raw)
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    local compressed=util.Compress(raw);if not compressed then return nil,"Не удалось подготовить код разметки." end
    local code="ATG1:"..util.SHA256(raw)..":"..util.Base64Encode(compressed,true)
    if #code>P.LayoutCodeLimit then return nil,"Разметка слишком велика для передачи кодом." end
    return code
end
function P.DecodeLayoutCode(code)
    if type(code)~="string" or #code>P.LayoutCodeLimit*2 then return nil,"Код разметки слишком большой." end
    code=code:gsub("[ \t\r\n]","")
    if #code>P.LayoutCodeLimit then return nil,"Код разметки слишком большой." end
    local digest,encoded=code:match("^ATG1:([a-f0-9]+):([A-Za-z0-9+/=]+)$")
    if not digest or #digest~=64 or #encoded%4~=0 or not encoded:match("^[A-Za-z0-9+/]+=?=?$")then return nil,"Вставьте полный код ATG1 без изменений." end
    local ok,compressed=pcall(util.Base64Decode,encoded)
    if not ok or type(compressed)~="string" or #compressed<8 then return nil,"Код повреждён." end
    local function lengthAt(offset)
        if #compressed<offset+7 then return end
        local a,b,c,d,e,f,g,h=compressed:byte(offset,offset+7)
        local size=a+b*256+c*65536+d*16777216
        if e+f+g+h==0 and size>=1 and size<=P.LayoutMaxBytes then return size end
    end
    -- Engines use either an 8-byte length prefix or a LZMA-alone header
    -- with 5 property bytes before the length. Check both before decompression.
    local size=lengthAt(1)
    if not size and #compressed>=13 and compressed:byte(1)<225 then
        local a,b,c,d=compressed:byte(2,5);local dictionary=a+b*256+c*65536+d*16777216
        if dictionary>=4096 and dictionary<=16777216 then size=lengthAt(6)end
    end
    if not size then return nil,"Размер распакованной разметки недопустим." end
    local good,raw=pcall(util.Decompress,compressed,P.LayoutMaxBytes)
    if not good or type(raw)~="string" or #raw~=size or util.SHA256(raw)~=digest then return nil,"Код обрезан или повреждён." end
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    return raw,pack
end
function P.BuildLayoutGMA(raw)
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    local digest=util.SHA256(raw);local filename=P.LayoutFilename(pack,digest)
    local path="data_static/atg_layouts/"..pack.map.."/"..filename
    if #path>180 then return nil,"Слишком длинное имя файла набора." end
    local quoted=util.TableToJSON({pack.description},false):sub(2,-2)
    local description='{"type":"ServerContent","tags":["realism"],"description":'..quoted..'}'
    -- GMAD v3, one data file. SteamID/timestamp are zero; CRCs include all bytes.
    local payload="GMAD"..string.char(3)..string.rep("\0",17).."ATG Layouts | "..pack.title.."\0"..description.."\0"..pack.author.."\0"..uint32(1)
        ..uint32(1)..path.."\0"..uint32(#raw)..uint32(0)..uint32(tonumber(util.CRC(raw)))..uint32(0)..raw
    return payload..uint32(tonumber(util.CRC(payload))),{pack=pack,hash=digest,
        path=P.LayoutExportRoot.."/"..filename:sub(1,-6)..".gma"}
end
function P.SaveLayoutGMA(raw)
    local bytes,info=P.BuildLayoutGMA(raw);if not bytes then return nil,info end
    local old=file.Read(info.path,"DATA")
    if old and old~=bytes then return nil,"Готовый файл был изменён вручную. Сохраните новую версию копии." end
    file.CreateDir(P.LayoutExportRoot);file.Write(info.path,bytes)
    if file.Read(info.path,"DATA")~=bytes then return nil,"Не удалось сохранить файл для Мастерской." end
    return info
end
local function copyPath(pack,owned)
    return P.LayoutCopyRoot.."/"..pack.map.."/"..(owned and "my_" or "copy_")..pack.id..".json"
end
local function readCopy(path)
    if not file.Exists(path,"DATA")then return nil,"missing",false end
    local size=file.Size(path,"DATA")
    if type(size)~="number"or size<0 then return nil,"unreadable:"..tostring(size),true end
    if size>P.LayoutMaxBytes then return nil,"oversize:"..size,true end
    local raw=file.Read(path,"DATA")
    if type(raw)~="string"or#raw~=size then return nil,"unreadable:"..size,true end
    return raw,"sha256:"..util.SHA256(raw),true
end
function P.GetStoredPersonalLayout(map,id,owned)
    if not P.LayoutSlug(map)or not P.LayoutSlug(id)or type(owned)~="boolean"then return end
    local path=copyPath({map=map,id=id},owned)
    local primary,stamp,exists=readCopy(path)
    local backup,backupStamp,backupExists=readCopy(path..".backup.json")
    if not exists and not backupExists then return end
    local function matching(raw)
        local pack=P.DecodePowerLayoutPack(raw)
        if pack and pack.map==map and pack.id==id then return pack end
    end
    local pack=matching(primary);local raw=pack and primary;local recovered=false
    if not pack then pack=matching(backup);raw=pack and backup;recovered=pack~=nil end
    return {id=id,map=map,path=path,owned=owned,raw=raw,hash=raw and util.SHA256(raw),recovered=recovered,invalid=not pack,
        pack=pack or {id=id,map=map,title="Повреждённая копия · "..id,version=0,zones={}},
        primary_raw=primary,primary_exists=exists,storage_stamp=stamp,backup_stamp=backupStamp,
        error=not pack and "Копия повреждена. Её можно удалить кнопкой в этом меню."or nil}
end
function P.StorePersonalLayout(raw,owned)
    local pack,err=P.DecodePowerLayoutPack(raw);if not pack then return nil,err end
    if type(owned)~="boolean"then return nil,"Не задан тип копии." end
    local path=copyPath(pack,owned);local stored=P.GetStoredPersonalLayout(pack.map,pack.id,owned)
    local old=stored and stored.primary_raw
    if CLIENT and not stored then
        local copies,truncated=P.GetPersonalLayouts(pack.map)
        if truncated or #copies>=P.LayoutCatalogLimit then return nil,"Слишком много копий. Удалите ненужную в меню разметки." end
    end
    if old==raw then return stored end
    if stored then
        if stored.primary_exists and old==nil then return nil,"Копия не читается. Удалите повреждённую копию через меню."end
        local previous=not stored.invalid and stored.pack
        if previous and previous.version>pack.version then return nil,"Уже сохранена более новая версия этой копии." end
        if previous and previous.version==pack.version and stored.raw~=raw then return nil,"Эта версия копии уже содержит другие данные. Сохраните новую копию." end
    end
    file.CreateDir(path:match("^(.*)/[^/]+$"));file.Write(path..".tmp.json",raw)
    if file.Read(path..".tmp.json","DATA")~=raw then return nil,"Не удалось записать копию разметки." end
    if stored and not stored.invalid then
        file.Write(path..".backup.json",stored.raw)
        if file.Read(path..".backup.json","DATA")~=stored.raw then return nil,"Не удалось сохранить предыдущую копию." end
    end
    if old and stored and(stored.invalid or stored.recovered)then
        file.Write(path..".invalid.txt",old)
        if file.Read(path..".invalid.txt","DATA")~=old then return nil,"Не удалось сохранить повреждённую копию отдельно." end
    end
    file.Write(path,raw)
    if file.Read(path,"DATA")~=raw then
        if old then file.Write(path,old)else file.Delete(path)end
        return nil,"Копия разметки не сохранилась."
    end
    file.Delete(path..".tmp.json")
    return P.GetStoredPersonalLayout(pack.map,pack.id,owned)
end
function P.GetPersonalLayouts(map)
    if not P.LayoutSlug(map)then return {},false end
    local root=P.LayoutCopyRoot.."/"..map.."/"
    local files=file.Find(root.."*.json","DATA")or {};table.sort(files)
    local names={}
    for _,name in ipairs(files)do
        local base=name:gsub("%.backup%.json$","")
        if base~=name then name=base end
        local kind,id=name:match("^(my)_([a-z0-9_%-]+)%.json$")
        if not kind then kind,id=name:match("^(copy)_([a-z0-9_%-]+)%.json$")end
        if kind and P.LayoutSlug(id)then names[name]={id=id,owned=kind=="my"}end
    end
    local ordered={};for name in pairs(names)do ordered[#ordered+1]=name end;table.sort(ordered)
    local result={}
    for i=1,math.min(#ordered,P.LayoutCatalogLimit)do
        local item=names[ordered[i]];local record=P.GetStoredPersonalLayout(map,item.id,item.owned)
        if record then result[#result+1]=record end
    end
    return result,#ordered>P.LayoutCatalogLimit
end
function P.RemovePersonalLayout(item)
    if type(item)~="table" or type(item.owned)~="boolean"then return false end
    local pack=P.DecodePowerLayoutPack(item.raw)
    if not pack and item.invalid and P.LayoutSlug(item.map)and P.LayoutSlug(item.id)then pack={map=item.map,id=item.id}end
    if not pack or copyPath(pack,item.owned)~=item.path then return false end
    -- A stale window cannot delete a subsequently replaced personal copy.
    local current,stamp=readCopy(item.path);local _,backupStamp=readCopy(item.path..".backup.json")
    if item.storage_stamp then
        if item.storage_stamp~=stamp or item.backup_stamp~=backupStamp then return false end
    elseif item.storage_hash then
        if util.SHA256(current or "")~=item.storage_hash then return false end
    elseif current~=item.raw then return false end
    if item.invalid and not item.storage_stamp then return false end
    for _,suffix in ipairs({".backup.json","",".tmp.json",".invalid.txt"})do
        file.Delete(item.path..suffix)
        if file.Exists(item.path..suffix,"DATA")then return false end
    end
    return true
end
