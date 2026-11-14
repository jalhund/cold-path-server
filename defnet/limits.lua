-- Wire limits are per connection; a slow peer must not retain unlimited data.
-- Sizing sample: tests/network/measure_limits.py (initial worlds <= 64 KiB,
-- bundled Africa package <= 2.5 MB on the wire). Larger saves have finite caps.
local M = {
    command_bytes = 64 * 1024,
    message_bytes = 16 * 1024 * 1024,
    queue_bytes = 24 * 1024 * 1024,
    total_queue_bytes = 64 * 1024 * 1024,
    world_bytes = 8 * 1024 * 1024,
    decoded_bytes = 32 * 1024 * 1024,
    -- Africa's 56,025,184 geometry bytes fit with room for larger maps.
    map_geometry_bytes = 128 * 1024 * 1024,
    custom_map_hashes = 256,
    world_part_bytes = 768,
    io_chunk_bytes = 32768,
    io_chunks_per_update = 2,
    max_connections = 64,
    accepts_per_second = 8,
    accept_burst = 16,
    commands_per_second = 120,
    command_burst = 240,
    registration_seconds = 15,
}

return M
