-- @project ../projects/described-ecu-demo/described-ecu-demo.blobnet
-- diag_described.lua — a simulated ECU that answers as blobly_emb DESCRIBES it: zone_a of
-- system_full, whose project block gives only its addresses. Its DIDs, their gates, the services,
-- 0x27, the parameter and the routines come from projects/described-ecu-demo/nodes/zone_a/ecu.toml,
-- so every answer below is the one the real zone_a gives (the cross-check in docs/simulation.md) —
-- but the I/O control, which is the demo's own, and what a routine's application would find out.
--   scripts/runtests.sh tests/diag_described.lua

local function diag() return uds.open("edge", { tx = 0x7C0, rx = 0x7C8 }) end
local function u16(v) return frombytes({ (v >> 8) & 0xFF, v & 0xFF }) end

test("the description's values, at their real sizes", function()
  local d = diag()
  d:session(0x01)
  check.equal(d:read_did(0xF190), "BLOBLY-ZONE_A-H723") -- 18 bytes: multi-frame
  check.equal(tohex(d:read_did(0x0110)), "01 68")       -- SteerLimit's default, 360
  check.equal(tohex(d:read_did(0x0111)), "00")          -- uncoded
  check.equal(tohex(d:read_did(0x0102)), "00")
end)

test("a live DID reads the simulated signal", function()
  local d = diag()
  sleep_ms(120) -- a SteeringFrame or two out
  check.equal(tohex(d:read_did(0xF1A0)), "00 00 00 B4") -- the generator's 180, u32 big-endian
end)

test("a gated write needs the extended session and level 1", function()
  local d = diag()
  d:session(0x01)
  check.nrc(0x31, function() d:write_did(0x0102, fromhex("05")) end) -- not writable in default
  check.nrc(0x7F, function() d:security_access(1) end)             -- 0x27 only outside default
  d:session(0x03)
  check.nrc(0x33, function() d:write_did(0x0102, fromhex("05")) end) -- locked
  d:security_access(1) -- the description names the reference key
  check.nrc(0x13, function() d:write_did(0x0102, fromhex("00 00")) end) -- a one-byte DID
  check.equal(tohex(d:read_did(0x0102)), "00")                          -- kept, at its size
  d:write_did(0x0102, fromhex("05"))
  check.equal(tohex(d:read_did(0x0102)), "05")
  d:write_did(0x0102, fromhex("00"))
  d:session(0x01) -- relocks
  check.nrc(0x31, function() d:write_did(0x0102, fromhex("05")) end)
end)

test("a parameter is written within its range", function()
  local d = diag()
  d:session(0x03)
  d:security_access(1)
  check.nrc(0x31, function() d:write_did(0x0110, u16(400)) end)      -- over the range's 360
  check.nrc(0x13, function() d:write_did(0x0110, fromhex("01")) end) -- a u16 is two bytes
  d:write_did(0x0110, u16(100))
  check.equal(tohex(d:read_did(0x0110)), "00 64")
  check.equal(tohex(d:read_did(0x0111)), "01") -- coded
  d:session(0x01)
end)

test("a synchronous routine is done when its start is answered", function()
  local d = diag()
  d:session(0x01)
  check.nrc(0x31, function() d:routine(0x0201, "\x14") end) -- not in the default session
  d:session(0x03)
  check.equal(tohex(d:routine(0x0201, "\x14")), "02 00 00") -- done; no application, so its record is zeros
  check.nrc(0x13, function() d:routine(0x0201) end)         -- its option record is one byte
  check.nrc(0x12, function() d:routine(0x0201, nil, 2) end) -- it offers no stop
  check.nrc(0x31, function() d:routine(0x0300) end)         -- no such routine
  d:session(0x01)
end)

test("an asynchronous routine runs until it is stopped", function()
  local d = diag()
  d:session(0x03)
  check.nrc(0x33, function() d:routine(0x0202) end) -- level 1, locked
  d:security_access(1)
  check.equal(tohex(d:routine(0x0202)), "01")                -- running
  check.nrc(0x24, function() d:routine(0x0202) end)          -- it runs already
  check.equal(tohex(d:routine(0x0202, nil, 3)), "01 00 00")
  check.equal(tohex(d:routine(0x0202, nil, 2)), "03")        -- stopped
  check.equal(tohex(d:routine(0x0202, nil, 3)), "03 00 00")
  check.nrc(0x24, function() d:routine(0x0202, nil, 2) end)  -- nothing runs
  check.equal(tohex(d:routine(0x0202)), "01")
  d:session(0x03) -- a session entry stops it, and relocks
  d:security_access(1)
  check.equal(tohex(d:routine(0x0202, nil, 3)), "03 00 00")
  d:session(0x01)
end)

test("a tester takes the steering angle over, on the bus too", function()
  local d = diag()
  local function sent(deg) expect_signal("edge", 0x132, "SteeringAngle", deg, 1000) end
  d:session(0x01)
  check.nrc(0x7F, function() d:io_control(0xF1A0, 0x02) end) -- ISO: not in the default session
  d:session(0x03)
  check.equal(tohex(d:io_control(0xF1A0, 0x03, fromhex("00 00 00 2D"))), "00 00 00 2D")
  sent(45)
  check.equal(tohex(d:read_did(0xF1A0)), "00 00 00 2D")
  check.nrc(0x31, function() d:io_control(0xF1A0, 0x03, fromhex("00 00 01 69")) end) -- 361: over the DBC's 360
  check.nrc(0x31, function() d:io_control(0x0102, 0x00) end)                         -- no control declared
  d:io_control(0xF1A0, 0x00) -- given back
  sent(180)
  d:io_control(0xF1A0, 0x01) -- its start value
  sent(0)
  d:session(0x01) -- the default session gives it back
  sent(180)
end)

test("a service the node does not serve is refused", function()
  local d = diag()
  check.nrc(0x11, function() d:raw(fromhex("23 14 00 00 00 00 01")) end) -- ReadMemoryByAddress
  check.nrc(0x12, function() d:raw(fromhex("11 02")) end)       -- key-off-on: only 01 and 03
  check.equal(d:dtc_count(0xFF), 4) -- every declared fault, at its power-on status
end)
