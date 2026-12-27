if not SERVER then return end
local P = PanMetroPower
local requestName, responseName = "atg_gslpe_edit_request", "atg_gslpe_edit_response"
util.AddNetworkString(requestName)
util.AddNetworkString(responseName)

local sessions = setmetatable({}, {__mode = "k"})
local sequence = 0

local function allowed(ply)
    return IsValid(ply) and ply:IsPlayer() and P.IsOperator(ply) and P.DispatchCan(ply, "physics")
end

local function send(ply, session, op, fields)
    local packet = fields or {}
    packet.op, packet.ticket = op, session.ticket
    net.Start(responseName)
    net.WriteString(util.TableToJSON(packet))
    net.Send(ply)
end

local function state(ply, session, message)
    send(ply, session, "state", {
        settings = P.Config.gslpe, revision = P.Revision, profile = P.MatchProfile(P.Config),
        map = P.Map, format = P.EngineSettingsFormat, readOnly = P.ConfigReadOnly,
        message = message
    })
end

local function close(ply, message)
    local session = sessions[ply]
    if not session then return end
    sessions[ply] = nil
    if IsValid(ply) and message then send(ply, session, "closed", {message = message}) end
end

function P.OpenEngineEditor(ply)
    if not allowed(ply) then
        if IsValid(ply) and ply:IsPlayer() then
            ply:ChatPrint("[ATG] Редактор сети доступен администраторам с правом atg.physics.")
        end
        return false
    end
    local current = sessions[ply]
    local now = CurTime()
    if current and current.confirmed then
        send(ply, current, "focus")
        return true
    end
    if current and now < current.expires and now < current.openAgain then return false end
    sequence = sequence % P.ConfigRevisionLimit + 1
    local session = {ticket = sequence, expires = now + 60, openAgain = now + .8}
    sessions[ply] = session
    send(ply, session, "warning")
    return true
end

net.Receive(requestName, function(length, ply)
    if length < 8 or length > 16384 or not allowed(ply) then return end
    local session = sessions[ply]
    if not session then return end
    local now = CurTime()
    local ok, packet = pcall(util.JSONToTable, net.ReadString(), false, true)
    if not ok or type(packet) ~= "table" or packet.ticket ~= session.ticket then return end

    if packet.op == "close" then
        close(ply)
        return
    end
    if packet.op == "accept" and not session.confirmed then
        if now >= session.expires then
            close(ply, "Подтверждение истекло. Откройте редактор ещё раз.")
        else
            session.confirmed = true
            state(ply, session)
        end
        return
    end
    if not session.confirmed or now < (session.nextRequest or 0) then return end

    if packet.op == "reload" then
        session.nextRequest = now + .2
        state(ply, session, "Загружены сохранённые параметры.")
    elseif packet.op == "save" then
        session.nextRequest = now + .6
        if type(packet.settings) ~= "table" then return end
        local applied, message = P.ApplyConfigPatch({gslpe = packet.settings}, packet.revision, ply)
        if applied then state(ply, session, message)
        else
            send(ply, session, "error", {
                message = message, stale = packet.revision ~= P.Revision, readOnly = P.ConfigReadOnly
            })
        end
    end
end)

concommand.Add("atg_gslpe_edit", function(ply) P.OpenEngineEditor(ply) end)
hook.Add("PlayerSay", "ATG_gSLPE_Editor", function(ply, text)
    local command = string.Trim(string.lower(text))
    if command == "!atg_edit" or command == "!gslpe_edit" then
        P.OpenEngineEditor(ply)
        return ""
    end
end)
hook.Add("ATG_DispatchAccessChanged", "ATG_gSLPE_Editor", function(ply)
    if IsValid(ply) then
        if not allowed(ply) then close(ply, "Доступ к редактору отозван.") end
        return
    end
    for player in pairs(sessions) do
        if not allowed(player) then close(player, "Доступ к редактору отозван.") end
    end
end)
hook.Add("PlayerDisconnected", "ATG_gSLPE_Editor", function(ply) sessions[ply] = nil end)
hook.Add("PreCleanupMap", "ATG_gSLPE_Editor", function()
    for ply in pairs(sessions) do close(ply, "Редактор закрыт при очистке карты.") end
end)
