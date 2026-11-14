-- Validate the wire contract before plugins or gameplay can mutate state.
-- Gameplay availability remains in anticheat/core; identity comes from the peer.
local M = {}
local json = require "scripts.utils.json"
local banners = require "scripts.country_banners"
local limits = require "defnet.limits"

local function text(value, maximum)
    return type(value) == "string" and #value <= maximum and not value:find("%c")
end

local function number(value, minimum, maximum)
    return type(value) == "number" and value == value and value ~= math.huge
        and value ~= -math.huge and value >= minimum and value <= maximum
end

local function integer(value)
    return number(value, 0, 9007199254740991) and value == math.floor(value)
end

local function land(value)
    return text(value, 256) and game_data.lands[value] ~= nil
end

local function province(value)
    return (text(value, 256) or integer(value)) and game_data.provinces[value] ~= nil
end

local function list(value, maximum, validate)
    if type(value) ~= "table" then return false end
    local count = 0
    for key, item in pairs(value) do
        if not integer(key) or key < 1 or key > maximum or not validate(item, key) then
            return false
        end
        count = count + 1
    end
    return count == #value
end

local function trade_list(value, owner)
    -- Six chosen items plus the header and up to three mirrored treaties.
    return list(value, 10, function(entry, index)
        if type(entry) ~= "table" then return false end
        local item, v = entry.item, entry.value
        if index == 1 then
            return item == "player_header" or item == "civilization_header"
        elseif item == "peace" or item == "pact" or item == "alliance" then
            return v == ""
        elseif item == "gold" or item == "per_turn" then
            return number(v, 0, 9007199254740991)
        elseif item == "declare_war" then
            return land(v) and v ~= owner
        elseif item == "province" then
            return province(v) and game_data.provinces[v].o == owner
        elseif item == "resource" and text(v, 128) then
            local resource, count = v:match("^([%a_]+):(%d+)$")
            return resource and integer(tonumber(count))
                and game_data.lands[owner].resources[resource] ~= nil
        end
        return false
    end) and #value >= 1
end

