-- @project ../projects/cantp-demo.blobnet
-- Messages a database says are carried by CAN TP (a DBC's CanTpFcFrameId): the simulated nodes
-- send theirs segmented and answer the First Frames of the ECU under test's. The script plays
-- the ECU with raw ISO-TP channels, the engine's other implementation of the protocol.

local function le32(s, at)
  return s:byte(at) + s:byte(at + 1) * 256 + s:byte(at + 2) * 65536 + s:byte(at + 3) * 16777216
end

test("a simulated node sends a long message as a First Frame and what Flow Control clears", function()
  sim.wait_ready(5000)
  -- the ECU's side of Body_Status: it hears 0x210 and answers with Flow Control on 0x211
  local tp = isotp.open("CAN1", { tx = 0x211, rx = 0x210 })
  local payload = tp:recv(2000)
  check.truthy(payload ~= nil, "Body_Status did not arrive whole")
  check.equal(#payload, 16)
  check.equal(payload:byte(1) + payload:byte(2) * 256, 4660)   -- Level
  check.equal(payload:byte(9), 7)                              -- Mode
  check.equal(le32(payload, 13), 3735928559)                   -- Serial
  -- and again at its next cycle
  check.equal(#(tp:recv(2000) or ""), 16)
  tp:close()
end)

test("a message of up to seven bytes is one Single Frame", function()
  local tp = isotp.open("CAN1", { tx = 0x241, rx = 0x240 })
  local payload = tp:recv(2000)
  check.truthy(payload ~= nil, "Dash_Short did not arrive")
  check.equal(#payload, 5)
  check.equal(payload:byte(1), 3)                  -- Lamp
  check.equal(le32(payload, 2), 2864434397)        -- Gauge
  tp:close()
end)

test("the ECU's own long message is answered with Flow Control", function()
  -- Ecu_Request: the ECU sends on 0x220, Body's Flow Control comes on 0x221
  local tp = isotp.open("CAN1", { tx = 0x220, rx = 0x221 })
  bus.recv("CAN1", 0)                  -- the script's own handle hears from here on
  tp:send(string.rep("\x5A", 12))      -- raises unless the Flow Control came
  local fc = expect("CAN1", 0x221, 1000)
  check.equal(fc.data:byte(1), 0x30)
  check.equal(fc.data:byte(2), 2, "the block size its database states")
  check.equal(fc.data:byte(3), 5, "the STmin its database states")
  -- a longer one: a Flow Control after each block of two
  tp:send(string.rep("\xA5", 40))
  tp:close()
end)

test("a message between two simulated nodes is whole on the bus", function()
  -- Dash_Info: Dash's First Frame, Body's Flow Control (STmin 2), Dash's Consecutive Frames
  local ff = expect("CAN1", 0x230, 2000)
  while ff.data:byte(1) ~= 0x10 do ff = expect("CAN1", 0x230, 2000) end
  check.equal(ff.data:byte(2), 20, "the First Frame states the message's 20 bytes")
  local fc = expect("CAN1", 0x231, 500)
  check.equal(fc.data:byte(1), 0x30)
  check.equal(fc.data:byte(3), 2)
  check.equal(expect("CAN1", 0x230, 500).data:byte(1), 0x21)
  local last = expect("CAN1", 0x230, 500)
  check.equal(last.data:byte(1), 0x22)
  check.equal(le32(last.data, 5), 123456, "Odometer, in the message's last bytes")
end)

test("a drop fault on the Flow Control frame leaves a First Frame unanswered", function()
  local tp = isotp.open("CAN1", { tx = 0x220, rx = 0x221 })
  sim.fault("CAN1", "Body", "Ecu_Request_FC", "drop")
  sleep_ms(50)
  local ok, err = pcall(function() tp:send(string.rep("\x11", 12)) end)
  check.truthy(not ok, "the send went through with no Flow Control")
  check.truthy(tostring(err):find("timeout", 1, true), tostring(err))
  sim.clear_fault("CAN1", "Body", "Ecu_Request_FC")
  sleep_ms(50)
  tp:send(string.rep("\x22", 12))
  -- any other fault on it is refused: the frame is not built from its signals
  ok, err = pcall(sim.fault, "CAN1", "Body", "Ecu_Request_FC", "out_of_range")
  check.truthy(not ok and tostring(err):find("only drop applies", 1, true), tostring(err))
  tp:close()
end)
