"""Standalone LuaJIT checks, with LuaSocket calls backed by loopback Python sockets.

Run: python tests/standalone_test.py
Requires lupa. No Defold, production services or existing runtime data are used.
"""
import base64
import json
import os
from pathlib import Path
import select
import socket
import tempfile
import time
import unittest

from lupa.luajit21 import LuaRuntime


ROOT = Path(__file__).resolve().parents[1]


class NativeSocket:
    def __init__(self, native=None):
        self.socket = native or socket.socket()

    def settimeout(self, value):
        self.socket.settimeout(value)
        return True

    def accept(self):
        try:
            peer, _ = self.socket.accept()
            return NativeSocket(peer), None
        except BlockingIOError:
            return None, b"timeout"

    def getpeername(self):
        host, port = self.socket.getpeername()
        return host.encode(), port

    def send(self, data, first, last):
        try:
            return first + self.socket.send(data[first - 1:last]) - 1
        except BlockingIOError:
            return None, b"timeout", first - 1
        except OSError:
            return None, b"closed", first - 1

    def receive(self, size):
        try:
            data = self.socket.recv(size)
            if not data:
                return None, b"closed", b""
            return (data, None, None) if len(data) == size else (None, b"timeout", data)
        except BlockingIOError:
            return None, b"timeout", b""
        except OSError:
            return None, b"closed", b""

    def close(self):
        self.socket.close()
        return True


WORLD = b'''
game_data = {id="standalone_test",map="europe",year=2026,lands={},provinces={}}
for _, id in ipairs({"A","B","C"}) do
    game_data.lands[id]={name=id,capital=id,color={20,40,60}}
    for _, suffix in ipairs({"","_land","_other"}) do
        game_data.provinces[id..suffix]={o=id,p=40000,a={},b={},l_a=0}
    end
end
game_data.lands.Undeveloped_land={name="undeveloped_land",color={0,0,0}}
require("scripts.validate_scenario").validate(game_data)
game_data.step=42
for _, country in pairs(game_data.lands) do country.ideology="military_junta" end
local payload={}
for i=1,20000 do payload[i]=string.format("province-%d|%d",i,(i*7919)%104729) end
game_data.test_payload=table.concat(payload,";")
original_game_data=deepcopy(game_data)
adjacency_map={}
for province in pairs(game_data.provinces) do adjacency_map[province]={} end
'''


