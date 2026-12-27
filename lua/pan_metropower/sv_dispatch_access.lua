if not SERVER then return end
local P = PanMetroPower

local rights = {
    service = "Электромеханик · выезд и обслуживание шкафа ATG",
    view = "Просмотр схемы питания и журнала",
    shift = "Приём и сдача смены диспетчера",
    switch = "Оперативные переключения назначенных секций",
    configure = "Изменение схемы питания и управление сменой",
    physics = "Редактор параметров сети ATG (администраторы)",
    reset = "Сброс защиты",
    training = "Учебные отключения и просадки",
    global = "Управление общим питанием карты"
}

local registered
local function registerRights()
    local ucl = ULib and ULib.ucl
    if not ucl or type(ucl.registerAccess) ~= "function" or registered == ucl.registerAccess then return end
    local admin = ULib.ACCESS_ADMIN
    if not admin or not ucl.groups or not ucl.groups[admin] then return end
    registered = ucl.registerAccess
    for action, description in pairs(rights) do
        registered("atg." .. action, admin, description, "ATG")
    end
end

function P.DispatchCan(ply, action)
    if not rights[action] or not IsValid(ply) or not ply:IsPlayer() then return false end
    if not ULib then return ply:IsAdmin() or ply:IsSuperAdmin() end

    local ucl = ULib.ucl
    if not ucl or type(ucl.query) ~= "function" then return false end
    -- UCL may still be authenticating a newly joined player.
    local ok, allowed = pcall(ucl.query, ply, "atg." .. action, true)
    if not ok then return false end
    if allowed ~= nil then return allowed == true end

    -- Match the usual listen-host ownership when UCL has no explicit decision.
    return ply:IsListenServerHost()
end

function P.DispatchPermissions(ply)
    local permissions = {}
    for action in pairs(rights) do
        permissions[action] = P.DispatchCan(ply, action)
    end
    return permissions
end

local duty
local function eligible(ply)
    return P.DispatchCan(ply, "view") and P.DispatchCan(ply, "shift")
end

local function currentDuty()
    if duty and not eligible(duty) then duty = nil end
    return duty
end

local function changeDuty(ply)
    duty = ply
    hook.Run("ATG_DispatchAccessChanged")
end

function P.DispatchShiftStatus(ply)
    local holder = currentDuty()
    return {
        active = holder ~= nil,
        name = holder and holder:Nick() or "",
        mine = holder ~= nil and holder == ply
    }
end

function P.DispatchTakeShift(ply)
    if not eligible(ply) then return false, "Нет права принять смену." end
    local holder = currentDuty()
    if holder == ply then return true, "Вы уже на смене." end
    if holder then return false, "Смену уже принял другой диспетчер." end
    changeDuty(ply)
    return true, "Смена принята."
end

function P.DispatchLeaveShift(ply)
    if not IsValid(ply) or not ply:IsPlayer() or duty ~= ply then
        return false, "Вы сейчас не на смене."
    end
    changeDuty(nil)
    return true, "Смена сдана."
end

function P.DispatchReleaseShift(ply)
    if not P.DispatchCan(ply, "configure") then return false, "Нет права освободить смену." end
    if not currentDuty() then return false, "Смена уже свободна." end
    changeDuty(nil)
    return true, "Смена освобождена."
end

function P.DispatchCanSwitch(ply)
    return P.DispatchCan(ply, "switch") and currentDuty() == ply
end

local function refreshAccess(ply)
    registerRights()
    local previous = duty
    if previous ~= currentDuty() then ply = nil end
    hook.Run("ATG_DispatchAccessChanged", ply)
end

hook.Add("UCLAuthed", "ATG_DispatchAccess", refreshAccess)
hook.Add("UCLChanged", "ATG_DispatchAccess", refreshAccess)
hook.Add("InitPostEntity", "ATG_DispatchAccess", registerRights)
hook.Add("PlayerDisconnected", "ATG_DispatchAccess", function(ply)
    if duty == ply then changeDuty(nil) end
end)
timer.Simple(0, refreshAccess)
