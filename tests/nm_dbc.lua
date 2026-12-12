-- @project ../projects/nm-demo/nm-dbc.blobnet
-- Simulated nodes announcing NM as their DBC's NM attributes state it: Door and Seat announce
-- their node identifier in their one-byte NM message, on the file's 200 ms cycle, with nothing
-- about NM in the project.

local function names(list) return table.concat(list, ",") end

test("the simulated nodes announce as the DBC's NM attributes state", function()
  local w = nm.expect_state("cabin", "awake", 2000, { "Door", "Seat" })
  check.equal(w.source, "DBC")
  check.equal(w.timeout_ms, 5000)
  check.equal(names(w.kept_awake_by), "Door,Seat", "declared order")
  check.equal(names(w.missing), "Body")
  for _, n in ipairs(w.nodes) do
    if n.name == "Seat" then
      check.equal(n.can_id, 0x18FF0011)
      check.equal(n.nid, 17)
    end
  end
  local r = nm.reading("cabin", 1100)
  for _, n in ipairs(r.nodes) do
    if n.name == "Door" then
      check.truthy(n.cadence_ms > 170 and n.cadence_ms < 240, "the 200 ms cycle, read " .. n.cadence_ms)
    end
  end
end)
