-- @project ../projects/replay-withhold.blobnet
-- A replay leaves out the ids its row's `withhold:` lists, and says which ids of a recording carry
-- ISO-TP its database does not define (samples/diag-replay.log: Powertrain at 10 Hz beside a UDS
-- exchange on 0x7E0/0x7E8 and tester-present on 0x7DF).

local function drain(channel, quiet_ms)
  local got = {}
  while true do
    local f = bus.recv(channel, quiet_ms)
    if not f then return got end
    got[f.id] = (got[f.id] or 0) + 1
  end
end

test("the ids a row withholds are not replayed", function()
  drain("DIAG", 0)
  local r = replay.start("DIAG", { speed = 20 })
  check.equal(r.notes[1], "DIAG: 20 frames, 9 withheld; 9 withheld by id (0x7DF, 0x7E0, 0x7E8)")
  check.truthy(r:wait_done(5000), "the replay runs out")
  local got = drain("DIAG", 50)
  check.equal(got[0x100], 20)
  check.equal(got[0x7E0], nil)
  check.equal(got[0x7E8], nil)
  check.equal(got[0x7DF], nil)
  r:stop()
end)

test("a replay that withholds nothing names the diagnostics it plays blind", function()
  drain("BLIND", 0)
  local r = replay.start("BLIND", { speed = 20 })
  check.equal(r.notes[1], "BLIND: 29 frames, 0 withheld; ISO-TP on ids the database does not define, "
    .. "replayed blind beside the live ECU: 0x7DF, 0x7E0, 0x7E8 (answering each other: 0x7E0 / 0x7E8) "
    .. "— add 0x7DF, 0x7E0, 0x7E8 to `withhold:` to leave them out")
  check.truthy(r:wait_done(5000), "the replay runs out")
  local got = drain("BLIND", 50)
  check.equal(got[0x7E0], 3)
  check.equal(got[0x7E8], 4)
  check.equal(got[0x7DF], 2)
  r:stop()
end)
