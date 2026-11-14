local M = {}
local limits = require "defnet.limits"

--- Create a TCP send queue
-- @param client The TCP client used when sending data
-- @param chunk_size The maximum size of any data that will be
-- sent. Defaults to 10000. If data is added that is larger than this value it will
-- be split into multiple "chunks". Note that there is no guarantee
-- that all data in a chunk is sent in a single call. Individual
-- chunks may still be split into multiple TCP send calls.
-- @return The created queue instance
function M.create(client, chunk_size, max_bytes)
    assert(client, "You must provide a TCP client")

    chunk_size = chunk_size or 10000
    max_bytes = max_bytes or limits.queue_bytes

    local instance = {}

    local queue = {}
    local queued_bytes = 0

    function instance.clear()
        queue = {}
        queued_bytes = 0
    end

    function instance.bytes()
        return queued_bytes
    end

    function instance.add(data)
        assert(type(data) == "string", "You must provide a string")
        if queued_bytes + #data > max_bytes then
            return false, "queue_limit"
        end
        queued_bytes = queued_bytes + #data
        for i=1,#data,chunk_size do
            table.insert(queue, { data = data:sub(i, i + chunk_size - 1), sent_index = 0 })
        end
        return true
    end

    function instance.send()
        for _ = 1, limits.io_chunks_per_update do
            local first = queue[1]
            if not first then
                return true
            end

            local sent_index, err, sent_index_on_err = client:send(first.data, first.sent_index + 1, #first.data)
            if err then
                first.sent_index = sent_index_on_err or first.sent_index
                if first.sent_index == #first.data then
                    queued_bytes = queued_bytes - #first.data
                    table.remove(queue, 1)
                end
                return false, err
            end

            first.sent_index = sent_index
            if first.sent_index == #first.data then
                queued_bytes = queued_bytes - #first.data
                table.remove(queue, 1)
            end
        end
        return #queue == 0, "timeout"
    end

    return instance
end


return M
