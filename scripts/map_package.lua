local M = {}

local json = require "scripts.utils.json"

local MAGIC = "CPMP"
local VERSION = 1
local PACKAGE_KIND = "cold_path_map"
local package_cache = {}

function M.get_file_display_name(path)
    if type(path) ~= "string" then return nil end
    local file_name = path:gsub("\\", "/"):match("([^/]+)$")
    if not file_name then return nil end
    local name = file_name:gsub("%.[mM][aA][pP]$", "")
    return name:find("%S") and name or nil
end

local function normalize_path(path)
	if not path then
		return nil
	end
	local normalized = string.gsub(path, "\\", "/")
	return normalized
end

local function strip_trailing_slash(path)
	local normalized = normalize_path(path) or ""
	if normalized == "" or normalized == "/" then
		return normalized
	end
	local stripped = string.gsub(normalized, "/+$", "")
	return stripped
end

local function ensure_trailing_slash(path)
	local normalized = strip_trailing_slash(path)
	if normalized == "" then
		return ""
	end
	return normalized .. "/"
end

local function safe_open_file(path, mode)
	local file = io.open(path, mode)
	if file then
		return file
	end

	local normalized = string.gsub(path, "/", "\\")
	file = io.open(normalized, mode)
	if file then
		return file
	end

	normalized = string.gsub(path, "\\", "/")
	return io.open(normalized, mode)
end

local function read_file(path, mode)
	local file = safe_open_file(path, mode or "rb")
	if not file then
		if sys and sys.load_resource and (mode == nil or mode == "rb" or mode == "r") then
			local resource_path = normalize_path(path) or ""
			if resource_path:sub(1, 1) ~= "/" then
				resource_path = "/" .. resource_path
			end
			local ok, data = pcall(sys.load_resource, resource_path)
			if ok and data then
				return data
			end
		end
		return nil, "Error open file: " .. tostring(path)
	end

	local data = file:read("*a")
	file:close()
	return data
end

local function get_file_signature(path)
	if not lfs or not lfs.attributes then
		return nil
	end
	local normalized = normalize_path(path)
	local attributes = normalized and lfs.attributes(normalized) or nil
	if not attributes then
		return nil
	end
	return tostring(attributes.size or "") .. ":" .. tostring(attributes.modification or "")
end

local function write_file(path, data)
	local file = safe_open_file(path, "wb")
	if not file then
		return nil, "Error write file: " .. tostring(path)
	end

    local written, write_err = file:write(data)
    local closed, close_err = file:close()
    if not written or not closed then
        return nil, write_err or close_err or "Cannot write map package"
    end
    package_cache[normalize_path(path)] = nil
	return true
end

local function decode_u32(data, offset)
	local b1, b2, b3, b4 = string.byte(data, offset, offset + 3)
	if not b4 then
		return nil, nil, "Unexpected end of package header"
	end

	return (((b1 * 256) + b2) * 256 + b3) * 256 + b4, offset + 4
end

local function index_sections(manifest)
	local sections_by_id = {}
	for _, section in ipairs(manifest.sections or {}) do
		sections_by_id[section.id] = section
	end
	manifest.sections_by_id = sections_by_id
	return manifest
end

local function validate_sections(manifest, payload_size)
    if type(manifest.sections) ~= "table" or #manifest.sections == 0 then
        return nil, "Map package sections are missing"
    end
    local seen = {}
    for _, section in ipairs(manifest.sections) do
        if type(section) ~= "table" or type(section.id) ~= "string" or section.id == "" then
            return nil, "Invalid map package section id"
        end
        if seen[section.id] then
            return nil, "Duplicate map package section: " .. section.id
        end
        if type(section.offset) ~= "number" or section.offset < 0 or section.offset ~= math.floor(section.offset)
            or type(section.size) ~= "number" or section.size < 0 or section.size ~= math.floor(section.size) then
            return nil, "Invalid map package section bounds: " .. section.id
        end
        if section.offset + section.size > payload_size then
            return nil, "Map package section exceeds payload: " .. section.id
        end
        seen[section.id] = true
    end
    return true
end

function M.is_package_path(path)
	local normalized = normalize_path(path) or ""
	return normalized:lower():match("%.map$") ~= nil
end