class StandaloneTests(unittest.TestCase):
    def setUp(self):
        self.previous_directory = Path.cwd()
        self.directory = tempfile.TemporaryDirectory(prefix="cold-path-standalone-")
        os.chdir(self.directory.name)
        Path("db").mkdir()
        for name in ("admins.dat", "banned.dat", "banned_ip.dat"):
            Path(name).touch()
        self.lua = LuaRuntime(encoding=None, unpack_returned_tuples=True)
        self.sockets = []
        self.clients = []
        self.messages = {}
        self.buffers = {}
        self.closed = set()
        self.lua.execute(b'package.path=... .. "/?.lua;" .. package.path', ROOT.as_posix().encode())
        self.lua.globals()[b"py_clock"] = time.monotonic

        def bind(_host, port):
            native = NativeSocket()
            native.socket.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            native.socket.bind(("127.0.0.1", port))
            native.socket.listen()
            self.sockets.append(native)
            return native

        def socket_select(readers, writers, timeout):
            read = list(readers.values()) if readers is not None else []
            write = list(writers.values()) if writers is not None else []
            by_socket = {item[b"native"].socket: item for item in read + write}
            if read or write:
                ready_read, ready_write, _ = select.select(
                    [item[b"native"].socket for item in read],
                    [item[b"native"].socket for item in write], [], timeout)
            else:
                ready_read, ready_write = [], []
            return (self.lua.table_from([by_socket[item] for item in ready_read]),
                    self.lua.table_from([by_socket[item] for item in ready_write]))

        self.lua.globals()[b"py_bind"] = bind
        self.lua.globals()[b"py_select"] = socket_select
        plugins = sorted((ROOT / "core/server/plugins").glob("*.lua"))
        self.lua.globals()[b"plugin_paths"] = self.lua.table_from(
            [("core/server/plugins/" + path.name).encode() for path in plugins])
        self.lua.globals()[b"source_root"] = ROOT.as_posix().encode()
        self.lua.execute(b'''
            local function wrap(native)
                local peer={native=native}
                function peer:settimeout(v) return self.native.settimeout(v) end
                function peer:getpeername() return self.native.getpeername() end
                function peer:send(data,first,last) return self.native.send(data,first,last) end
                function peer:receive(size) return self.native.receive(size) end
                function peer:close() return self.native.close() end
                function peer:accept()
                    local native,err=self.native.accept()
                    if native then return wrap(native) end
                    return nil,err
                end
                return peer
            end
            package.loaded.socket={gettime=function() return py_clock() end,select=py_select,
                bind=function(host,port) return wrap(py_bind(host,port)) end,
                sleep=function() end}
            package.loaded.ssl={}
            -- Stand in for the Linux find command, without invoking Windows find.
            io.popen=function(command)
                assert(command=='find "core/server/plugins/" -type f -name "*.lua"')
                return {lines=function()
                    local i=0
                    return function() i=i+1;return plugin_paths[i] end
                end}
            end
            local open=io.open
            io.open=function(path,mode)
                local file,err=open(path,mode)
                if not file and path:match("^assets/") and (not mode or mode:match("^r")) then
                    return open(source_root.."/"..path,mode)
                end
                return file,err
            end
            print=function() end
            require "environment"
        ''')

    def tearDown(self):
        try:
            self.lua.execute(b'network.final()')
        finally:
            for peer in self.clients:
                peer.close()
            for peer in self.sockets:
                peer.close()
            os.chdir(self.previous_directory)
            self.directory.cleanup()

    def pump(self, predicate, seconds=3):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            self.lua.execute(b'network.update()')
            for peer in self.clients:
                try:
                    data = peer.recv(65536)
                except BlockingIOError:
                    continue
                if not data:
                    self.closed.add(peer)
                    continue
                self.buffers[peer] += data
                while b"\n" in self.buffers[peer]:
                    frame, self.buffers[peer] = self.buffers[peer].split(b"\n", 1)
                    if b"`" in frame:
                        kind, payload = frame.split(b"`", 1)
                        self.messages[peer].append((kind, payload))
            if predicate():
                return
            time.sleep(0.001)
        errors = Path("error.dat").read_text() if Path("error.dat").exists() else ""
        self.fail("standalone server did not reach the expected state: " + errors)

    def send(self, peer, kind, data):
        peer.sendall(kind.encode() + b"`" + json.dumps(data).encode() + b"\n")

    def join(self, name, version="22.0"):
        peer = socket.create_connection(("127.0.0.1", self.port))
        peer.setblocking(False)
        self.clients.append(peer)
        self.messages[peer], self.buffers[peer] = [], b""
        self.send(peer, "introduce", dict(name=name, uuid=name[0] * 56,
                  version=version, unique_id=name, device="Linux", custom_maps=[]))
        self.pump(lambda: any(kind in (b"welcome", b"kick") for kind, _ in self.messages[peer]))
        if version.startswith("22."):
            self.assertTrue(any(kind == b"welcome" for kind, _ in self.messages[peer]), self.messages[peer])
        return peer

    def snapshot(self, peer):
        parts = []
        for kind, payload in reversed(self.messages[peer]):
            if kind == b"game_data":
                parts.append(payload)
            elif kind == b"game_data_info" and parts:
                packed = base64.b64decode(b"".join(reversed(parts)))
                plain = self.lua.eval(b'require("scripts.utils.lualzw").decompress')(packed)
                return json.loads(plain)
        self.fail("world snapshot not received")

    def start_fixture(self):
        self.lua.execute(WORLD)
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        self.port = probe.getsockname()[1]
        probe.close()
        self.lua.execute(b'require("server_settings").server_info.data.server_port=...; assert(network.start(true)==nil)', self.port)

    def test_syntax_and_headless_bootstrap(self):
        compile_lua = self.lua.eval(b'function(text,name) local fn,err=loadstring(text,name);assert(fn,err) end')
        paths = list(ROOT.rglob("*.lua"))
        for path in paths:
            if ".git" not in path.parts:
                compile_lua(path.read_bytes(), str(path).encode())
        self.lua.execute(b'assert(require("server_settings").SERVER_VERSION==22);assert(lang("missing")=="missing")')
        self.lua.execute(b'''
            local selection=require "scripts.scenario_selection"
            for _,item in ipairs({
                {"europe","millenium"},{"europe","great_northern_war"},
                {"europe","crimean_war"},{"europe","wwi"},
                {"europe_remastered","great_northern_war_remastered"},
                {"europe_remastered","crimean_war_remastered"},
                {"europe_remastered","before_storm"}
            }) do
                local selected=selection.load({"--map",item[1],"--scenario",item[2]})
                assert(selected.map==item[1] and selected.scenario==item[2])
                game_data=deepcopy(selected.data)
                require("scripts.validate_scenario").validate(game_data)
                load_adjacency()
                for id,country in pairs(game_data.lands) do
                    if not country.defeated and country.capital then
                        assert(game_data.provinces[country.capital].o==id)
                    end
                end
                for province in pairs(game_data.provinces) do
                    assert(adjacency_map[province],tostring(province))
                end
            end
            local ticks=0
            socket.sleep=function() ticks=ticks+1;if ticks==3 then network.final() end end
        ''')
        probe = socket.socket()
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
        probe.close()
        self.lua.globals()[b"arg"] = self.lua.table_from([b"--server-port", str(port).encode()])
        self.lua.execute((ROOT / "start.lua").read_bytes(), name="start.lua")
        self.assertFalse(Path("server_crash").exists())
        self.assertTrue(self.lua.eval(b'server_is_off'))

    def test_clients_commands_vassal_turn_and_restart(self):
        self.start_fixture()
        old = self.join("Old", "21.99")
        reason = next(json.loads(payload)["reason"] for kind, payload in self.messages[old] if kind == b"kick")
        self.assertIn("Server version: 22", reason)
        first, second = self.join("First"), self.join("Second")
        initial = self.snapshot(first)
        actor = initial["player_land"]
        self.assertEqual(initial["test_payload"].encode(), self.lua.eval(b'game_data.test_payload'))
        self.send(first, "in_game", {})
        self.send(second, "in_game", {})
        self.send(first, "create_vassal", dict(land=actor, province=actor + "_land", name="New vassal", color=[12, 34, 56]))
        self.pump(lambda: any(kind == b"vassal_created" for kind, _ in self.messages[first]))
        for peer in (first, second):
            self.pump(lambda: any(kind == b"vassal_created" for kind, _ in self.messages[peer]))
            world = self.snapshot(peer)
            self.assertEqual(world["lands"][actor + "_0"]["vassal"], actor)
            self.assertEqual(world["provinces"][actor + "_land"]["o"], actor + "_0")
        other = self.snapshot(second)["player_land"]
        self.send(first, "set_tax", dict(land=actor, tax=0.2))
        self.pump(lambda: self.lua.eval(b'game_data.lands[...].tax', actor.encode()) == 0.2)
        rogue = self.join("Rogue")
        self.assertNotEqual(self.snapshot(rogue)["player_land"], other)
        self.send(rogue, "create_vassal", dict(land=other, province=other + "_land", name="Forged", color=[1, 2, 3]))
        self.pump(lambda: rogue in self.closed or any(kind == b"kick" for kind, _ in self.messages[rogue]))
        self.assertFalse(self.lua.eval(b'game_data.lands[...]~=nil', (other + "_0").encode()))
        self.send(first, "ready", {})
        self.send(second, "ready", {})
        self.pump(lambda: self.lua.eval(b'game_data.step') == 43)
        self.assertFalse(Path("error.dat").exists(), Path("error.dat").read_text() if Path("error.dat").exists() else "")
        self.lua.execute(b'network.final();assert(network.start(true)==nil)')
        restored = self.join("Return")
        self.assertEqual(self.snapshot(restored)["step"], 43)


if __name__ == "__main__":
    unittest.main(verbosity=2)
