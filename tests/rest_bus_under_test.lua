-- @project ../projects/restbus-under-test.blobnet
-- A rest bus from one line: the project names the ECU under test (`under_test: [Body]`) and
-- every other node each bus's database gives a message to send is simulated there, with no
-- `simulate:` on any bus. Brake on `chassis`, Door and Seat on `cabin`; nothing of Body's.

-- reads away what is queued on a channel
local function drain(channel)
  local deadline = now_ms() + 500
  while now_ms() < deadline do
    if not bus.recv(channel, 10) then return end
  end
end

-- every id read on a channel in the next window_ms
local function ids_heard(channel, window_ms)
  local seen = {}
  local deadline = now_ms() + window_ms
  while now_ms() < deadline do
    local f = bus.recv(channel, 20)
    if f then seen[f.id] = true end
  end
  return seen
end

test("each bus simulates every sender of its database but the ECU under test", function()
  sim.wait_ready(5000)
  -- Brake's messages, protected as the database declares
  local chassis = expect("chassis", dbc.message("chassis", "Chassis").id, 1000)
  check.equal(chassis.e2e, "ok")
  expect("chassis", dbc.message("chassis", "Turning").id, 1000)
  -- Door's and Seat's, with their NM announcements
  expect("cabin", dbc.message("cabin", "DoorState").id, 1000)
  expect("cabin", dbc.message("cabin", "SeatState").id, 1000)
  local w = nm.expect_state("cabin", "awake", 2000, { "Door", "Seat" })
  check.equal(table.concat(w.missing, ","), "Body")
end)

test("nothing of the ECU under test is sent", function()
  local seen = ids_heard("cabin", 700)
  check.truthy(seen[dbc.message("cabin", "NM_Door").id], "Door announces")
  check.truthy(not seen[dbc.message("cabin", "NM_Body").id], "Body's NM message is the device's to send")
end)

test("a derived node is a simulated node: a fault on it takes effect", function()
  local id = dbc.message("cabin", "DoorState").id
  sim.fault("cabin", "Door", "DoorState", "drop")
  sleep_ms(150)
  drain("cabin")
  local seen = ids_heard("cabin", 400)
  check.truthy(not seen[id], "DoorState dropped")
  sim.clear_fault("cabin", "Door", "DoorState")
  expect("cabin", id, 1000)
end)
