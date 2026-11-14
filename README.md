# Cold Path Server Sources


Cold Path is turn-based multiplayer strategy game

You can start your own global server and play with players from all over the world.

The game server is highly customizable, you can customize it the way you want to create an interesting and unique server.


## How to use


Detailed guide versions:

[EN] https://book.denismakhortov.com/server/summary

[RU] https://book.denismakhortov.com/v/ru/server/summary


## Differences of this server from the built-in game


* "builtins.scripts.socket" to "socket" in require tcp_server.lua
* turn on plugins "essentials", "afk", "game_switch"
* move "admins.dat" from folder "server_data" to root
* remove save_system
* remove udp modules

## Current client compatibility

This source tree follows Cold Path 22.x (`SERVER_VERSION = 22`). Clients from
21.x cannot join it. Keep a separate 21.x server if those clients still need
access; changing the version check alone does not provide protocol compatibility.

The console keeps its own `environment.lua`, native LuaSocket transport,
LuaJIT FFI hashing, localization fallbacks, plugin update loop and performance
logging. Server name, listening port, turn duration, scenario selection and
administration data are deployment settings, not copies of the game defaults.

Run from the server directory with LuaJIT, LuaSocket (`socket`) and LuaSec
(`ssl`) available:

```sh
luajit start.lua --server-port 5555 --map europe --scenario millenium
```

Existing `admins.dat`, `banned.dat`, `banned_ip.dat`, `db/` and custom maps belong
to the deployment and must be retained when updating source files.

## Local checks

```sh
python tests/standalone_test.py
```

Requires Python with `lupa.luajit21`. Checks Lua syntax, the console startup,
scenario selection, 22.x admission and 21.x rejection, world transfer, vassal
creation, rejection of a forged command, a real gameplay turn and reconnection
after restarting the server. LuaSocket calls use real loopback Python sockets;
plugin discovery substitutes the Linux `find` output. Runtime files and the
administration database are created in a temporary directory. A deployment with
native LuaSocket/LuaSec still needs its own smoke check.


## Why doesn't this repository have a clear commit history?


The server is the core of the game with some scripts, this repository is not used for development. The commit history will not display the changes. The server is built from the source of the game