local positive = function(v) return integer(v) and v > 0 end
local fraction = function(v) return number(v, 0, 1) end
local building = function(v) return text(v, 128) and get_building_data(v) ~= nil end
local schemas = {
    create_vassal = { province = province,
        name = function(v) return text(v, 256) and #v > 0 end,
        color = function(v)
            return list(v, 3, function(c) return integer(c) and c <= 255 end) and #v == 3
        end },
    recruit = { province = province, percent = integer },
    move = { from = province, to = province, amount = integer },
    dissolve = { province = province, percent = fraction },
    shell = { from = province, to = province, count = function(v)
        return number(v, 0, 9007199254740991)
    end },
    air_attack = { from = province, to = province },
    tank = { from = province, to = province },
    drone = { from = province, to = province },
    chemical_weapon = { from = province, to = province },
    nuclear_weapon = { province = province },
    select_technology = { technology = function(v) return text(v, 128) and technology_data[v] ~= nil end },
    open_skill = { skill = function(v) return text(v, 128) and skills_data[v] ~= nil end },
    set_tax = { tax = fraction },
    set_counter_intelligence = { value = function(v)
        return number(v, game_values.espionage.counter_intelligence_min,
            game_values.espionage.counter_intelligence_max)
    end },
    espionage = { target_province = province, op = function(v)
        return v == "scout_troops" or v == "sabotage_building"
            or v == "steal_technology" or v == "incite_rebellion"
    end },
    set_ideology = { ideology = function(v) return text(v, 128) end },
    build = { province = province, building_id = building },
    destroy = { province = province, building_id = building },
    urge_allies = { enemy = land },
    accept_offer = { offer_id = positive },
    change_country_name = { new_name = function(v) return text(v, 256) and #v > 0 end },
    change_country_color = { new_color = function(v)
        return list(v, 3, function(c) return integer(c) and c <= 255 end) and #v == 3
    end },
    change_country_banner = { new_banner = function(v)
        if v == nil then return true end -- Existing UI uses nil for the default flag.
        for _, id in ipairs(banners) do if v == id then return true end end
        return false
    end },
}
local diplomacy = { peace = true, pact = true, war = true, alliance = true,
    break_alliance = true, vassal = true, trade = true, support_revolt = true }
local control = { ready = true, in_game = true, get_game_files = true, pong = true }

function M.decode(wire)
    local kind, body = wire:match("^([%w_]+)`(.*)$")
    if not kind then return nil end
    -- Bound JSON nesting before the recursive decoder, respecting quoted strings.
    local depth, quoted, escaped = 0, false, false
    for i = 1, #body do
        local c = body:sub(i, i)
        if quoted then
            if escaped then escaped = false
            elseif c == "\\" then escaped = true
            elseif c == '"' then quoted = false end
        elseif c == '"' then quoted = true
        elseif c == "{" or c == "[" then
            depth = depth + 1
            if depth > 16 then return nil end
        elseif c == "}" or c == "]" then depth = depth - 1 end
    end
    local ok, data = pcall(json.decode, body)
    if not ok then return nil end
    return { type = kind, data = data }
end

function M.validate(message, peer)
    if not message or not peer then return false end
    local kind, data = message.type, message.data
    if kind == "ping" then return data == nil or type(data) == "table" end
    if control[kind] and data == nil then data = {}; message.data = data end
    if type(data) ~= "table" then return false end
    if kind == "get_server_info" then
        return text(data.server_ip, 256)
    elseif kind == "introduce" then
        local login = data.login_data
        return peer.state == "connected" and text(data.name, 256) and #data.name > 0
            and text(data.uuid, 56) and #data.uuid == 56
            and text(data.version, 32) and data.version:match("^%d+%.%d+$") ~= nil
            and text(data.unique_id or "", 128) and text(data.device or "", 64)
            and (data.elapsed_time == nil or type(data.elapsed_time) == "string" and #data.elapsed_time <= 256)
            and (data.shadow_land == nil or text(data.shadow_land, 256))
            and list(data.custom_maps, limits.custom_map_hashes, function(v) return text(v, 128) end)
            and (login == nil or type(login) == "table"
                and (login.package_name == nil or text(login.package_name, 256))
                and (login.installed_from_market == nil or type(login.installed_from_market) == "boolean"))
    end
    if peer.state == "observer" then return kind == "pong" end
    if peer.state ~= "in_game" or not land(peer.civilization) then return false end
    local actor = peer.civilization
    if control[kind] then return true end
    if kind == "cmd" then return text(data.cmd, 4096) end
    if kind == "add_chat_message" then return text(data.text, 4096) end
    if kind == "tracked_province" then return province(data.province) end
    if diplomacy[kind] then
        if data.from ~= nil and data.from ~= actor then return false end
        if not land(data.to) or data.to == actor then return false end
        if kind == "trade" then
            return trade_list(data.from_list, actor) and trade_list(data.to_list, data.to)
        elseif kind == "support_revolt" then
            if not number(data.value, 0, 9007199254740991) then return false end
            data.from = actor
        end
        return true
    elseif kind == "revolt" or kind == "independence" then
        return land(data.owner) and land(data.vassal)
            and (kind == "revolt" and data.vassal == actor
                or kind == "independence" and data.owner == actor)
            and game_data.lands[data.vassal].vassal == data.owner
    end
    local schema = schemas[kind]
    if not schema or data.land ~= actor then return false end
    for key, validate in pairs(schema) do
        if not validate(data[key]) then return false end
    end
    data.land = actor
    if kind == "recruit" or kind == "build" or kind == "destroy" then
        return game_data.provinces[data.province].o == actor
    elseif kind == "air_attack" or kind == "chemical_weapon" then
        return game_data.provinces[data.from].o == actor
    elseif kind == "espionage" and data.chosen_building ~= nil then
        local espionage = require "core.espionage"
        if data.op ~= "sabotage_building" or not building(data.chosen_building) then return false end
        for _, id in ipairs(espionage.sabotageable_buildings(data.target_province)) do
            if id == data.chosen_building then return true end
        end
        return false
    end
    return true
end

return M
