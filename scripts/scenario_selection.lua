local M = {}

local DEFAULT_MAP = "europe"
local DEFAULT_SCENARIO = "millenium"

local SCENARIOS = {
	europe = {
		millenium = "scripts.scenarios.europe.millenium",
		great_northern_war = "scripts.scenarios.europe.great_northern_war",
		crimean_war = "scripts.scenarios.europe.crimean_war",
		wwi = "scripts.scenarios.europe.wwi"
	},
	europe_remastered = {
		great_northern_war_remastered = "scripts.scenarios.europe_remastered.great_northern_war",
		crimean_war_remastered = "scripts.scenarios.europe_remastered.crimean_war_remastered",
		before_storm = "scripts.scenarios.europe_remastered.before_storm"
	}
}

local function argv_value(args, key)
	if type(args) ~= "table" then
		return nil
	end
	local flag = "--" .. key
	local inline_prefix = flag .. "="
	for i = 1, #args do
		local value = tostring(args[i])
		if value == flag then
			return args[i + 1]
		end
		if value:sub(1, #inline_prefix) == inline_prefix then
			return value:sub(#inline_prefix + 1)
		end
	end
	return nil
end

function M.load(args)
	local map = argv_value(args, "map") or DEFAULT_MAP
	local scenario = argv_value(args, "scenario") or DEFAULT_SCENARIO
	local path = SCENARIOS[map] and SCENARIOS[map][scenario]
	if not path then
		error("Unknown map/scenario: " .. tostring(map) .. "/" .. tostring(scenario))
	end
	return {
		map = map,
		scenario = scenario,
		data = require(path)
	}
end

return M
