-- @project ../projects/replay-answer.blobnet
-- A replayed wire answers requests live: the row's simulated node serves UDS and its response
-- rules while the recording plays, the recording's own diagnostics withheld
-- (samples/diag-replay.log); and a node simulated on a replayed wire whose frames the recording
-- holds too is said.

test("the simulated node answers while the recording plays", function()
  local r = replay.start("ANSWER", { speed = 1, loop = true })
  check.equal(r.notes[1], "ANSWER: 20 frames, 9 withheld; 9 withheld by id (0x7DF, 0x7E0, 0x7E8)")
  local d = uds.open("ANSWER")
  check.equal(d:read_did(0xF190), "BLOBLY-BODY-LIVE")
  bus.send_message("ANSWER", "Request", { ReqCode = 1 })
  local f = expect("ANSWER", 0x102, 1000)
  check.equal(decode("ANSWER", f.id, f.data).RespCode, 2)
  check.equal(r:status().ended, false, "the recording still plays")
  r:stop()
end)

test("a node sent live and replayed too is said", function()
  local r = replay.start("TWICE", { speed = 20 })
  check.equal(r.notes[1], "TWICE: 20 frames, 9 withheld; 9 withheld by id (0x7DF, 0x7E0, 0x7E8); "
    .. "SUT (20 frames) simulated on this wire and replayed too — add SUT to `exclude:` to send it live only")
  check.truthy(r:wait_done(5000), "the replay runs out")
  r:stop()
end)
