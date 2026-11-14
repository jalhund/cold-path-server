-- Anticheat plugin. This plugin checks if players can take some action.
-- Example: Server received a command from the player to build some building. But the player doesn't have enough money
-- TODO: almost nothing has been done

local M = {}

local relations = require "core.relations"
local offers = require "core.offers"

local t = {}

local uses_movement_points = {
    recruit = true, move = true, dissolve = true, shell = true, air_attack = true,
}

local function is_water(province)
	return game_data.provinces[province].water
end

function t.recruit(land, province, amount)
	if not game_data.lands[land] or not game_data.provinces[province] then
		return false
	end
	return game_data.lands[land].ideology ~= "technocracy"
			and not is_water(province) and game_data.provinces[province].p - amount >= game_values.min_population
            and game_data.lands[land].money > 0
        and amount <= game_data.lands[land].money * army_functions.army_recruit_cost(land)
end

function t.move(land,from,to,amount)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
    return army_functions.get_army(from, land) >= amount
        and find_in_table(to, get_adjacency(from) or {})
        and relations.possible_move(land, from, to)
end

function t.dissolve(land, province, percent)
	if not game_data.lands[land] or not game_data.provinces[province] then
		return false
	end
	return army_functions.get_army(province, land) > 0 and percent >= 0 and percent <= 1
end

function t.shell(land, from, to, count)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
    return army_functions.get_army(from, land) > count
        and lume.match(game_data.lands[land].bonuses, function(bonus) return bonus[1] == "shell" end)
        and count <= game_data.lands[land].resources.weapons * game_values.shell_cost
        and find_in_table(to, get_adjacency(from) or {})
        and not lume.match(game_data.used_shell, function(shot)
            return shot[1] == land and shot[2] == from and shot[3] == to
        end)
        and relations.possible_shell(land, from, to)
end

function t.air_attack(land, from, to)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
    return not is_water(from) and game_data.provinces[from].b.aerodrome
        and air_available(land, from, to)
        and not lume.match(game_data.used_planes, function(flight)
            return flight[1] == land and flight[2] == from
        end)
end

local function tactical_attack(land, from, to, resource, used)
    return (game_data.lands[land].resources[resource] or 0) > 0
        and game_data.provinces[from].o == land
        and find_in_table(from, get_adjacency(to) or {})
        and game_data.lands[game_data.provinces[to].o] ~= nil
        and relations.check_war(land, game_data.provinces[to].o)
        and not lume.match(used, function(attack)
            return attack[1] == land and attack[2] == to
        end)
end

function t.tank(land, from, to)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
    return tactical_attack(land, from, to, "tank", game_data.used_tank)
end

function t.drone(land, from, to)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
    return tactical_attack(land, from, to, "drone", game_data.used_drone or {})
end

function t.open_skill(land, skill)
	if not game_data.lands[land] or not skills_data[skill] then
		return false
	end
	return game_data.lands[land].skills >= skills_data[skill].cost and check_skill(skill, land) == "available"
end

function t.select_technology(land, technology)
	if not game_data.lands[land] or not technology_data[technology] then
		return false
	end
	return check_technology(technology, land) == "available"
end

function t.espionage(land, op, target_province)
    return require("core.espionage").availability(land, target_province, op).ok
end

function t.set_tax(land, tax)
	if not game_data.lands[land] then
		return false
	end
	return tax >= 0 and tax <= 1
end

function t.set_ideology(land, ideology)
	if not game_data.lands[land] then
		return false
	end
	local t = {
		"republic", "trade_republic", "democracy", "monarchy", "theocracy", "communism", "fascism", "anarchism", "technocracy", "military_junta"
	}
	return find_in_table(ideology, t) and ideology ~= game_data.lands[land].ideology and
			game_data.step - game_data.lands[land].changed_ideology >= game_values.ideology_cooldown
end

function t.build(land, province, building_id)
	if not game_data.lands[land] or not game_data.provinces[province] or not get_building_data(building_id) then
		return false
	end
    return not is_water(province) and available_building(land, province, building_id, true)
end

function t.destroy(land, province, building_id)
	if not game_data.lands[land] or not game_data.provinces[province] or not get_building_data(building_id) then
		return false
	end
	return not game_data.provinces[province].water and game_data.provinces[province].o == land and
			game_data.provinces[province].b[building_id]
end

function t.peace(from, to)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.pact(from, to)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.war(from, to)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.alliance(from, to)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.break_alliance(from, to)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.chemical_weapon(land, from, to)
	if not game_data.lands[land] or not game_data.provinces[from] or not game_data.provinces[to] then
		return false
	end
	return not is_water(from) and not is_water(to) and relations.check_war(game_data.provinces[to].o,
			game_data.provinces[from].o) and is_neighbour_province(to, game_data.provinces[from].o) and
            game_data.lands[game_data.provinces[from].o].resources.chemical_weapon > 0
        and not lume.match(game_data.used_chemical, function(attack)
            return attack[1] == land and attack[2] == to
        end)
end

function t.nuclear_weapon(land, province)
	if not game_data.lands[land] or not game_data.provinces[province] then
		return false
	end
	return not is_water(province) and relations.check_war(land, game_data.provinces[province].o) and
            game_data.lands[land].resources.uranium >= game_values.nuclear_weapon_cost_uranium
        and lume.match(game_data.lands[land].bonuses, function(bonus) return bonus[1] == "nuclear_weapon" end)
        and not lume.match(game_data.used_explosions, function(attack)
            return attack[1] == land and attack[2] == province
        end)
end

function t.vassal(land1, land2)
	if not game_data.lands[land1] or not game_data.lands[land2] then
		return false
	end
	return true
end

function t.revolt(owner, vassal)
	if not game_data.lands[owner] or not game_data.lands[vassal] then
		return false
	end
	return game_data.lands[vassal].vassal == owner
end

function t.independence(owner, vassal)
	if not game_data.lands[owner] or not game_data.lands[vassal] then
		return false
	end
	return game_data.lands[vassal].vassal == owner
end

function t.trade(from, to, from_list, to_list)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return true
end

function t.urge_allies(land, enemy)
	if not game_data.lands[land] or not game_data.lands[enemy] then
		return false
	end
	return relations.check_war(land, enemy)
end

function t.support_revolt(from, to, value)
	if not game_data.lands[from] or not game_data.lands[to] then
		return false
	end
	return game_data.lands[from].money > value
end

function t.accept_offer(land, offer_id)
	if not game_data.lands[land] then
		return false
	end
	local offer = offers.get_offer_by_id(offer_id)
	return offer and offer[4] == land
end

function M.verify_action(action_id, ...)
	local arg = {...}
    if uses_movement_points[action_id] then
        local country = game_data.lands[arg[1]]
        if not country or country.movement_points <= 0 then return false end
    end
	if t[action_id] then
		local result = t[action_id](unpack(arg))
		pprint("anticheat: verify_action", action_id, arg, result)
		return result
	else
		return true
	end
end

return M