function M.is_package_bytes(data)
	return type(data) == "string" and data:sub(1, #MAGIC) == MAGIC
end

function M.read_package_bytes(data)
	if not M.is_package_bytes(data) then
		return nil, "Invalid map package magic"
	end

	local offset = #MAGIC + 1
	local version = string.byte(data, offset)
	if not version then
		return nil, "Invalid map package version"
	end
	offset = offset + 1

	local manifest_size, next_offset, err = decode_u32(data, offset)
	if not manifest_size then
		return nil, err
	end
	offset = next_offset

	local manifest_json = data:sub(offset, offset + manifest_size - 1)
	if #manifest_json ~= manifest_size then
		return nil, "Invalid map package manifest size"
	end
	offset = offset + manifest_size

	local ok, manifest = pcall(json.decode, manifest_json)
	if not ok or type(manifest) ~= "table" then
		return nil, "Invalid map package manifest"
	end

	if manifest.kind ~= PACKAGE_KIND then
		return nil, "Unsupported map package kind"
	end
	if manifest.version ~= version or version ~= VERSION then
		return nil, "Map package version mismatch"
	end

    local sections_ok, sections_err = validate_sections(manifest, #data - offset + 1)
    if not sections_ok then
        return nil, sections_err
    end
	manifest = index_sections(manifest)

	return {
		version = version,
		manifest = manifest,
		payload_offset = offset,
		bytes = data
	}
end

function M.read_package(path)
	local normalized_path = normalize_path(path) or path
	local signature = get_file_signature(normalized_path)
	local cacheable = signature ~= nil
	local cached = package_cache[normalized_path]
	if cacheable and cached and cached.signature == signature then
		return cached.package_data
	end

	local data, err = read_file(normalized_path, "rb")
	if not data then
		return nil, err
	end

	local package_data, package_err = M.read_package_bytes(data)
	if not package_data then
		return nil, package_err
	end

	package_data.path = normalized_path
	if cacheable then
		package_cache[normalized_path] = {
			signature = signature,
			package_data = package_data
		}
	end
	return package_data
end

function M.read_section(package_data, section_id)
	if type(package_data) ~= "table" or type(package_data.manifest) ~= "table" then
		return nil, nil, "Package data is required"
	end

	local section = package_data.manifest.sections_by_id and package_data.manifest.sections_by_id[section_id] or nil
	if not section then
		return nil, nil, "Missing section: " .. tostring(section_id)
	end

	local start_offset = package_data.payload_offset + section.offset
	local finish_offset = start_offset + section.size - 1
	local bytes = package_data.bytes:sub(start_offset, finish_offset)
	if #bytes ~= section.size then
		return nil, nil, "Invalid section size: " .. tostring(section_id)
	end

	return bytes, section
end

function M.read_section_bytes(path, section_id)
	local package_data, err = M.read_package(path)
	if not package_data then
		return nil, err
	end

	local bytes, _, section_err = M.read_section(package_data, section_id)
	if not bytes then
		return nil, section_err
	end

	return bytes
end

function M.read_json_section(path, section_id)
	local raw, err = M.read_section_bytes(path, section_id)
	if not raw then
		return nil, err
	end

	local ok, data = pcall(json.decode, raw)
	if not ok or type(data) ~= "table" then
		return nil, "Invalid JSON section: " .. tostring(section_id)
	end

	return data
end

local function finite_number(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function positive_integer(value)
    return finite_number(value) and value >= 1 and value == math.floor(value)
end

local function pair(value)
    return type(value) == "table" and #value == 2
        and finite_number(value[1]) and finite_number(value[2])
end

local function validate_geometry(package_data, info, offsets, maximum)
    local count = info.num_of_provinces
    if not positive_integer(count) or not pair(info.size) or info.size[1] <= 0 or info.size[2] <= 0
        or type(info.provinces) ~= "table" or #info.provinces ~= count or #offsets ~= count then
        return false
    end
    local size = 0
    for i = 1, count do
        local province = info.provinces[i]
        if type(province) ~= "table" or not pair(province.position) or not pair(province.size)
            or not positive_integer(province.size[1]) or not positive_integer(province.size[2])
            or province.size[1] > 4096 or province.size[2] > 4096 or not pair(offsets[i]) then
            return false
        end
        local pixels = province.size[1] * province.size[2]
        if province.generated_size ~= pixels or province.blurred_size ~= pixels then return false end
        size = size + pixels * 2
        if maximum and size > maximum then return false end
    end
    -- Every offset is later indexed as a coordinate pair, including extra keys.
    for id, offset in pairs(offsets) do
        if not positive_integer(id) or id > count or not pair(offset) then return false end
    end
    local blob = M.read_section(package_data, "province_data")
    if info.province_data_uncompressed_size ~= nil and info.province_data_uncompressed_size ~= size then
        return false
    end
    if info.province_data_compression == "zlib" then
        if info.province_data_uncompressed_size ~= size
            or (info.province_data_compressed_size ~= nil and info.province_data_compressed_size ~= #blob) then
            return false
        end
        -- Network admission validates the compressed geometry before publishing a world.
        -- The native decoder enforces this expected size while expanding, not afterwards.
        if maximum then
            if not drawpixels or not drawpixels.inflate then return false end
            local ok, bytes = pcall(drawpixels.inflate, blob, size)
            if not ok or type(bytes) ~= "string" or #bytes ~= size then return false end
        end
    elseif info.province_data_compression ~= nil and info.province_data_compression ~= ""
        or #blob ~= size then
        return false
    end
    local adjacency = M.read_section(package_data, "adjacency")
    local seen = {}
    for line in adjacency:gmatch("[^\n]+") do
        local first = true
        for token in line:gmatch("%S+") do
            local id = tonumber(token)
            if not positive_integer(id) or id > count then return false end
            if first then
                if seen[id] then return false end
                seen[id], first = true, false
            end
        end
    end
    for i = 1, count do if not seen[i] then return false end end
    return true
end

function M.validate_custom_map(package_data, maximum_geometry_bytes)
    local required = { "map_info", "offsets", "adjacency", "generated_scenario", "province_data" }
    for _, section_id in ipairs(required) do
        local bytes, _, err = M.read_section(package_data, section_id)
        if not bytes or #bytes == 0 then
            return nil, err or ("Empty map package section: " .. section_id)
        end
    end
    local info_bytes = M.read_section(package_data, "map_info")
    local scenario_bytes = M.read_section(package_data, "generated_scenario")
    local offsets_bytes = M.read_section(package_data, "offsets")
    local info_ok, info = pcall(json.decode, info_bytes)
    local scenario_ok, scenario = pcall(json.decode, scenario_bytes)
    local offsets_ok, offsets = pcall(json.decode, offsets_bytes)
    if not info_ok or type(info) ~= "table" or type(info.id) ~= "string" or info.id == "" then
        return nil, "Invalid map_info section"
    end
    if not offsets_ok or type(offsets) ~= "table" then
        return nil, "Invalid offsets section"
    end
    if not validate_geometry(package_data, info, offsets, maximum_geometry_bytes) then
        return nil, "Invalid map geometry or adjacency"
    end
    if not scenario_ok or type(scenario) ~= "table" or type(scenario.id) ~= "string" or scenario.id == ""
        or type(scenario.lands) ~= "table" or type(scenario.provinces) ~= "table" then
        return nil, "Invalid generated_scenario section"
    end
    if scenario.map ~= info.id or (package_data.manifest.map_id and package_data.manifest.map_id ~= info.id) then
        return nil, "Map package id does not match scenario or map_info"
    end
    local map_name = package_data.manifest.map_name
    if map_name ~= nil and (type(map_name) ~= "string" or map_name == "") then
        return nil, "Invalid map package name"
    end
    if map_name and ((info.map_name and info.map_name ~= map_name)
        or (scenario.map_name and scenario.map_name ~= map_name)) then
        return nil, "Map package name does not match map_info or scenario"
    end
    return info
end

function M.file_exists(path, mode)
	local file = safe_open_file(path, mode or "rb")
	if not file then
		return false
	end
	file:close()
	return true
end

function M.ensure_directory(path)
	local normalized = strip_trailing_slash(path)
	if normalized == "" then
		return true
	end

	local attributes = lfs.attributes(normalized)
	if attributes and attributes.mode == "directory" then
		return true
	end

	local parent = normalized:match("^(.*)/[^/]+$")
	if parent and parent ~= normalized then
		local ok, err = M.ensure_directory(parent)
		if not ok then
			return nil, err
		end
	end

	local ok, err = lfs.mkdir(normalized)
	if ok or lfs.attributes(normalized, "mode") == "directory" then
		return true
	end

	return nil, err or ("Error create directory: " .. tostring(normalized))
end

local function scan_map_package_files(root_path)
	local root = ensure_trailing_slash(root_path or "")
	local scan_root = root ~= "" and strip_trailing_slash(root) or "."
	local files = {}

	local attributes = lfs.attributes(scan_root)
	if not attributes or attributes.mode ~= "directory" then
		return root, files
	end

	for entry in lfs.dir(scan_root) do
		if entry ~= "." and entry ~= ".." and entry:lower():match("%.map$") then
			files[#files + 1] = entry
		end
	end

	table.sort(files, function(a, b)
		local a_name = a:lower()
		local b_name = b:lower()
		if a_name == "exported_map.map" then
			return true
		end
		if b_name == "exported_map.map" then
			return false
		end
		return a_name < b_name
	end)

	return root, files
end

function M.find_map_package_path(root_path)
	local root, files = scan_map_package_files(root_path)
	if #files == 0 then
		return nil
	end
	return root .. files[1]
end

function M.find_all_map_package_paths(root_path)
	local root, files = scan_map_package_files(root_path)
	local paths = {}
	for _, entry in ipairs(files) do
		paths[#paths + 1] = root .. entry
	end
	return paths
end

function M.write_package_bytes(path, bytes)
	return write_file(path, bytes)
end

function M.normalize_path(path)
	return normalize_path(path)
end

function M.ensure_trailing_slash(path)
	return ensure_trailing_slash(path)
end

return M
