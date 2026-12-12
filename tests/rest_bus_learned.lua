-- @project ../projects/restbus-learned.blobnet
-- A rest bus with a `learned:` file: what a recording showed that the database does not state.
-- The database gives LaneHeader no cycle; the file gives it 50 ms and its signals' values,
-- DoorState, sent on the database's own cycle, takes one signal's value from the file,
-- SeatHeat's protected window, never populated on the recorded bus, is sent as recorded, and
-- DoorEvent, which came on no cycle, is sent when the recording sent it, from the bus's track.

local function id_of(name) return dbc.message("cabin", name).id end

-- how many frames of `id` arrive on the channel in window_ms
local function count(channel, id, window_ms)
  local n = 0
  local deadline = now_ms() + window_ms
  while now_ms() < deadline do
    local f = bus.recv(channel, 20)
    if f and f.id == id then n = n + 1 end
  end
  return n
end

test("a message with no cycle in the database is sent on the learned one", function()
  sim.wait_ready(5000)
  expect("cabin", id_of("LaneHeader"), 1000)
  -- 50 ms: twenty a second; a loaded machine sends fewer, never one every 100 ms or none
  local n = count("cabin", id_of("LaneHeader"), 1000)
  check.truthy(n >= 12 and n <= 24, "LaneHeader came " .. n .. " times in a second")
end)

test("its signals start at the learned values", function()
  local f = expect("cabin", id_of("LaneHeader"), 1000)
  local s = decode("cabin", f.id, f.data)
  check.equal(s.LaneCount, 2)
  check.equal(s.Quality, 87.5)
end)

test("a message the database gives a cycle keeps it and takes its learned values", function()
  local f = expect("cabin", id_of("DoorState"), 1000)
  local s = decode("cabin", f.id, f.data)
  check.equal(s.Angle, 35)
  check.equal(s.Open, 0, "a signal the file does not name starts as the database says")
  local n = count("cabin", id_of("DoorState"), 1000)
  check.truthy(n >= 6 and n <= 12, "DoorState came " .. n .. " times in a second")
end)

test("a script still sets a learned signal", function()
  sim.set("cabin", "Camera", "LaneHeader", "LaneCount", 3)
  expect_signal("cabin", id_of("LaneHeader"), "LaneCount", 3, 1000)
  local f = expect("cabin", id_of("LaneHeader"), 1000)
  check.equal(decode("cabin", f.id, f.data).Quality, 87.5, "the other signals keep theirs")
  sim.clear("cabin", "Camera", "LaneHeader", "LaneCount")
  expect_signal("cabin", id_of("LaneHeader"), "LaneCount", 2, 1000)
end)

test("a protected window the recording never populated is sent as recorded", function()
  -- the database declares SeatHeat protected; on the recorded bus its checksum and counter
  -- never changed, so the file names the window and nothing stamps it
  local id = id_of("SeatHeat")
  for _ = 1, 2 do
    local f = expect("cabin", id, 1000)
    local s = decode("cabin", f.id, f.data)
    check.equal(s.Level, 30)
    check.equal(s.HeatCrc, 255)
    check.equal(s.HeatCounter, 15, "the counter does not step")
    check.equal(f.e2e, nil, "and the row holds no frame to a protection it does not send")
  end
end)

test("a message that came on no cycle is sent when the recording sent it", function()
  -- five frames in the track's four seconds, the longest pause between two under two seconds
  local recorded = { ["01 00"] = true, ["00 00"] = true, ["01 01"] = true, ["00 01"] = true }
  local id = id_of("DoorEvent")
  for _ = 1, 2 do
    local f = expect("cabin", id, 2500)
    local hex = tohex(f.data)
    check.truthy(recorded[hex], "DoorEvent came as " .. hex .. ", which the track does not hold")
  end
  -- and on no cycle: the database gives it none, so nothing sends it between the track's frames
  local n = count("cabin", id, 300)
  check.truthy(n <= 2, "DoorEvent came " .. n .. " times in 300 ms")
end)

test("nothing of the ECU under test is sent", function()
  check.equal(count("cabin", id_of("BodyCommand"), 400), 0)
end)
