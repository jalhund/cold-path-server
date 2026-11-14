local M = {}

-- LuaSocket's partial return belongs to the same line as the next read.
-- Keep fragments per peer and check the size before retaining or joining them.
function M.create(max_bytes)
    local parts, size = {}, 0
    local buffer = {}

    function buffer.feed(chunk, on_line)
        local offset = 1
        while offset <= #chunk do
            local newline = chunk:find("\n", offset, true)
            local part = chunk:sub(offset, newline and newline - 1 or #chunk)
            if size + #part > max_bytes then
                return nil, "message_limit"
            end
            size = size + #part
            parts[#parts + 1] = part
            if newline then
                local line = table.concat(parts):gsub("\r$", "")
                parts, size = {}, 0
                if on_line(line) == false then
                    return true
                end
                offset = newline + 1
            else
                if #parts >= 32 then
                    parts = { table.concat(parts) }
                end
                break
            end
        end
        return true
    end

    return buffer
end

return M
