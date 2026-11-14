--- Simple, non-blocking, TCP socket server that listens for
-- clients on a specific port and for each connection
-- polls for data.
--
-- @usage
--
--	local function on_data(data, ip, port, client)
--		print("Received", data, "from", ip)
--		return "My response"
--	end
--	
--	local function on_client_connected(ip, port, client)
--		print("Client", ip, "connected")
--	end
--	
--	local function on_client_disconnected(ip, port, client)
--		print("Client", ip, "disconnected")
--	end
--	
--	function init(self)
--		self.server = tcp_server.create(8190, on_data, on_client_connected, on_client_disconnected)
--		self.server.start()
--	end
--	
--	function final(self)
--		self.server.stop()
--	end
--	
--	function update(self, dt)
--		self.server.update()
--	end
--

local socket = require "socket"
local tcp_send_queue = require "defnet.tcp_send_queue"
local receive_buffer = require "defnet.tcp_receive_buffer"
local limits = require "defnet.limits"

local M = { TCP_SEND_CHUNK_SIZE = limits.io_chunk_bytes }

function M.create(port, on_data, on_client_connected, on_client_disconnected)
    assert(port, "You must provide a port")
    assert(on_data, "You must provide an on_data function")
    local server = {}
    local server_socket
    local clients, queues, buffers = {}, {}, {}
    local accept_tokens, accept_time = limits.accept_burst, socket.gettime()

    function server.remove_client(client)
        if not queues[client] then
            return
        end
        local ip, peer_port = client:getpeername()
        queues[client].clear()
        queues[client], buffers[client] = nil, nil
        for i, connection in ipairs(clients) do
            if connection == client then
                table.remove(clients, i)
                break
            end
        end
        client:close()
        if on_client_disconnected then
            on_client_disconnected(ip, peer_port, client)
        end
    end

    function server.start()
        local err
        server_socket, err = socket.bind("*", port)
        if not server_socket then
            return false, err
        end
        server_socket:settimeout(0)
        return true
    end

    function server.stop()
        if server_socket then
            server_socket:close()
            server_socket = nil
        end
        -- Shutdown does not run gameplay disconnect callbacks or advance a turn.
        for _, client in ipairs(clients) do
            queues[client].clear()
            client:close()
        end
        clients, queues, buffers = {}, {}, {}
    end

    function server.send(data, client)
        local queue = queues[client]
        if not queue then
            return false, "closed"
        end
        if #data > limits.message_bytes then
            server.remove_client(client)
            return false, "message_limit"
        end
        if queue.bytes() + #data > limits.queue_bytes then
            server.remove_client(client)
            return false, "queue_limit"
        end
        while queues[client] do
            local queued_bytes, largest_bytes, largest_client = 0, 0, nil
            for peer, pending in pairs(queues) do
                local size = pending.bytes()
                queued_bytes = queued_bytes + size
                if size > largest_bytes then
                    largest_bytes, largest_client = size, peer
                end
            end
            if queued_bytes + #data <= limits.total_queue_bytes then
                break
            end
            -- Remove the source of accumulation, not an empty healthy queue.
            -- Disconnect callbacks may broadcast, so recalculate afterwards.
            if not largest_client then return false, "queue_limit" end
            server.remove_client(largest_client)
        end
        if not queues[client] then return false, "queue_limit" end
        local ok, err = queue.add(data)
        if not ok then
            server.remove_client(client)
        end
        return ok, err
    end

    function server.broadcast(data)
        -- A failed enqueue can remove a peer and trigger another broadcast.
        local recipients = {}
        for _, client in ipairs(clients) do
            recipients[#recipients + 1] = client
        end
        for _, client in ipairs(recipients) do
            server.send(data, client)
        end
    end

    function server.urgent_send(data, client)
        local ok, err = server.send(data, client)
        if ok and queues[client] then
            ok, err = queues[client].send()
            if not ok and err ~= "timeout" then
                server.remove_client(client)
            end
        end
        return ok, err
    end

    function server.update()
        if not server_socket then
            return
        end
        local client = server_socket:accept()
        if client then
            local now = socket.gettime()
            accept_tokens = math.min(limits.accept_burst,
                accept_tokens + math.max(0, now - accept_time) * limits.accepts_per_second)
            accept_time = now
            local ip, peer_port = client:getpeername()
            if #clients >= limits.max_connections or accept_tokens < 1 or not ip then
                client:close()
            else
                accept_tokens = accept_tokens - 1
                client:settimeout(0)
                clients[#clients + 1] = client
                queues[client] = tcp_send_queue.create(client, M.TCP_SEND_CHUNK_SIZE)
                buffers[client] = receive_buffer.create(limits.command_bytes)
                if on_client_connected then
                    on_client_connected(ip, peer_port, client)
                end
            end
        end

        local readable = socket.select(clients, nil, 0)
        for _, peer in ipairs(readable) do
            for _ = 1, limits.io_chunks_per_update do
                if not buffers[peer] then
                    break
                end
                local data, err, partial = peer:receive(limits.io_chunk_bytes)
                local ok = buffers[peer].feed(data or partial or "", function(line)
                    local ip, peer_port = peer:getpeername()
                    local response = on_data(line, ip, peer_port, peer, function(reply)
                        return server.send(reply, peer)
                    end)
                    if response and queues[peer] then
                        server.send(response, peer)
                    end
                    return queues[peer] ~= nil
                end)
                if not ok or (err and err ~= "timeout") then
                    server.remove_client(peer)
                    break
                end
                if err then
                    break
                end
            end
        end

        local _, writable = socket.select(nil, clients, 0)
        for _, peer in ipairs(writable) do
            if queues[peer] then
                local ok, err = queues[peer].send()
                if not ok and err ~= "timeout" then
                    server.remove_client(peer)
                end
            end
        end
    end

    return server
end

return M
