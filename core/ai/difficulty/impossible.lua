local M = {}

local ai_data = require "core.ai.ai_data"
local core = require "core.core"
local army_functions = require "core.army_functions"
local ai_utils = require "core.ai.ai_utils"

M.recruit_cost_modifier = 0.15
M.maintenance_cost_modifier = 0.15
M.discontent_pay_off = 30
M.discontent_disperse = 35
M.discontent_independence = 40

-- impossible difficulty: attack provinces with smaller armies
local function select_target_province(list)
    local t = {}
    local max_army = 0
    for _, province in ipairs(list) do
        if not t[province] then
            local strength = math.max(0, army_functions.get_army(province))
                * army_functions.calc_provincial_defense(province)
            -- Non-finite strength would turn the reversed weight into NaN.
            if strength >= 0 and strength < math.huge then
                t[province] = strength + 1
                max_army = math.max(max_army, t[province])
            end
        end
    end
    if not next(t) then
        return nil
    end
    -- Reverse each distinct province once; pathfinding can repeat candidates.
    for province, strength in pairs(t) do
        t[province] = math.max(1, max_army - strength + 1)
    end
    return lume.weightedchoice(t)
end

function M.move_army(land, considered)
    local t = {}
    for k, v in pairs(game_data.lands[land].enemies) do
        t[v] = ai_utils.available_for_attack(land, v)
    end

    for key, val in pairs(game_data.lands[land].enemies) do
        if t[val] and val ~= "Undeveloped_land" or (lume.random() < ai_data.chance_conquer_undeveloped_land
                and is_neighbour(land, val)) then
            for k, v in pairs(game_data.provinces) do
                local a = army_functions.get_army(k, land)

                if a > 0 and not (considered and considered[k]) then
                    local path = get_path_to_specific_enemy_province(k, land, val, select_target_province)
                    if path and path[#path - 1] then
                        local amount = math.floor(a * lume.random(ai_data.min_move_army_percent, ai_data.max_move_army_percent))
                        if amount > 0 then
                            a = a - amount
                            core.move(land, k, path[#path-1], amount)
                        end
                    end
                end
            end
        end
    end
end

return M
