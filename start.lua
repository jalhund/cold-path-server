require "environment"

-- A standalone deployment may override its listening port.
local function arg_value(name)
	if type(arg) ~= "table" then return nil end
	local pattern_name = name:gsub("(%W)", "%%%1")
	for i = 1, #arg do
		local inline = tostring(arg[i]):match("^%-%-" .. pattern_name .. "=(.*)$")
		if inline then return inline end
		if tostring(arg[i]) == "--" .. name then return arg[i + 1] end
	end
	return nil
end

local overridden_port = tonumber(arg_value("server-port"))
if overridden_port and overridden_port >= 1 and overridden_port <= 65535 then
	local server_settings = require "server_settings"
	server_settings.server_info.data.server_port = overridden_port
end

local validate_scenario = require "scripts.validate_scenario"
local scenario_selection = require "scripts.scenario_selection"
local selected_scenario = scenario_selection.load(arg)
original_game_data = selected_scenario.data
game_data = deepcopy(original_game_data)

debug_log("Start server:", true, selected_scenario.map, selected_scenario.scenario)

math.randomseed(os.time())

validate_scenario.validate(game_data)

if game_data.custom_map then
    print("custom map")
    load_adjacency(true, "maps/"..game_data.map..".map")
else
    load_adjacency()
end
local start_error = network.start(true)
if start_error then error(start_error) end

local ok, err = pcall(function()
	while not server_is_off do
		network.update()
		sleep(0.01)
	end
end)

if not ok then
	local file = io.open("server_crash", "a")
	if file then
		file:write(err.."\n")
		file:close()
	else
		print("file creation error")
	end
end
