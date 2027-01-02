# Simulation — user manual

Blobly Net can *be* the bus as well as watch it. It plays simulated ECUs in its own process, so
a single unit on a bench sees the traffic it would see in a car, and a whole network can be
exercised with no hardware at all.

Everything here is **driver-free and in-process** by default: the `inproc:` transport is a
shared bus inside the running program, so the demos below work identically on Linux and Windows
with nothing plugged in. The same configuration runs against real hardware by changing only the
channel's interface.

**CAN-FD reaches the frames we originate, not just the ones we replay** (#202). The format is a
property of the CHANNEL, declared in the project (`type: canfd` plus a data rate) rather than
inferred from a payload size, and it is applied inside `transport.open` — the same seam
listen-only uses, and for the same reason: an emitter never sees the decision, it is simply
handed a bus that frames what it sends. So generators, senders, E2E protection and the
simulated ECUs all put real FD frames on an FD channel, with BRS when the data phase differs
from the arbitration one. Nothing in `blobly/sim` sets the flag itself, and that is the point.
Replay is unchanged: frames read from a recording carry the FD bits the recording captured.

**One frame at a time, by hand** (#203). An FD wire carries classic frames too, so **Quick Send**
(Generators panel) has a **format** picker — *as declared*, *classic*, *FD*, *FD+BRS* — wherever
the choice can change the frame: on a channel whose wire is CAN-FD, and on an enabled `canfd` row whose
wire is undeclared because another enabled row on it is classic. A classic channel shows no
picker, since every frame there is classic either way. Scripts say the same with
`bus.send(ch, id, data, { format = "classic" })`. A stated classic frame longer than eight bytes
is refused rather than truncated.

**Two rows, two formats, one wire** (#384). A `canfd` row and a `can` row may share a SocketCAN or
software wire, and then the wire declares nothing. Each row's own emitters keep their row's
format there: its generators (the row owning the generator's target), its simulated ECUs and
their diagnostic servers, and a script's `bus.send`, `bus.send_message` and background senders
on that channel (Python's `Channel.send`, `Message.send` and `send_cyclic` alike) go out FD from
the `canfd` row and classic from the `can` row. Diagnostics testers, flash and the shell have no
row and follow the wire's declaration. Quick Send's *as declared* is the selected row's format.

Not every backend can carry it. SocketCAN, `inproc`, `udp` and the CAN bridge all do; so do
Vector, Kvaser, PCAN and CANsub, all verified on hardware — PCAN cross-vendor against a Kvaser at
1/2/4/8 Mbit/s (#217), Kvaser and Vector to 8 Mbit/s, CANsub at 2 Mbit/s.

For *why* it is built this way, see [simulation_architecture.md](simulation_architecture.md) —
that is the design document. This page is how to use it.

## Try it in one minute

Open `projects/sim-demo.blobnet` and press **▶ Start**. Two independent buses come up, several
ECUs begin transmitting, and the trace fills. The **Simulation** panel lists each bus with its
ECUs; the tick boxes switch nodes on and off *while it runs*, which is the quickest way to
answer "what does the ECU under test do when this one goes quiet?".

Expand an ECU for a row per message it sends. The tick beside a message stops that message alone,
live as well. A message the simulation does not send on its own is grey, with the reason beside it:
`never sent` (the database gives it no cycle and nothing else sends it), `only on change`
(of a signal), `only on request` (a J1939 Request), or `diagnostic answer` (the node's diagnostic server
sends it when a tester asks). The `fault...` button on a row opens the other
[faults](#fault-injection) that take effect on that message.

**The ticks are part of the project.** Save writes what is unticked, and the project opens again as
you left it:

```yaml
    switched_off:
      nodes:                 # whole ECUs
        - ChassisECU
      uds:                   # the diagnostics of an ECU, its other messages going on
        - Gateway
      messages:
        - node: SUT
          names:
            - EngineData
```

Everything not named there is on, a node you add later included. A run without the GUI
(`cmd/script`, Python, the C ABI) leaves out the same things and says so as it starts; there a
fault or a signal value on something switched off is refused, since it could never reach the wire.
A name the row no longer has is said when the project is loaded in the GUI and at a headless start.
A project with something switched off declares `version: 21`. Faults are not saved: they are for the
run you are in.

## The model: networks own the database

A **channel** is a bus. It carries the DBC, the transport, and the ECUs simulated on it:

```yaml
channels:
  - name: CAN1
    type: can
    interface: inproc:CAN1      # in-process. Real hardware: a bare `can0` on Linux
                                # (SocketCAN is the fallback — there is no `socketcan:`
                                # prefix), or `pcan:PCAN_USBBUS1@500000` /
                                # `kvaser:0@500000` on Windows.
    mode: normal
    databases:
      - ../dbc/blobly_net.dbc   # relative to this project file; the NETWORK owns the
                                # database, not the ECU
                                # an AUTOSAR system description works here too:
                                # `db/net.arxml`, or `db/net.arxml#Body` to name the
                                # CAN cluster when the file describes several (`#`
                                # starts a YAML comment only after a space; quoting
                                # keeps the file safe for an older build)
    simulation:
      - name: SUT               # must SEND something in the DBC — named as a message's
                                # transmitter. A BU_ entry alone is not enough; a node
                                # that owns no message transmits nothing (and is
                                # reported). Response-only nodes are the exception.
        ...
```

Because the database belongs to the network, a simulated ECU never restates message ids, cycle
times, signal placement or byte order. It says only what its values should *do*. Move a signal
in the DBC and the simulation follows.

**ARXML.** A `.arxml` entry is read natively (AUTOSAR 4.x system description; `blobly/candb/
arxml.v`) — the OEM's file stays the source of truth and nothing is regenerated when a new one
arrives. It is read-only in the DBC editor. For a consumer that needs a DBC (blobly_emb's build,
or you, to edit), `cmd/arxml2dbc` ([source checkout only](building.md#command-line-tools-source-checkout-only)) exports one with the E2E contract as message attributes and a
provenance comment naming the ARXML it came from. What the reader could not resolve or chose
not to extract (container PDUs, LIN clusters, …) is reported on load — in the Log, on the
headless runner's stderr, by `cmd/sim_startup_check` — never dropped in silence; and a file
with several CAN clusters is refused until the entry names one (`net.arxml#Body`). The
Configuration panel's **+ Add DBC** asks which cluster when there are several, and an attached
ARXML's **cluster...** button changes it.

**Import ARXML...** in the Configuration panel builds the channels from the file instead (an
`.arxml`, an `.arxmodel.toml`, or an ExtractEditor `.e3proj`, which also ticks the ECU its extract
is of): each CAN cluster is put on an interface or left out, the ECUs under test are ticked, and the import
adds one channel per mapped cluster, reading `"net.arxml#<Cluster>"`, at the cluster's rate (FD
when the cluster carries an FD frame), with every other ECU that sends on it under `simulate:`
when the rest-bus box is ticked. References only: frames, timing and E2E stay in the file. The
rates are the one thing copied, so Start warns about a channel whose rate or CAN-FD setting no
longer matches the cluster it reads, as a reissued extract can leave it.

Channel `mode` is `normal` (the default; older files say `monitor`, which loads the same) or
`replay`. There is no `off` any more — untick the row instead; an older file's `mode: off` loads
as an unticked row. Simulation runs independently
of the mode — the ECUs configured on a channel transmit whenever the measurement is running.

## Simulating ECUs

### The whole rest of the bus, quickly

```yaml
    simulate: [BCM, ChassisECU, Gateway]     # shorthand: default behaviour
```

Or name the ECU under test once for the whole project, and every CAN bus with a database
simulates each node its database gives a message to send but those listed:

```yaml
project:
  name: My rig
  version: 15
  under_test: [BodyController]
```

The nodes this adds to a bus are ordinary simulated nodes, beside the bus's own `nodes:`. A bus
with a `simulate:` list of its own keeps to that list. Where two rows read one wire, the first
enabled row with a database carries them, and a wire that only listens (`listen_only`) or is
replayed onto gets none. A bus that names an ECU under test all the same simulates it, which is
said when the project is opened, and so is a listed name no database has a message for. A project with the key declares `version: 15`
([rest_bus_details.md](rest_bus_details.md#or-name-the-ecu-under-test-once)).

Each named node transmits every **cyclic** message the DBC says it sends, at the DBC's cycle
time (`GenMsgCycleTime`, else the file's `BA_DEF_DEF_` for it), from its `GenMsgStartDelayTime`,
with signals held at their start values. A message whose `GenMsgSendType` is event-only
(`spontaneous`, `OnChange`, …) or `NoMsgSendType` is not sent on its cycle. An **event** or
**mixed** message (`cyclicAndSpontaneous`, …) is sent when a generator changes the raw value of one
of its signals: `1 + GenMsgNrOfRepetition` times, the repetitions `GenMsgCycleTimeFast` apart and
no two sends of the message closer than `GenMsgDelayTime` — a mixed one's cyclic sends included,
which keeps its cycle as well and is held back by the delay where a change send came just before;
where the file states neither a fast cycle nor a delay, change sends are 10 ms apart
(`sim.change_gap_ms`), so a generator that changes all the time is not sent at the rate the
simulation loop runs. The values at the start
are not a change: only a generator that moves with time (`sine`, `sawtooth`, `stepmod`) starts one,
since a `const` never changes and a `counter` moves only with a send — or a value a script sets or
clears ([Setting a signal](#setting-a-signal)) that changes the raw value the message carries.
Nothing is sent before the message's `GenMsgStartDelayTime`; a change during it is sent when it
ends.

**Which signal sends its message** is the signals' own word where the database gives one
(`GenSigSendType`). A message one of whose signals is `OnWrite` or `OnChange` is sent on a change
of such a signal, whatever the message's own send type: a cyclic message besides its cycle, a
message with no send type of its own (`NoMsgSendType`, or none stated) by this alone. A change of
any other signal of it sends nothing, and the send is repeated only where the signal's choice is
`…WithRepetition`. On write is read as on change, since writing the value a signal already has
sends nothing here; `IfActive` and the signal cycle attributes are not acted on. Where no signal
of an event or mixed message says so, a change of any of its signals sends it, as above.

A
message with no cycle and nothing to change it is **not** transmitted, and the node's line in the
Simulation panel (and the headless runner's output) says how many such messages it has. Send
those from the Generators panel, or drive them from a script; if a rest-bus test needs event
traffic without a generator, that is where it comes from. The panel describes these as `(frames derived from the DBC)` rather than
`0 sig / 0 resp`, which would read as "this ECU sends nothing".

**One exception: a node called `SUT`.** That name is special-cased to a hand-tuned reference
model — sines, staircases, a rolling counter and a `0x101`→`0x102` response rule — matching the
Python SUT the native simulation was verified against. Its signals do *not* stay constant. It
is the shipped demo database's own ECU; any other name behaves as described above.

This is the usual starting point for rest-bus work: name every node **except** the one on the
bench. [rest_bus.md](rest_bus.md) walks through a rest bus built this way, from the database alone.

### With real signal behaviour

```yaml
    simulation:
      - name: SUT
        signals:
          - { name: EngineSpeed,  type: sine,    offset: 1600, amplitude: 1500, freq: 0.7, phase: 0 }
          - { name: BrakePressure, type: sawtooth, min: 0, max: 1500, period: 6 }
          - { name: Gear,         type: stepmod, period: 1, count: 6, base: 1 }
          - { name: Counter,      type: counter, start: 0, step: 1, modulo: 256 }
          - { name: DoorOpen,     type: const,   value: 0 }
```

| `type` | behaviour | parameters |
|---|---|---|
| `const` | a fixed value | `value` |
| `sine` | `offset + amplitude·sin(freq·t + phase)` | `offset`, `amplitude`, `freq` (rad/s), `phase` |
| `sawtooth` | ramps `min`→`max` over `period` seconds, repeating | `min`, `max`, `period` |
| `counter` | `start + step·n` per send, wrapping at `modulo` (without one the RAW value holds at the end of the signal's width — raw 0 for a falling unsigned counter; the physical value it stops at depends on factor and offset, e.g. -40 with offset -40) | `start`, `step`, `modulo` |
| `stepmod` | a staircase: `base + (⌊t/period⌋ mod count)` | `period`, `count`, `base` |

Signals with no generator go out at their **start value** (`GenSigStartValue`, else the file's
default for it), and where the DBC states none at **raw zero**, which is not the same as
physical zero: a signal with an offset decodes as that offset, so a temperature declared with
offset -40 reads as -40 °C rather than 0. Give it a `const` generator if you want a particular
physical value. A `senders:` generator starts from the same payload: a signal it does not list
goes out at its start value.

On a **multiplexed** message the multiplexor goes in first — a value a script holds on it
(`sim.set`), else its generator's, else its start value — and every other generator writes its
signal only in the frames that multiplexor selects, so a generator on a page that is not selected
never writes into the bits the selected page's signals share. A signal the frame's length does not
hold whole is not written either. A `senders:` generator encodes its message by the same rule.

A generator naming a signal the node does not send is reported rather than silently ignored.

`counter` is a *signal* generator and is unrelated to the alive counter in
[protection](#end-to-end-protection-counter--checksum) — use that one for E2E.

### Network management

A simulated node on a CAN bus with an NM cluster also announces its NM PDU — its NID and a
control bit vector of 0x00 — on the cluster's cycle while the run is up, whatever the DBC says
about its NM message's cycle time (CanNm takes the cycle from the NM configuration, so an NM
message usually carries none): a DBC message on the id the node announces on is not sent
cyclically beside the announcement, so a release silences that id. Its id and NID come from the cluster's declaration of it (the
system model, an ARXML, a DBC's NM attributes), else from its own entry; the cycle from the system
bus's `msg_cycle_ms` or the DBC's `NmAsrCanMsgCycleTime`, else the row's `nm:` `cycle_ms`, else
blobly_emb's 100 ms for a system model's cluster. A DBC that marks its NM messages
(`NmAsrMessage`), gives its nodes their `NmAsrNodeIdentifier` and states the cycle needs nothing
in the project ([nm.md](nm.md#where-the-nm-configuration-comes-from)); otherwise:

```yaml
    nm: { lo: 0x500, hi: 0x53F, timeout_ms: 2000, cycle_ms: 200 }
    simulation:
      - name: BodyController
        nm: { id: 0x511, nid: 0x11 }
```

On an ARXML's cluster, a DBC's or a row's own range, no cycle stated is no announcements. A script releases the network for the row's simulated nodes
(Python `ch.nm().release()`, Lua `nm.release(ch)`), which then fall silent, and requests it again.
A `drop` fault on the DBC message of the announced id drops the announcement; any other fault
there is refused, and so is a value set on one of its signals, since the announcement goes out
in that message's place. An ARXML frame keeps
its `FRAME-LENGTH`, the PDU placed at its byte.
[nm.md](nm.md#simulated-nodes-announce) has the rules.

### Answering requests

```yaml
        responses:
          - { request: "0x101", response: "0x102", byte: 0, add: 1 }
```

When a frame with id `request` arrives, the ECU replies on `response` with the request's payload
and `add` added to byte `byte`. Simple by design — it exists to make round-trips observable, not
to model diagnostics. For real diagnostic behaviour use the scripting layer (below).

The response's frame format (standard or extended) comes from the DBC message with that id.

A J1939 Request (PGN 0xEA00) needs no rule: a simulated node answers it for every parameter group
it sends ([j1939.md](j1939.md#a-request-for-a-parameter-group)).

## End-to-end protection (counter + checksum)

**This is usually what stands between a simulation that works and one a real ECU ignores.**

Production networks protect messages with an *alive counter* that must advance every cycle and
a *checksum* over the payload. A receiver checks both and rejects — normally also DTC-flags —
anything that fails. A perfectly-encoded frame with a frozen counter makes the ECU under test
treat the sender as faulty, which looks exactly like a bug in your bench setup.

```yaml
        protect:
          - { message: BrakeStatus, counter: BrakeCounter, crc: BrakeCrc, profile: autosar_p01, data_id: 0x44 }
          - { message: EngineData, counter: Engine_Counter, crc: Engine_CRC, profile: autosar_p05, data_id: 0x1234 }
          - { message: Powertrain, counter: AliveCounter, crc: CRC, profile: crc8_j1850, data_id: 42 }
          - { message: DoorStatus, counter: Cnt }
```

**The DBC can declare it instead** (#271), once for every tool on the bench: a message carrying
`BA_ "E2ECounterSignal"`, `"E2ECrcSignal"`, `"E2EProfile"` (`"P01"` or `"P05"`) and `"E2EDataId"` attributes
(as `cmd/arxml2dbc` exports them, and as an ARXML database states them natively) is protected by
its simulated sender with no `protect:` entry at all. The attributes, and `"E2ETimeout"` for the
receiving ECU, are defined in [dbc_attributes.md](dbc_attributes.md). A `protect:` entry for that message
overrides the declaration, e.g. a wrong Data ID on purpose to test the receiver's rejection path,
and is reported as differing. A declaration that cannot be applied is reported, and the
message goes out unprotected.

**Against an AUTOSAR receiver, or blobly_emb, use `profile: autosar_p01`**: AUTOSAR E2E Profile 1
as specified, pinned by vectors from an independent implementation (`sut/e2e_oracle.py`). **A
16-bit CRC and an 8-bit counter, as CAN-FD payloads usually carry, is `profile: autosar_p05`**:
AUTOSAR E2E Profile 5 as specified, pinned the same way (blobly_emb implements both on CAN frames). The
other profiles are checksum primitives under blobly's own coverage rule, for OEM schemes that no
AUTOSAR profile describes.

| field | meaning |
|---|---|
| `message` | DBC message name to protect |
| `counter` | signal carrying the alive counter — omit for none |
| `crc` | signal carrying the checksum — omit for none |
| `profile` | `autosar_p01` (also spelled `P01` or `PROFILE_01`, as in a DBC's `E2EProfile`), `autosar_p05` (also `P05` or `PROFILE_05`), or a primitive: `crc8_j1850` (default), `crc8_autosar`, `sum8`, `xor8`. A project using `autosar_p05` declares schema v13 |
| `data_id` | mixed into the checksum only, never into the payload. `0` is a real id: written explicitly it contributes, omitted it does not, and the two give different checksums. `autosar_p01` and `autosar_p05` require one, 16 bits |
| `data_id_mode` | `autosar_p01` only: `both` (default: the low byte, then the high byte), `low`, or `alt` (the low byte when the counter is even, the high byte when it is odd). `nibble` is not supported |
| `offset`, `length` | the window it protects, in bytes, both or neither — omitted, the whole payload. One entry per window when a frame carries several protected signal groups ([below](#several-protected-signal-groups-in-one-frame-windows)); schema v13 |

Both are named by **signal**, so width, bit position and byte order come from the DBC.

### Several protected signal groups in one frame (windows)

AUTOSAR protects a *signal group*, not a frame: one frame can carry several groups, each a window
of bytes with its own CRC, counter and Data ID. Give each its own entry naming its **window in
bytes** — `offset` and `length`, both or neither:

```yaml
        protect:
          - { message: EngineData, crc: Speed_CRC, counter: Speed_Counter, profile: autosar_p01, data_id: 0x44, offset: 0, length: 4 }
          - { message: EngineData, crc: Torque_CRC, counter: Torque_Counter, profile: autosar_p01, data_id: 0x45, offset: 4, length: 4 }
```

- The profile is computed over the window alone, as if it were the frame (Profile 1's CRC covers
  the window's bytes but the CRC's; Profile 5's header is where its CRC signal is in the window).
  Profiles 1 and 5 and the primitives all work per window, and one frame may mix them.
- The CRC and the counter must lie inside the window, and the window inside the payload; an entry
  that breaks either is reported and not applied.
- A frame's windows must not overlap, and each is named apart (by the signal group holding its
  CRC, else the CRC signal): an entry whose window overlaps one listed before it, or would be
  named like it, is reported and not applied. An entry naming no window is the whole payload, so beside another
  entry for the message only the first applies, as before windows existed.
- Every window is stamped on every send with the same counter step, and checked on receive with
  its own counter state; the frame's verdict is the **worst** of its windows' (truncated, then
  bad_crc, timeout, skipped, repeated), and a script reads each window's too
  (`Frame.e2e_groups` in Python, `frame.e2e_groups` in Lua, `bb_e2e_group_*` in C), keyed by its
  name: the DBC signal group holding its CRC signal (else its counter), else that signal's name.
- `verify:` entries name windows the same way.
- A DBC states the same with its `E2E*` attributes at `SG_` scope and `SIG_GROUP_` records
  ([dbc_attributes.md](dbc_attributes.md#several-windows-in-one-frame-signal-groups)); its sender
  stamps every group with no `protect:` entry, and a script judges every group.
- `bad_crc` and `freeze_counter` act on every window, or on the one named
  (`sim.fault(channel, node, message, "bad_crc", 0, "TorqueGroup")` in Lua,
  `net.fault(..., group="TorqueGroup")` in Python). A window frozen alone resumes one step past
  the value it repeated, as a freeze of every window does, while the other windows went on.
- A project using `offset:`/`length:` declares schema v13: an older build would read every entry
  as the whole payload. A window given with one key, or with a value that is not a whole number,
  is ignored with a warning, and a Save writes it back as written rather than dropping it.

### AUTOSAR E2E Profile 1 (`autosar_p01`)

- **Counter:** 4 bits, counting 0..14 and wrapping to 0. 15 is never sent, and a received 15 is a
  skip.
- **CRC:** CRC-8 with polynomial 0x1D, start value **0x00** and **no final XOR**. This is not the
  catalogue's CRC-8/SAE-J1850 (0xFF / 0xFF): AUTOSAR's chained CRC calls cancel those.
- **What the CRC covers:** the Data ID bytes `data_id_mode` names, then every byte of the frame
  except the CRC byte, including bytes before it.
- **Positions** come from the DBC signals: the CRC must be one whole byte (8 bits, byte-aligned)
  and the counter 4 bits. A layout that breaks either rule, a missing Data ID or one wider than
  16 bits is reported, and a `verify:` entry with one of these problems is ignored rather than
  checking the wrong thing.

### AUTOSAR E2E Profile 5 (`autosar_p05`)

- **Header:** three bytes at the offset — the CRC's low byte, its high byte, then the counter.
- **Counter:** 8 bits, counting 0..255 and wrapping to 0; `verify:` reads any other step as a skip.
- **CRC:** CRC-16/CCITT-FALSE — polynomial 0x1021, start value 0xFFFF, no final XOR.
- **What the CRC covers:** every byte of the frame (its DBC length) except the CRC's own two,
  bytes before them included, then the Data ID's low byte and high byte. The Data ID is never
  transmitted.
- **Positions** come from the DBC signals: the CRC must be one 16-bit little-endian (Intel)
  signal on a byte boundary — low byte first — and the counter an 8-bit byte-aligned signal in
  the byte after it. Anything else, a missing Data ID or one wider than 16 bits is reported, and
  a `verify:` entry with one of these problems is ignored.
- **From ARXML**, a `PROFILE_05` protection is read from its `OFFSET`: the signals at that bit and
  16 bits on, when they are exactly those two fields and the PDU is the whole frame (a
  `PROFILE_05` with no `OFFSET` is refused and said). `cmd/arxml2dbc` exports it as `"P05"` in the
  DBC and as `profile = "P05"` in the `[[frame]]` fragment, both of which blobly_emb builds from.

### On each send (the primitives)

1. the generators encode their signals;
2. the **counter** is written — `send_index mod 2^width`, so a 4-bit counter wraps at 16 exactly
   where the receiver expects, with nothing to configure;
3. the **checksum field is zeroed**, then computed over the whole payload;
4. `data_id`, if configured, is appended to the checksum **input** as four little-endian bytes;
5. the result is written into the checksum signal.

The counter goes in *before* the checksum is computed, so the checksum covers it — otherwise a
replayed frame with a stale counter would still validate. The checksum field is zeroed first
because a checksum cannot cover itself.

### Profiles

| profile | algorithm |
|---|---|
| `crc8_j1850` | CRC-8/SAE-J1850 — poly `0x1D`, init `0xFF`, final xor `0xFF`. The polynomial of **AUTOSAR E2E profile 1**, which is `autosar_p01`, not this. |
| `crc8_autosar` | CRC-8/AUTOSAR, a.k.a. **CRC8H2F** — poly `0x2F`. The CRC of **AUTOSAR E2E profile 2**, which is not implemented as a profile. |
| `sum8` | low byte of the arithmetic sum. Not a CRC — many OEM "checksum" signals are exactly this. |
| `xor8` | all bytes XORed. As above. |

**The primitives are not AUTOSAR profiles.** They use blobly's own rules: the coverage convention
above, and a Data ID appended as four little-endian bytes. An AUTOSAR receiver rejects every
frame stamped that way, even with `crc8_j1850`: the measured case is overspeed's BrakeStatus,
where at counter 1 (payload `E8 03 00 00`, Data ID 0x44) Profile 1 gives CRC 0x1A and the blobly rule 0x42. Use `autosar_p01`
for Profile 1 and `autosar_p05` for Profile 5. Profiles 2, 4 and 6 onwards are not implemented yet.

Picking the wrong algorithm is a separate and equally real bench trap: a profile-2 receiver fed
`crc8_j1850` computes a different checksum and rejects every frame, indistinguishable from a
wiring fault. The two CRCs
are pinned against their published check values (`0x4B` / `0xDF` over `"123456789"`), so they
match what the ECU computes rather than merely being self-consistent.

### Rules that are easy to get wrong

- **One entry per message.** Protection is keyed by message name, so a second entry for the same
  message replaces the first — put the counter and the checksum in the *same* entry.
- **Use different signals** for `counter` and `crc`. The checksum is computed with its own field
  zeroed, so pointing both at one signal writes the counter and then overwrites it.
- An entry setting **neither** `counter` nor `crc` protects nothing.

All of these, plus unknown message/signal names and unrecognised profiles, are **reported** —
under the node in the Simulation panel, and on stderr from the headless runner. Protection that
matches nothing would otherwise apply nowhere while the panel still displayed its count.

## Whose frame is this? The trace's `origin` column

The moment you simulate, three parties transmit on one bus: **you as tester**, **you as the
ECUs around the device under test**, and **the device under test itself**. All three used to
arrive looking identical — the trace showed `RX`/`TX`, which answered "did I press send", never
"whose frame is this". (On the virtual buses and SocketCAN our own sends also come back to the
monitor, so they landed in the same `RX` pile as the real ECU's.)

The `origin` column answers it, in the vocabulary CAN tooling already uses — `TX` is us, `RX` is
somebody else — with one marker for the half of "us" that is the simulation:

| origin | meaning |
|---|---|
| `TX` | we emitted it as a tester — the Diagnostics panel, generators, Shell, Flash, trace dump |
| `TX-S` | our simulated rest-of-bus emitted it, including its UDS responses |
| `RX` | **not ours** — the device under test, or anything else real |
| `REP` | a recording you opened in the viewer; nothing was transmitted |

`REP` is the one that is not a direction, and deliberately so: a candump line does not say whether
its recorder sent or received it, so calling an imported frame `RX` — as the old column did —
claims something the file cannot support. (A recording *played onto the bus* as the rest-bus
simulation is ours, so those frames are `TX-S`; `REP` keeps meaning "a file on screen".)

`origin` is searchable: type `rx` in the trace filter to see only what the real ECU put on the
wire, or `s` (or `sim`, or the full `tx-s`) for only your simulation.

The trace also tints the rows that are ours: a `TX` row more, a `TX-S` row less. `RX` rows are
not tinted, and neither are the `REP` rows of a recording on screen.

**It is observed, never declared.** The label does not come from your project file. Each emitter
records what it is about to send, and a received frame is matched against those records —
one-shot, oldest first, exact on id width, RTR and payload. What matches nothing of ours is the
other side.

On **PCAN** (Windows only — on Linux the name is an ordinary SocketCAN interface) the driver
never hands your own transmissions back, so there is nothing to
match: `TX`/`TX-S` there come from the tap alone (still accurate — we know what we sent) and
`RX` is everything the driver delivered. No row can be wire-*confirmed* there, and none is
marked for silence — but a row is still marked `!` when the driver **refuses** the send outright,
which is the one wire verdict those backends can give you.

That one-shot rule is what makes the case below visible. Leave a simulated ECU running while the
real one it stands in for is on the bench and both transmit `0x700`:

```
0x700  Heartbeat  CAN1  RX      8   00
0x700  Heartbeat  CAN1  TX-S  290   00
```

Byte-identical frames, two transmitters, two rows. Before this the trace showed one row of 298
and nothing looked wrong. A label derived from configuration would have shown the same single
row — it would have called every `0x700` simulated, because the project says `0x700` is ours.

### `TX-S!` — sent, but never seen on the wire

An outbound row is written when we hand the frame to the driver, so it states *intent*. If the
frame never comes back within a couple of seconds — on a bus where an echo could have arrived —
the row is marked `!`:

```
0x100  Powertrain  CAN1  TX-S!  82   44 01 00 …
```

Intent and wire disagree in every bench failure worth catching. CAN needs an ACK from **at least
one other node**, so a lone node's frames never reach the wire at all — the same goes for a wrong
bitrate, CANH/CANL swapped, or a link that is down. Those all used to look like a working bus.

In the grouped view the mark applies to the **group**: it appears if any of its frames in the
trace went unanswered, not just the newest one — whose echo window has had the least time to
close. A frame marked before it left the trace keeps its mark while it is one of the last two
frames the group holds.

**Recordings follow the wire.** A frame we transmit is written to the `.log` when it comes back
off the bus, not when we hand it to the driver — so the file is in observation order. Recording
at emit put a fast responder's answer ahead of the request that caused it, because the simulation
and the monitor are different threads on different sockets and neither waits for the other. Two
consequences worth knowing: a frame that never reaches the wire is not in the recording (it is in
the trace, marked), and on **PCAN**, where the driver never returns our own frames, we
record at emit instead — there is nothing else to record from.

**Silence is not evidence.** The mark is only ever applied where an echo could have arrived: no
monitor on that bus (a generator firing at a channel you are not watching), a channel disabled
mid-run, or a driver that never hands your own transmissions back (PCAN does not) all
mean nobody was looking — so nothing is marked, rather than a healthy bus being accused.

## Diagnostics: a UDS server per ECU

By default each simulated channel runs **one** diagnostic server on `0x7E0` / `0x7E8` with
built-in content (`builtin_uds: false` turns it off, below), so every ECU answers as the same
target. Give a node its own and it becomes a
distinguishable one:

```yaml
    simulation:
      - name: BCM
        uds:
          rx: "0x7E1"          # tester -> ECU (where it listens)
          tx: "0x7E9"          # ECU -> tester (where it answers)
          functional: "0x7DF"  # optional: also answers the functional (broadcast) id
          tx_dl: 64            # optional: answers in frames of up to 64 bytes (a CAN-FD row)
          dids:
            - { id: "0xF190", text: "BLOBLY-BCM-0001" }   # ASCII
            - { id: "0xF195", bytes: "01 00" }            # raw bytes
          dtcs:
            - { code: "0x900101", status: 9 }
            - { code: "0x900102" }                         # status defaults to 0x09
      - name: ECM
        uds:
          rx: "0x7E0"
          tx: "0x7E8"
          dids:
            - { id: "0xF190", text: "BLOBLY-ECM-0002" }
```

A DID's value is `text` **or** `bytes`, never guessed from the string — `"0100"` is four
characters or two bytes depending on which you meant, so you say which. `bytes` is quoted whole
hex bytes, spaced or separated by colons or dashes or not at all: unquoted, YAML reads `0100` as
the number 64, so a value that is not a quoted string of hex bytes is malformed and the node does
not start (a Save keeps it malformed, written as YAML read it: `bytes: 64`).

Supported services are `0x10` session control, `0x11` ECU reset, `0x14` clear DTCs,
`0x19` read DTCs (sub-functions `0x01` count, `0x02` by status mask, `0x0A` all supported,
`0x03` snapshot ids, `0x04` snapshot by DTC, `0x06` extended data by DTC),
`0x22`/`0x2E` read/write by identifier (several in one `0x22`: those it has are answered, or a refusal where it lacks the first), `0x27` security access, `0x3E` tester present, and
`0x85` DTC setting — plus `0x2F`, `0x23`/`0x3D` and `0x31` where the block declares what they
reach (below). Anything else answers `serviceNotSupported`.

**DID `0xF186`** (the active diagnostic session) reads the session the server is in — `01` at
start, `03` after `10 03` — unless `dids:` lists `0xF186`, which then serves that value. Writing
it is `requestOutOfRange`.

**IO control and memory** are declared in the block:

```yaml
        uds:
          rx: "0x7E1"
          tx: "0x7E9"
          io:
            - { id: "0x1234", size: 1 }             # 2F 12 34 03 <state> -> 6F 12 34 03 <state>
          memory:
            - { address: "0x20000000", size: 256 }  # 23 / 3D inside it, zeros at start
```

An `io:` DID is zeros of its `size` at start and reads back through `0x22` what `0x2F` left it at:
`03` shortTermAdjustment sets it (the control state must be `size` bytes), `02`
freezeCurrentState keeps it, and `00` returnControlToECU and `01` resetToDefault put the start
value back; every positive answer carries the value as it then stands. Entering the default
session (`10 01`, or S3 running out on a described server) and an ECU reset (`0x11`) put every
`io:` DID back to its start value too, as ISO 14229-1 has them end input/output control. `0xF190`
(the VIN, which a DoIP entity announces) is refused as an `io:` DID. `0x23` ReadMemoryByAddress
and `0x3D` WriteMemoryByAddress take the addressAndLengthFormatIdentifier of ISO 14229-1 (high
nibble the size's bytes, low nibble the address's, 1..8 each) and must lie inside ONE declared
range; memory is zeros at start, at most 1 MiB a range. An undeclared IO DID or address, an
unknown control parameter or a format nibble of 0 answers `requestOutOfRange`; a wrong length
`0x13`. With no `io:` the server answers `0x2F` with `serviceNotSupported`, and with no `memory:`
`0x23`/`0x3D` likewise. A project using either key declares `version: 13`.

**Routines** are declared in the block too, each with the record each of its controls answers
past `71 <control> <id>` (hex bytes, quoted — unquoted, YAML reads `00` or `0100` as a number,
and the node is not started — `""` for none):

```yaml
          routines:
            - { id: "0x203", start: "00", stop: "", results: "01 00 2A" }
```

`31 01 02 03 ...` then answers `71 01 02 03 00`, whatever option record the request carries; a
control the entry does not give answers `subFunctionNotSupported`, an undeclared routine
`requestOutOfRange`, and with no `routines:` `0x31` is `serviceNotSupported`. An answer longer than
the carrier takes is said at Start and that control not served. A project using the key declares `version: 20`.

**`functional:`** gives the ECU a functional id to answer as well, typically `0x7DF` on an 11-bit
bus, shared by every ECU there. A request arriving on it is one Single Frame, and the answer
goes out on the ECU's own `tx`, multi-frame included, with its Flow Control on `rx`, as a real
ECU does. As ISO 14229-1 requires, a refusal a functional request must not draw (NRC 0x11,
0x12, 0x31, 0x7E or 0x7F) is not sent. The functional id must not be any ECU's `rx` or `tx`;
if it is, it is reported and not answered. It is ignored on a DoIP channel. A project that
uses it declares `version: 8`, since an older build would drop it on save. `uds.functional`
in a script is the tester side of this (`docs/scripting.md`).

**`tx_dl:`** is the length of the frames the ECU answers a long message in (8, 12, 16, 20, 24,
32, 48 or 64; 8 when not given), as a tester's `tx_dl` is (`docs/scripting.md`): a Single Frame of
up to `tx_dl - 2` bytes behind the escape length, Consecutive Frames of `tx_dl - 1`. Above 8 the
frames are CAN-FD, so the row must declare CAN-FD; on a classic row the ECU answers in 8-byte
frames and Start says why, as it does for a value not in that list. It is ignored on a DoIP
channel. A project that uses it declares `version: 14`. An answer past 4095 bytes goes out with
the 32-bit First Frame length of ISO 15765-2:2016 whatever the frame length, so a DID may be as
long as 65532 bytes on CAN; a tester that predates that edition does not read such an answer.

**Configure one and you own diagnostics on that channel:** the built-in `0x7E0`/`0x7E8` server
stops running. Otherwise the two would both answer whenever their ids overlapped, and which
reply the tester saw would depend on scheduling. A channel with no `uds:` anywhere keeps the
default, unchanged.

**`builtin_uds: false` on a row turns the built-in server off** on its bus — frames without
diagnostics, for a rest bus whose ECU on the bench answers `0x7E0`/`0x7E8` itself:

```yaml
  - name: CAN1
    adapter: pcan
    address: PCAN_USBBUS1
    simulate: [BodyECU, ChassisECU]
    builtin_uds: false     # no built-in 0x7E0/0x7E8 server on this bus
```

One built-in server is seeded per bus, so the key on any enabled row of that bus counts. Nodes
with their own `uds:` block still answer; only the fallback goes. The start line says
`simulating 2 node(s), no UDS server`, and the project declares `version: 13`. A `uds:` block
that is refused starts no server either — in the GUI and a headless run alike — rather than
the built-in one standing in for it.

**29-bit addressing is inferred** from the ids: any address above `0x7FF` opens the ISO-TP
channel in extended format, so normal fixed addressing (`0x18DA10F1` / `0x18DAF110`) works
without a separate flag. Mixing an 11-bit and a 29-bit address in one pair is reported — ISO-TP
uses one format for both.

A configuration that cannot work is **reported and not started**, so it can never half-run:
an unset address, `rx` equal to `tx`, an id beyond 29 bits, a pair mixing 11-bit and 29-bit,
two servers sharing a request *or* a response id, one ECU's request id being another's response
id (it would eat that ECU's replies and answer them with a negative response), a DID above the
16-bit range or longer than 65532 bytes (one ISO-TP transfer, minus the response header), a DTC
above the 24-bit range, or a DTC status that is not a byte.

Out-of-range values are **dropped, never narrowed**, because narrowing turns a mistake into a
different *valid* value: `0x1F190` would masquerade as `0xF190`, DTC `0x1123456` as `0x123456`,
and status `265` as `9`.

**Unticking an ECU silences its diagnostics too**, not just its frames: its ISO-TP channel is
closed, so it neither answers a multi-frame request's flow control nor queues requests to
answer late when it comes back. A test that simulates an ECU going offline finds nothing at its
address, which is the point. Saved that way, it is off in a headless run too: a DoIP row's entity is
then not hosted, and the built-in server does not answer in place of a CAN node's.

**To silence the diagnostics alone**, untick **UDS** on the ECU's line in the Simulation panel
(shown for a node with a `uds:` block on a CAN row). Its channel is closed the same way and its
frames go on. It works while running, and ticking the ECU off and on again leaves it as it was. A
DoIP node is nothing but its diagnostics, so there the ECU's own tick is the switch.

The **Diagnostics panel** picks which target to address when more than one is configured. It
holds one connection to that target across presses: the strip at its top says whether it is
held, the session the last 0x10 answer established with its P2/P2*, and how many tester-presents
(3E 80, every 2 s outside the default session) have kept it alive; Disconnect lets it go, and
with nothing held **Connect** opens it to the selected target without sending a request (on DoIP
the TCP connection and its routing activation). A routing activation the entity denies is said by
its code's name — `0x00 unknown source address` is the tester address on the bus row, which the
line says to change. Stopped, the panel keeps showing the target, the tabs' last reads and the
log; only the buttons that send are dimmed, and a press of one says why in the log. The default
`0x7E0/0x7E8` target says so when a loaded system describes no ECU there. Each
response line starts with its round trip, the 0x78 wait when there was one, and a line of its own
for an open — on DoIP the TCP connect and the routing activation apart. A script or a flash
starting takes the connection away (one DoIP entity serves one tester), and the panel takes no
press until it ends. Stop, Disconnect, a target change, closing the panel and a tool starting
all end a press in flight within a few tens of milliseconds — a DoIP open, an ECU answering
0x78 — rather than at its timeout; a keep-alive still answering 0x78 when its 200 ms are up is
reported as failed (a final answer inside them is that answer). On CAN the connection is the
ISO-TP channel on its own tap, opened once and read between presses, so a held session does
not reopen the adapter for every tester-present.

Its **DTCs** tab reads the target's fault memory: the list (0x19 02, any status mask) with each
DTC's status bits by ISO abbreviation (CDTC confirmed, PDTC pending, TF failing now, … — hover a
cell for all eight by name) and its occurrence / aging / failed-cycle counters (0x19 06); a
selected row's snapshot (0x19 04) and extended data below it; Refresh, an auto-refresh tick
(every 2 s, logged only when the list changes), **Clear all** (0x14 FFFFFF, after a
confirmation) and **DTC setting off / on** (0x85, switching to the extended session first when the
connection is in the default one). Every request goes through the held connection and is timed in
the log. **Names come from blobly_emb**: when a `system.toml` sits beside the project, beside one
of its databases, or in the project's parent folder (or one is loaded in the System panel — offered
once **View ▸ blobly_emb panels** is ticked), each
of its nodes is listed as a target on the running channel named after its bus, and a target
whose addressing matches a node — CAN request and response ids, or a DoIP entity's logical
address — shows that node's `[[fault]]` names and decodes snapshot DIDs through its `[[did]]`s
(`SteeringAngle = 145`). With no description every column still works, by code. The divider
between a tab's content and the response log is dragged like the System panel's and remembered.
The **DIDs** tab lists every described DID and every ISO identification DID as a row: one the ECU
refused is dimmed with its answer by name (`0x31 requestOutOfRange`; `0x7F` reads *not supported
in this session*) and keeps its Read, for after a session change; *hide refused* leaves them out.

### Described servers: an ECU as blobly_emb describes it

When a `system.toml` describes the project's ECUs — beside the project, beside one of its
databases, or in the project's parent folder, the file the Diagnostics panel reads (or the one
loaded in the System panel) — a simulated server **addressed like one of its nodes answers as
that node**: its `uds:` `rx`/`tx` are that node's request and response ids (system.toml's `diag`,
else its `[isotp]`), or on DoIP the channel's `ecu_address` is the node's logical address. With no
node so addressed, the one node of the simulated node's NAME is taken. The built-in `0x7E0`/`0x7E8`
server is described the same way, by its address. Each one is said in the Log (or on stderr
headless): which node it answers as, and every way the simulation differs from it.

```yaml
    simulation:
      - name: zone_a
        signals:
          - { name: SteeringAngle, type: const, value: 180 }
        uds: { rx: "0x7C0", tx: "0x7C8" }   # the addresses alone: the rest is zone_a's ecu.toml
```

From the node's `ecu.toml` it serves, as blobly_emb's own server does (`comm/uds`):

- **its DIDs at their real sizes** — `ascii` and `bytes` as written, a parameter at its
  `default`, the parameter status DID at 0 (uncoded), a `signal` DID with the value the
  simulation is sending for that signal now (a generator on the node of that name, or a value set on
  the signal; without either, what the node's last frame carried for it, its start value say;
  zeros of the signal's width before it has sent; a dropped frame changes nothing) — the
  value as the frame encodes it: exactly at factor 1 and offset 0 (the whole width of a `u64`),
  else rounded to the nearest integer, and held to the DID field's width (a `bool` 1 for any
  nonzero value). A DoIP
  entity's live DIDs read the node of that name as a CAN channel of the project simulates it,
  and say so at Start when none does. A `bytes` DID whose bytes are not hex is not served at all.
  Several DIDs per `0x22`, as ISO allows. A live value is what the transport TOOK: a frame a
  listen-only or failed bus refused publishes nothing. A described DoIP entity whose `0xF190`
  a fresh tester cannot read (no 0x22 in its table, or a gated F190) is not started, rather than
  announce a VIN it cannot serve.
- **their gates** — a DID readable or writable only in its sessions (`0x31` elsewhere) and
  behind its 0x27 level (`0x33`). A DID with no `write` is not writable (`0x31`).
- **the `[uds] services` table** — a service it leaves out is `0x11`, one outside its sessions
  `0x7F`, one behind a level `0x33`; with no table, the default sessions (0x27 and 0x85 only
  outside the default session). Over DoIP `0x11` is `serviceNotSupported`, as a DoIP connection's
  server answers it.
- **0x27** at the levels its gates name (any other is `0x12`), with blobly_net's reference key
  only when the description says `security_key = "reference"` — and over DoIP only with
  `allow_bench_key`. Otherwise the key is one the reference never matches, so the Diagnostics
  panel and `diag:security_access` are refused as by an OEM node. Wrong keys count per level
  (`security_attempts`; `0x36` on the last, then `0x37` to that level's seed for
  `security_delay_ms` — another level's seed is not delayed), and every session entry relocks.
  An ECUReset with a wrong key counted since the level's last correct key costs that level's
  delay — after a lockout that has ended too — so a suite that resets between security tests
  ends each with the right key, as blobly_emb's do. The session times out after `s3_ms` without a request. A functional
  0x27 is ignored (SecurityAccess is physical only).
- **0x29 instead of 0x27** where the description says `[uds] access = "authentication"`: the
  same levels unlocked by an Ed25519 challenge and proof against the level's `auth_keys`, with the
  same gates, relock, attempt count and lockout; such a node answers 0x27 `serviceNotSupported`, as a
  seed-key node answers 0x29 ([security_access.md](security_access.md#authentication-0x29)).
  Over DoIP a tester's connection ending ends what it established — a seed or 0x29 challenge, an
  unlock, the session it opened — as the board's `remote_dropped` does, so the next connection
  unlocks for itself.
- **0x2E at the DID's size** — a writable DID takes a record of exactly its declared size
  (`bytes` / `ascii`, a parameter's width); any other length is `0x13`, checked after the write
  gate's session (`0x31`) and level (`0x33`), and the DID keeps its value and size — a write
  never resizes a DID (blobly_emb#403). A `dids:` entry that gives a writable DID another size
  is read as given, and said at Start, but 0x2E still takes the declared size.
- **parameters through 0x2E** — after the length, each field's `range` (`0x31`), and once
  written the status DID reads 1 (coded).
- **the fault memory** — every `[[fault]]` at its power-on status (`0x50`, nothing completed),
  availability mask `0x7F`; `0x14` puts them back there. The `uds:` block's `dtcs:` set a
  status, so a test can seed a fault (one that failed gets its `freeze` snapshot), and its `dids:`
  replace a value or add a readable DID.
- **its `[[routine]]`s through 0x31** — start, and stop and results where declared, in the routine's
  sessions (`0x31` elsewhere, and for a routine it does not declare), behind its level (`0x33`), with
  a start's record at its declared size (`0x13`), and in sequence (`0x24`: a start while it runs, a
  stop while it does not, results before any start). There is no application to run one: a
  synchronous routine is done when its start is answered (routineInfo 2, no `0x78` first), an
  asynchronous one runs (1) until it is stopped (3) — by a stop, a session entry, S3 or its level
  relocking — and the record behind the routineInfo byte is zeros of its declared size. A `uds:`
  block's `routines:` entry for the same identifier answers in its place.
- **the `control` of its live DIDs through 0x2F** — a tester takes the signal over on the wire:
  every frame of the node carries the value (`03` as given, within the DBC's range and the field's
  or `0x31`; `02` the one sent now; `01` the DBC's start value), its E2E checksum covering it, over
  a generator and a value a script sets, and `0x22` reads it. `00`, entering the default session,
  S3 running out, an ECU reset, a session its gate leaves out, and any session entry for a control
  that needs a level (its level relocking too) give the signal back to what drives it. An event
  message is sent on the change as on any other. The ECU has one such signal, on however many rows
  it is simulated and whether a tester asks on CAN or over DoIP: what either tester holds, both
  read, the last value held goes out on every row that sends the signal, and it is given back by
  `00` from either, by an ECU reset (which CAN serves), or by what ends the hold of the one that
  took it last. A node of the same name on another row is that ECU too, unless the nodes of the name
  that have a `uds:` block of their own answer as different ECUs. A signal sent in several messages takes only the values all of them carry. A
  control blobly_emb would not generate (a multiplexed signal, a factor that leaves out whole
  values, a range or a start value that is not whole), and one whose frames would not carry the
  value held — by the rule a [value a script sets](#setting-a-signal) is refused by: a counter or
  checksum E2E protection stamps, a signal past its message's payload, the frame the node announces
  NM on —, is said at Start and not served; the project's databases are held to these rules as the
  system model's are.
- **`io:`, `memory:` and `routines:` from the `uds:` block** — `0x2F`, `0x23`/`0x3D` and `0x31` as above, gated by
  the `[uds] services` table's rows for them like any other service (a stated table without the
  row is `0x11`; with no table `0x2F` runs in the extended and programming sessions, blobly_emb's
  default row); an IO DID reads in every session. A live DID declared under `io:` reads the
  value `0x2F` holds (`01`..`03`) and its signal again once control is returned. `0xF186` reads the session unless the
  description or `dids:` declares it.

What it serves differently, each said when it starts: `0x28` is `serviceNotSupported` (nothing
here gates the simulated traffic); the programming handoff `0x10 02` is `conditionsNotCorrect`
once its gates pass (no bootloader is simulated); a `tx_saturations` DID reads 0, a `crash` DID
(no crash) and a `can_errors` DID (nothing lost) read zeros, and a `[boot]` node's `0xF195`
reads 0; a routine runs no application (above); DTC statuses start at power-on rather than at the
node's history. A gate naming a session that is not one (`"extended "`) is closed rather than open,
and said. Two
nodes addressed alike that the bus does not tell apart describe neither — no name decides it.
`tests/diag_described.lua` runs against `projects/described-ecu-demo/`, a trimmed copy of system_full's
zone_a; the same requests against the board on the bench gave the same answers but for those (the
routines and the I/O control came after that run: their answers are blobly_emb's `comm/uds` rules,
not yet compared on a board, and the `control` is the demo's own).

## The same ECU over Ethernet (DoIP)

A `type: doip` channel is diagnostics over TCP, not a bus: no frames, no database, no
generators. It is addressed by a **logical pair** rather than CAN ids, so a node on it needs no
`rx`/`tx` — supplying them is reported as ignored:

```yaml
  - name: DoIP1
    type: doip
    interface: doip:127.0.0.1:13400
    tester_address: "0x0E80"      # us
    ecu_address: "0x1000"         # the entity
    simulation:
      - name: SUT
        uds:                      # no rx/tx: addressing is the pair above
          dids:
            - { id: "0xF190", text: "BLOBLYNETV0SUT001" }
```

`sim-demo` ships this alongside CAN1 and CAN2, serving the **same identity** as its `SUT`. A
script reads either carrier with the same body, because the carrier follows the channel:

```lua
local can = uds.open("CAN1", { tx = 0x7E0, rx = 0x7E8 })
local eth = uds.open("DoIP1")                    -- no ids: they cannot be honoured here
check.equal(eth:read_did(0xF190), can:read_did(0xF190))
```

**One channel is one entity at one logical address.** Extra UDS nodes on it have no address to
answer on — the first is served and the rest are reported. Several ECUs means several channels,
as `doip-network-demo.blobnet` does on `127.0.0.1/.2/.3`.

An entity has **two identity surfaces**: what discovery announces and what DID `0xF190` serves.
They are resolved to one string at startup — a disagreement between `vin:` and a node's DID is
refused rather than picked — and a write to `0xF190` moves the announcement with it, physical or
functional (a 17-byte VIN only, either way). Both are
observable:

```lua
check.equal(doip.discover("DoIP1").vin, uds.open("DoIP1"):read_did(0xF190))
```

**The entity announces itself at Start.** ISO 13400 says a DoIP ECU broadcasts a vehicle
announcement when it comes up — three times, 500 ms apart — and that is how a tester discovers
ECUs nobody told it about. Ours does the same, per ECU:

```yaml
    announce_count: 3          # ISO default; 0 = a silent ECU
    announce_interval_ms: 500
    announce_to: ""            # blank = derive (see below)
```

`announce_count: 0` is worth having on purpose: it simulates an ECU that never announces itself,
which is exactly the fault a tester relying on discovery should be tested against.

Where they go is derived from the entity's own address unless `announce_to` says otherwise. A
**loopback** entity broadcasts to `127.255.255.255` and never leaves the machine; anything else
uses the limited broadcast and **does go out on the network the bench is on** — like a real ECU,
and worth knowing before plugging into a shared lab LAN.

From a script, listen for them the way a real tester would:

```lua
local seen = doip.listen(1200, { from = "Talker" })  -- window in ms, on the port that channel is on
local seen = doip.listen(1200, { port = 13555 })     -- a port given outright
local seen = doip.listen(1200)                       -- no channel, no port: 13400, the ISO port
-- seen = { { vin = "ANNOUNCERVIN00001", logical_address = 0x1000, from = "127.0.0.1:30525" }, ... }
```

**Name the channel** (`from`) in a suite. Headless, `scripts/runtests.sh` moves every simulated
loopback entity off the project's port for its run (the printed `… -> 127.0.0.1:30525 for this
run` line; see [scripting.md](scripting.md#usage)), so an entity the project puts on 13400
announces to another port there, and a bare `doip.listen` on 13400 hears nothing of this run —
or another run's entities. `from` follows the move; a bare listen or a literal port is for the
GUI, or for an entity something else hosts.

Nothing is queued for a listener that is not there, and **a script cannot get there first**: the
entities come up before the suite is parsed, the same way an ECU is powered long before a tester
is plugged in. So a short burst is unobservable from Lua by construction — to test passive
discovery, configure a sequence long enough to still be running when the script starts, as
`projects/doip-announce-demo.blobnet` does. For an entity on the ISO default (three, 500 ms
apart), use `doip.discover()`: asking is what a tester that arrived late has to do anyway. **IPv4 is the verified path**; see the IPv6 caveat in [doip.md](doip.md). `doip.discover(channel)` remains the
ask-and-answer half.

Payload limits follow the carrier, not the ECU: a DoIP diagnostic message is capped at 64 KiB of
payload, its logical addresses included, so a DID is at most 65529 bytes here — three fewer than
one ISO-TP transfer carries on CAN (65532). A longer one is served on a CAN row and reported here.

> **A real socket.** ▶ Start in the GUI hosts the entity and binds the project's port (13400
> in the demos) while it runs; `scripts/runtests.sh` headless binds a free port in 30000..31999
> instead, so two runs on one machine do not collide (`--project-ports` keeps the project's). The channel goes green only once the listener is
> actually up: if the port is taken it stays `idle` and the Log says why, rather than showing
> green beside an entity that is not ours. See [doip.md](doip.md).

## Setting a signal

A bench script usually wants the rest bus as the database describes it with one signal changed:
a pedal pressed, a door opened. A value set on one signal of a simulated node's message is kept
until changed or cleared; every other signal, the cycle and the alive counter go on as the project
makes them.

```lua
sim.set("CAN1", "ChassisECU", "BrakeStatus", "BrakePedal", 80)   -- from the next frame
sim.clear("CAN1", "ChassisECU", "BrakeStatus", "BrakePedal")     -- back to the project's source
```

From Python the same calls are `net.set_signal(...)`, `net.clear_signal(...)` and
`net.clear_signals()`, and a refusal is `blobly.SignalRefused`
([scripting_python.md](scripting_python.md#a-signal-of-a-simulated-message)); from C,
`bb_sim_set`, `bb_sim_clear` and `bb_sim_clear_signals` (`bb.h`).

The value is written **over the node's own source** for that signal and **before protection**, so
the checksum covers it and a receiver reads a valid frame carrying it. On an event or mixed
message, a set or clear that changes the raw value the next frame carries is a change: the message
is sent `1 + GenMsgNrOfRepetition` times, no closer than its delay, as a changing generator sends
it; one that changes nothing (the value it already carries) sends nothing. A multiplexed signal is
written only in the frames its multiplexor selects; set the multiplexor too to choose the page.
The values live in one process-wide table keyed by channel, node and message, like the faults,
so a script reaches the GUI's simulation and the headless runner's alike. A start clears them,
in the GUI and headless alike (and the GUI clears them with the faults when a project is loaded
or its text replaced). A described ECU's live DID on that signal reads the value set once a
frame carrying it has gone out.

A value that could not reach the wire is **refused**, and nothing is set: a node not simulated
on that channel, a message it does not send, a signal the message does not have, the E2E counter
or checksum (protection overwrites it), a signal past the message's payload, and a value past
what the signal's width holds (the encoder would clamp it to another value) — in every message
of that name the node sends, since the value goes into each. A value past the
signal's declared range is not refused: a test sends one on purpose.

## The bits no signal covers (`fill:`)

A frame built from a database — a simulated node's message, a `message:` generator, a script's
`bus.send_message` / `bus.send_message_cyclic`, Python's `Message.encode` / `send` /
`send_cyclic` — has bits that no signal of the message covers. They go out as 0 unless something
states a **fill**: a byte, each uncovered bit taking the bit at the same position in it. An
AUTOSAR sender fills its PDUs' unused areas with a configured pattern, often `0xFF`, and a
generator standing in for it should send the same bytes.

```yaml
buses:
  - name: CAN1
    fill: 0xFF                 # each bit no signal covers takes the bit at its position in 0xFF
    senders:
      - name: Status
        message: Status
        fill: 0x00             # this generator as before
```

The order is a generator's own `fill:`, then its row's, then the message's own, then 0. The
message's own is an ARXML PDU's `UNUSED-BIT-PATTERN` (a DBC has no such field): a frame mapping
several PDUs takes the first PDU's, as it takes the first PDU's timing and protection, and the
reader says when a later PDU states another; a pattern past `0xFF` is not a byte, said and not
applied. A generator without `bus:` takes its own row's fill, even where another row shares its
wire; one with `bus:` takes the fill of the row whose databases its message is resolved from.
`arxml2dbc` cannot carry a fill into a DBC, so it names each filled frame (and counts it in the
provenance comment's `notes`).

The fill goes in **before protection**, so an E2E checksum over the payload covers the filled
bytes, as the real sender's does. A signal is "covering" only in a frame that carries it: in a
multiplexed message the bits of a branch the switch does not select are filled too. A signal the
caller leaves unset is still raw 0 (a node's at its start value), never the fill. A raw `data:`
frame is sent as written. A project using `fill:` declares `version: 14`.

## Fault injection

A rest-bus that only sends correct traffic answers one question: does the ECU work when
everything else does. The one a bench actually has to answer is the opposite — does it *notice*
when something is wrong, and does it do the right thing about it.

Per message, from the Simulation panel or from a script. In the panel a message's tick
sends it or not (and is saved with the project, unlike a fault), and the faults other than `drop` are
behind its `fault...` button; a message has one fault at a time, unticking it clears that fault, and
ticking it again sends it with none, a script's `drop` included:

| fault | what the receiver sees |
|---|---|
| `drop` | the message stops arriving — provokes timeout handling and its DTC |
| `bad_crc` | the checksum no longer matches the payload |
| `freeze_counter` | traffic continues, but the alive counter stops advancing |
| `out_of_range` | one signal carries a value beyond its declared maximum |

From Lua, which is what makes a fault a regression test rather than a demo:

```lua
local d = uds.open("CAN1", { tx = 0x7E0, rx = 0x7E8 })

sim.fault("CAN1", "BCM", "Powertrain", "drop", 3000)  -- 3 s, then it clears itself
sleep_ms(3500)
check.truthy(#d:read_dtcs() > 0, "no DTC after the message stopped arriving")

sim.fault("CAN1", "BCM", "Powertrain", "bad_crc")     -- until cleared
sim.clear_fault("CAN1", "BCM", "Powertrain")
```

From Python the same calls are `net.fault(...)` and `net.clear_fault(...)`, and a refusal is
`blobly.FaultRefused` ([scripting_python.md](scripting_python.md#9-fault-injection-and-e2e)).

The **channel comes first**: a project may run the same node and message names on two buses, and
dropping a frame on the wrong one invalidates observations of a network nobody was testing.

A fault that cannot take effect is **refused, loudly** — an unknown node or message (a node the
DBC names as the sender but that is not simulated on that channel included), `bad_crc`
where the node stamps no checksum, `freeze_counter` where it stamps no E2E counter (its
`protect:` entry or the DBC's E2E declaration, whichever the simulation stamps by),
`out_of_range` on a signal with no illegal value, and any of the three on a field the message's
own length does not hold (or whose multiplexor it does not), which no frame carries. Arming a
fault that changes nothing is the
difference between a test that fails and a test that lies.

A fault with a lifetime expires on its own; one without stays until cleared. The distinction
matters because a fault you have to switch off by hand is one you forget to switch off.

**Faults are applied last** — after the generators encode the frame and after protection stamps
it. That is the only order in which "corrupt the checksum" means what it says: a checksum
computed over already-corrupted data is simply a valid checksum for different data, which the
receiver accepts and no test notices.

Details worth knowing:

- `bad_crc` **inverts** the checksum rather than zeroing it, because zero is a legitimate
  checksum value — a receiver that happened to compute 0 would accept the "corrupted" frame.
- `out_of_range` is applied **before** protection, so the frame arrives with a *valid* checksum
  and the receiver reaches its range handling. Applied after, it would be rejected as a
  checksum error and the fault would test the opposite of what it claims.
- `freeze_counter` stalls the **E2E counter only**. An ordinary `counter` generator in the same
  message keeps running — a message may carry both, and freezing the second is behaviour nobody
  asked for.
- `drop` still counts as a cycle, so the counter has moved on by the next frame that *does*
  arrive — a gap, which is how a receiver tells a dropped frame from a stalled sender.
- `out_of_range` needs a signal that can actually carry the violation onto the wire. Three
  cannot, and none is offered: a signal using its whole declared range (there is no illegal
  value), a **multiplexed** signal (only written when its selector is active, so the fault may
  never reach the bus), and the **counter or checksum field itself** (a violation written there
  is overwritten moments later when protection is stamped, and the frame goes out valid).
  Both raw endpoints are considered, so a signal with a negative factor — whose physical
  maximum sits at raw zero — is handled.
- Leaving a `freeze_counter` steps the counter past the frozen value before the first recovered
  frame, so the receiver does not see one more stall *after* the fault is gone.

### Checking the other side's protection

Protection is verified on **received** frames too.

For messages the simulation itself sends, the same `protect:` entries are reused — a project
describes those once and both directions follow it.

For the **ECU under test**, use the channel-level `verify:` block. It is separate on purpose: in
a rest-bus setup that ECU is the one node you deliberately do *not* simulate, so no simulated
node's `protect:` can describe it — and its counter and checksum are exactly what a bench needs
checked.

```yaml
  - name: CAN1
    interface: can0
    databases: [dbc/vehicle.dbc]
    verify:                       # what the ECU on the bench should be sending
      - { message: EcuStatus, counter: AliveCounter, crc: CRC, profile: crc8_j1850 }
    simulation:                   # the rest of the bus
      - name: BCM
```

A channel with only `verify:` and no `simulation:` transmits **nothing at all** — no frames and
no diagnostic server — so it can watch a real bench without putting anything on the wire beside
the ECU under test.

Add `id:` — and `extended:` where one id exists in both formats — when a message name is
ambiguous, since merged databases can carry one name several times:

```yaml
      - { message: Status, id: "0x222", extended: false, counter: Cnt, crc: CRC }
```

**One entry per message**, with the counter and the checksum together. Split across two entries
the second replaces the first, so half the checks would silently not run; that is reported, and
the first entry wins so the result is at least deterministic.

Entries that would check nothing are reported when the measurement starts, and **not built** —
the two decisions share one predicate, so a warning always means the entry really was skipped
rather than applied to the wrong frame. Reported: an unknown message, a signal the message does
not have, an ambiguous name, an entry naming neither field or the same signal for both, an
unrecognised profile, a multiplexed counter or checksum (frames on other branches would go
unchecked), and a malformed `id`/`data_id`. A check that silently does nothing is worse than
none, because it is trusted.

**And one that only the running measurement can see.** `verify:` describes the ECU under test, so
a message *this project transmits* does not belong in it — but whether we transmit one is not
something the configuration settles: it depends on the simulated nodes that are ticked on, the
generators that are firing, and a replay channel's recording. Our own frames are never verified
(the trace knows whose each frame is), so such an entry does not report false failures — it goes
quiet, checking only what somebody else sends, and nothing at all if we are the only sender. When
a frame we sent carries a message `verify:` lists, the Log says so once per message:

```
vcan0: verify: a frame this app sent carried EngineData (0x100), which `verify:` lists —
our own frames are never verified, so that entry checks only frames somebody else sends
```

It reports the frame, not a verdict on the project: a single Quick Send or one `bus.send` from a
script is equally ours and says nothing about how the project is configured. Usually it means a
node was added to `simulate:` later without the `verify:` line being revisited.

The line names the **wire**, not a channel row, because that is what the notice is about: `verify:`
coverage is gathered per destination and said once per message per wire, so on a bus two rows
share there is no one row to name.

Violations appear beside the message name in the trace:

```
 1240.6  CAN1  RX  0x100  Powertrain  !CRC          11 22 33 ...
 1340.6  CAN1  RX  0x100  Powertrain  !CNT stalled  11 22 33 ...
```

| verdict | meaning |
|---|---|
| `!CRC` | the checksum does not match the payload as received |
| `!CNT stalled` | the alive counter repeated — the sender is stuck |
| `!CNT skipped` | the counter jumped — frames were lost, or the sender restarted |
| `!LEN` | shorter than the DBC message, or too short for a protection field, so its protection fields are not all present |

They are searchable, so typing `!crc` in the trace filter shows only the bad frames, and they
appear in both the grouped and flat trace views.

Recordings are checked too: loading a `.log` or `.mf4` capture re-runs the verification, so a
violation seen live is still there after saving and reopening. Only the channel's `verify:`
entries are applied there — a candump log carries no direction, so a capture made while the tool
was transmitting would otherwise replay our OWN frames as received and report false failures.

How the frames are matched back to a channel depends on where the labels came from:

- a **candump `.log`** names an interface that somebody configured, so its labels are matched
  against the project's channels;
- an **`.mf4`** also carries `CAN_DataFrame.Dir` per frame, which says whether **the recording
  device** transmitted it. That device is not you: in a capture from somebody else's bench, `tx`
  marks *their* tester's traffic. It is the only provenance a recording can hold — a candump line
  has none, so every one reads `unknown` — and it is a hint for the rest-bus subtraction, not a
  substitute for the DBC's per-message sender;
- an **`.mf4`** names buses in the RECORDING's own numbering — `CAN_DataFrame.BusChannel`, which
  some writers count from 0 and others from 1 — so its labels arrive as `mf4:bus0`, `mf4:bus2`
  and so on (`mf4:group0`, `mf4:group1`, … for a file that carries no BusChannel at all), and
  they **never**
  go through that matching. They are not names in your project's namespace, and a channel could
  legitimately be called anything, `mf4:bus1` included.

Either way, an unrecognised label resolves to the project's bus only when **both sides** are
unambiguous: exactly one CAN bus configured (the project's bus count, not the number of buses that
happen to carry `simulation:` or `verify:` entries) **and** exactly one bus in the recording. A
one-bus project importing a two-bus capture is still a guess — running both through one stateful
verifier interleaves counters from different buses. Otherwise it is left unchecked rather than
guessed at — attaching one bus's verdicts to another's frames would
be worse than not checking. This is also why the buses stay separate in the trace: before, every
MF4 frame was labelled `can`, so the same id on two buses merged into one row.

J1939 frames resolve through the same PGN fallback the trace uses, since a live frame carries a
different priority and source address than the DBC records. Counter state is kept per actual
id: two source addresses are two senders with two independent sequences.

The checksum is judged **first and alone**: a frame whose checksum is wrong says nothing
reliable about its counter, since those bits are as likely to be corrupt as any others. A
counter wrap is not a skip at any counter width, and the first frame of a stream is never a
violation — a tester attaching mid-stream must not see a fault it caused by arriving. Remote
(RTR) frames are skipped entirely: they carry no payload, so any verdict about their bytes
would be about bytes nobody sent.

## Interactive senders

Triggerable frames, for the "now do this" half of bench work:

```yaml
    senders:
      - name: Rev to 6000 rpm
        key: r                       # single-character hotkey
        message: Powertrain          # resolved via the DBC
        trigger: key                 # manual | key | cyclic
        signals:
          - { name: EngineSpeed, value: 6000 }
          - { name: Gear, value: 4 }
      - name: Cyclic wake
        id: 0x123                    # or a raw id + data, with no DBC involved
        data: 01 00                  # hex TEXT, not a YAML array
        trigger: cyclic
        cycle_ms: 500
```

`trigger` is `manual` (button only), `key` (button plus the hotkey, when no text field has
focus) or `cyclic` (sent automatically while the measurement runs, in the GUI and in the
headless runner alike, from one frame builder: `sim.sender_message_frame`).

In the GUI, as in a headless run, one sending loop per target wire sends every generator on it,
each on its own cycle (`blobly/cyclic/wire.v`; the GUI's side is `cmd/blobly_net/gen_wire.v`), so
a send that blocks on one wire, or a long J1939 message going out a packet at a time, holds no
generator on another wire — or on its own. A generator sends the frame it built last until an
edit changes something it is built from (a signal's value or source, its message, its id or
payload as typed, its format); a value source builds each frame afresh. **Send now** and a hotkey
ask that loop for one frame, so the cycle and a fire never overlap: a fire asked while a transfer
of the generator is going out goes once it has, before the cycle's next frame, and one asked while
a fire already waits is dropped. A fire between two of the cycle's slots moves none of them. A cyclic generator waits for its row's transmit
tap, and sends nothing onto a wire whose channels have all left the run (a wire nobody reads is
still sent to). The panel shows each generator's **sent** frames and **skipped** slots — the
slots of its cycle it left out because its loop or its last send was late, never sent in a
burst afterwards. A cycle's failure is said in the Log once while it repeats; a fire's, every
time.

`data:` is parsed as a string of hex bytes (`01 00`, `0102FF`). A YAML sequence such as
`[0x01, 0x00]` is *not* interpreted as bytes — it is stringified and misread.

`format:` states the frame format of the generator's frames: `classic`, `fd` or `fd_brs` (the
Generators panel's `format` picker). Left out, a `message:` generator takes the format its
database states for the message (`VFrameFormat` / `CANFD_BRS`, or the ARXML frame's behaviour),
and otherwise the row's — on a `canfd` row, FD. It is how a classic message gets out on a CAN-FD
row; a classic frame of more than 8 bytes is refused at the send, and the Log says so. A project
that uses it declares `version: 13`.

```yaml
      - name: Wake
        message: EngineData
        trigger: cyclic
        cycle_ms: 100
        format: classic        # classic | fd | fd_brs; absent: as declared
```

`fill:` states the byte the bits no signal covers take in a `message:` generator's frames, over
its row's ([the bits no signal covers](#the-bits-no-signal-covers-fill)).

**A message's own frame format.** A simulated node sends each message in the format its database
states for it, the same rule, so a `canfd` row carries its classic messages classic and its FD
ones FD (with BRS as `CANFD_BRS` says). A message that states nothing goes out in the row's
format, as before. At Start the Log names a classic row whose database declares messages CAN-FD,
and messages declared classic with more than 8 bytes, whose statement is not applied (a J1939
message is not one: past 8 bytes it is a transport-protocol payload).

`bus:` sends on a different bus, and it takes the **channel's name** — `bus: CAN2` (#97). Leave
it out and the generator sends on the channel it is nested under.

**A name, because an interface cannot say which channel.** Two configured channels may share one
wire deliberately, so an interface picks the wire and not the owner — which is why picking the
second channel of a shared wire in the Generators panel used to revert on the next save/reload,
and why the trace could not say whose the frames were.

**An interface string is still understood**, so every project written before this keeps working,
and it remains the only way to name a wire that is **not a configured channel at all**:

```yaml
        bus: pcan:PCAN_USBBUS1@250000   # a wire with no channel row, at its own rate
```

A name is tried first, so a channel *named* like a wire resolves to the channel. If a value
answers to two channels — an interface they share, or a name they share — the generator still
transmits where the wire is not in doubt, and the Log says at Start that no channel owns its
frames.

A project that uses the name form declares `version: 4`, because a build released before #97
reads `bus:` as an interface and would hand the name to the transport as a device name.

### Generators from a script

A headless run (`scripts/runtests.sh`, the Python package) hands its generators to the script:
Lua's `gen.*` ([scripting.md](scripting.md#generators)) and Python's `net.generators`
([scripting_python.md](scripting_python.md#generators)) fire one, start and stop its cycle, change
the cycle, and put a signal at a value or on a value source — what the Generators panel lets a
person do. Every generator of the project is there, whatever its `trigger`: a `cyclic` one runs
as the run starts, and any of them can be fired or started. One loop and one send-only handle per
target wire send every generator on it, and a script's background senders on that wire too, each
on its own cycle; a generator's fires and its cycle go out one at a time and its send count (what
a `counter` source counts) is the frames the bus took. An edit lasts for the run; the next start brings the
generators up as the project writes them. The rules are `sim.gen_*` (`blobly/sim/gencontrol.v`)
and the wire loop `blobly/cyclic/wire.v` serving `blobly/headless/generators.v`. In the GUI a script has no `gen.*` (it refuses):
there the generators are the panel's.

## Replay — playing a recording onto a bus

[rest_bus_details.md](rest_bus_details.md#from-a-recording-instead) says when a recording is the better rest bus
than the database, and when it is not.

The project format accepts a replay channel:

```yaml
  - name: CAN1
    mode: replay
    replay: { source: logs/drive.mf4, speed: 1.0, loop: true }
```

**It plays.** A `mode: replay` channel is opened at Start like any monitored one and a worker
pumps the recording onto its bus at the recorded cadence. The **Replay panel** (activity bar
▸ Rep, or View ▸ Replay) is the transport surface while it runs: one row per playing recording,
with a seek bar that doubles as the position readout, pause/resume, a **loop** tick and speed
(0.25×–4×) — commands land on the worker within 50 ms, and every bus fed by one recording stays
on that one clock.

**Loop is armed, not pressed.** Ticking it never does anything by itself: the flag is read only
when playback reaches the end of the recording, and it decides whether that end wraps to the
start or stops. So ticking it while paused does nothing until you resume and run out, and
ticking it on a row that has already finished does nothing at all — that end is behind it, and
Restart is what moves it. Panel changes are transport-transient, like speed: `loop:` in the
project is what a Stop/Start restores, and the row says so while the two differ.

Three keys carry the facts a recording cannot supply — `bus:` (which recorded bus feeds this
channel; a multi-bus `.mf4` holds several and their names are the recording's, not the
project's), `exclude:` (nodes whose messages are withheld, resolved through the channel's
databases by DBC sender) and `withhold:` (ids withheld whoever sends them, as ids and ranges —
`[0x7DF, 0x7E0-0x7EF]` — for traffic the databases do not attribute, diagnostics as a rule;
[rest_bus_details.md](rest_bus_details.md#diagnostics-in-a-recording)).

**Scan fills those keys from facts.** The Configure replay row's **Scan recording** button
decodes the file off the UI thread and shows what is in it: every bus with its frame count
(`use` writes `bus:`), and per bus the nodes the attached DBCs attribute frames to — with
counts, because on a captured vehicle bus the busiest node is usually the ECU now sitting on
the bench. Tick a node to put it in `exclude:`; frames with no declared sender and ids the
DBC does not define are counted separately and replay regardless (the same policy the replay
itself applies — the preview and the subtraction share one attribution, `player.census`
beside the `Decider`), less what the row's `withhold:` field leaves out, which is counted as
the field is edited. Ids the DBCs do not define that carry ISO-TP are named, with a **withhold
them** button. A node simulated on the wire is marked beside its tick. Scan is display-only: Start opens the recording for itself either way.

**A large recording is streamed.** From `BLOBLY_MF4_STREAM_MB` MiB for an `.mf4` and
`BLOBLY_LOG_STREAM_MB` MiB for a candump `.log` (64 by default each; `0` streams every file of its
kind) a recording is not loaded: Start and Scan read it once for its buses and census, and it
plays from the file a chunk at a time, so memory stays near 30 MB whatever the file's size (a
397 MB recording costs 2.9 GB loaded). The subtraction, the per-bus report and the playback are
the loaded path's exactly. What differs: the first frame comes after two reads of the file
(about a second per million frames), and a **seek re-reads the recording up to its target**,
the clock held meanwhile; the Replay panel marks a streamed group. A candump `.log` whose lines
fall back in time by more than two seconds loads whole, with a note in the Log, since only a
sort of the whole file can place them. A streamed `.log` still being recorded replays as it was
when Start opened it. The same rule applies to `cmd/restbus` and to a script's
replay.

**The panel shows the grouping before it exists.** While stopped, the Replay panel lists the
replay channels grouped **by recording** — the spawner's own canonical-path key — with the
shared file as the header and each member's recorded bus beside its play-on-Start tick.
"(one clock)" appears over the members that will actually PLAY (ticked, not listen-only, not
DoIP): the badge describes the group Start builds, and a member Start would drop says why in
red instead of counting toward it. Where a Scan of that recording exists, the pairing is
checked through the same resolver Start uses — a `bus:` the file does not hold, an ambiguous
empty one, or one recorded bus mapped twice all show Start's refusal before Start gives it;
without a Scan the panel says it cannot know rather than guessing. Speed/loop disagreements
inside a group are flagged the same way (one clock means one pacing).

**The set is fixed at Start.** Which replay channels play is decided when you press Start, and
ticking one on or off while the run is going says so rather than taking effect — Stop and Start
to change it. Channels reading one recording share a clock, so a channel joining late could not
be given the timing the others already have, and one leaving would hand its bus to whoever asked
for it next while the worker was still writing to it. Both were real defects; neither is worth a
click.

The frames are transmitted as **TX-S**, not `REP`: they are ours, put on the wire by us, so the
trace counts them with the simulation and claims their echoes. `REP` still means a file on
screen, where nothing was transmitted.

**It is PLAYBACK, not simulation**, and the difference decides whether it is enough for a given
bench. A recording cannot answer a request, and its alive counters and CRCs are the recorded
ones — consistent within a lap, jumping backwards at a `loop:` wrap, where a receiver policing
counter continuity will flag them once per lap. Simulated nodes stamp those fresh (`protect:`)
and can answer (`responses:`). The two mix on one wire: a replay row's `nodes:` are simulated
while it plays, answering with their `uds:` servers and `responses:` rules; the replay's report
names a simulated node whose recorded frames it replays too, for `exclude:`
([rest_bus_details.md](rest_bus_details.md#answering-requests-during-a-replay)). What replay buys instead is
traffic no generator reproduces: real signal values, real jitter, real event-driven messages,
from the car itself.

**Headless, it works.** `cmd/restbus` replays one recorded bus onto a live one with the ECU
under test subtracted:

```sh
v -enable-globals run cmd/restbus/main.v \
    --source capture.mf4 --bus CAN1 --dbc CAN01.dbc --exclude SUT_ECU --iface vcan0
restbus --source capture.mf4 --list          # which buses the recording holds
restbus ... --dry-run                        # what the subtraction would do, transmitting nothing
```

`--bus` takes either the recording's own name for a bus (`CAN1`) or the label its frames carry
(`mf4:group25`); the name is a convenience, the label is the identity.

**Several buses at once**, which is what a real bench needs — the ECU under test sits on all of
them and gateways between them:

```sh
restbus --source capture.mf4 --exclude SUT_ECU \
    --map CAN1,vcan0,com/CAN01.dbc \
    --map CAN2,vcan1,com/CAN02.dbc
```

Every mapped bus replays from **one time-sorted stream against one clock**, so the recording's
cross-bus ordering survives. Separate players per bus would put an arbitrary skew between them —
invisible in a trace, and exactly the relationship a gateway is built to police. Frames are
relabelled to their destination interface as they are selected, so the sender is a map lookup.

Two mappings are refused rather than warned about, because both produce a run that looks like it
worked: the same recorded bus mapped twice (its traffic sent two ways), and two recorded buses
mapped onto one interface (ids that never shared a wire colliding — the collapse `mf4:busN`
labelling exists to prevent, reintroduced by config). A mapped bus that yields no frames, or
whose every frame belongs to the excluded node, is reported per bus rather than summed away. The subtraction itself is
in `blobly/player` (`without_senders`, `on_bus`, `check_nodes`), so the GUI will not have to
re-decide any of it.

**What it does with the awkward cases**, none of which the database answers on its own:

| case | what happens | why |
|---|---|---|
| message sent by an excluded node | withheld | the SUT is the only source of its own messages |
| message with no transmitter in the DBC (`Vector__XXX`) | replayed; `--drop-unattributed` withholds | no safe default: replaying risks a collision, withholding risks silence. The report counts them and names the ids either way |
| **remote frame** (a request for an id, not a transmission of it) | never replayed, and counted | this app does not transmit remote frames at all — CAN-FD has none and nothing here asks for one (#215). They are still decoded and shown, so a recording that contains them reads honestly; they are simply not put back on a wire |
| id absent from the DBC entirely | replayed | the recording proves it was on the wire; the database is one description of the bus, not the bus |
| **J1939**: id absent, but a message the DBC **declares** J1939 (`VFrameFormat`) shares its PGN | judged by that message's transmitter, and counted as `matched by J1939 PGN` | a J1939 DBC spells one `BO_` per PGN with a placeholder source address; the recorded frame carries the real one, and keyed on the exact id every frame of the SUT read as "absent" and went back at it (#171) |
| J1939-shaped id absent, sharing a PGN with a message the DBC does **not** declare J1939 | replayed as absent, and the coincidence is reported with its ids | the file has not said the bus is J1939, and 29-bit UDS is PDU1-shaped: a request and its response share a PGN, so matching would subtract the tester's stimulus. Declare the bus (`BA_DEF_DEF_ "VFrameFormat" "J1939PG";`) and they are matched |
| `--exclude` names a node the DBC does not declare | **refused, exits non-zero** | a typo subtracts nothing and looks exactly like a working rest bus |

Pacing sleeps until each frame is due rather than polling on a tick, because a tick quantises
every message's recorded period and real captures go well below one: on the recordings this was
built against, a busy bus can repeat a frame in well under a millisecond. Filtering never changes the cadence —
the loop is pinned to the *source* bus's span, so removing the SUT's frames cannot shorten a lap
or move its origin.

**CAN-FD replays.** The `fd`/`brs` flags come from the recording's own `EDL`/`BRS` fields (and a
payload over 8 bytes is FD whatever the flag says), and travel through to the wire. `--dry-run`
reports the FD share per destination, because that interface has to be FD-capable and up — SocketCAN
declines `CAN_RAW_FD_FRAMES` on a classic interface, and the send then fails with that named as
the likely cause rather than a bare errno. The GUI says the same thing at Start, in the per-channel
replay line: when a **classic** channel on a vendor adapter (Vector, Kvaser, PCAN, CANsub — where
the row's mode is the controller's) is about to replay FD frames, the line names how many and that
each will be refused and counted as failed. On SocketCAN and the software buses a classic row
carries FD frames regardless, so nothing is said there. This matters at real scale: of one vehicle's 12
databased buses, six are majority FD, one entirely so.

**Who counts as a sender.** A DBC may name additional transmitters with `BO_TX_BU_`, and the
subtraction honours all of them — matching only the `BO_` transmitter would leave the SUT's own
frames in the replay whenever it is the secondary sender.

**Rest bus from a recording is shipped end to end** ([#98](https://github.com/MartenH/blobly_net/issues/98)):
replay channels play at Start, `replay.bus` selects the recorded bus of a multi-bus `.mf4`,
`replay.exclude` subtracts the ECU under test by DBC sender, and the Scan-recording dialog fills
both from the file. The subtraction lives in `blobly/player` (`restbus.v`: `without_senders`,
`check_nodes`, `census`; `multibus.v` for several recorded buses on one clock), shared with
`cmd/restbus`. A message the DBC gives no transmitter is always replayed in the GUI (there is no
switch for it yet) and can be held back with `--drop-unattributed` headless; a remote frame is
never replayed; a J1939 message the DBC declares as such is matched by PGN, since its id carries
the real source address and the DBC's a placeholder ([docs/j1939.md](j1939.md)). The frames go out
as our simulation, `TX-S`, not as `REP`, which means "a file on screen" where nothing was
transmitted.

**From a script.** A replay is not only Start's: Lua's `replay.start` and Python's
`net.replay` play a recording onto a row of a running project through the same player and the same
subtraction, and pause, seek, change speed and loop it from the script
([scripting.md](scripting.md#replay-and-recording), [scripting_python.md](scripting_python.md#14-replay-and-recording)).
The headless runner and the Python package bring a `mode: replay` row up as a plain bus — it plays
when the script says so. `record.start` / `net.record` write a row's traffic to a candump `.log`
with each line's origin, `T` for a frame this process sent and `R` for the rest; the GUI's Record
writes the same.

## Running it without the GUI

```bash
scripts/runtests.sh --project projects/sim-demo.blobnet tests/diag_basic.lua
```

The headless runner brings up the same simulation and executes Lua test scripts against it,
exiting non-zero if any fail — which is what CI uses. The ECUs are built by the same code the
GUI uses, so simulated behaviour matches.

Database paths and vendor bitrates are handled exactly as the GUI handles them — `databases:`
entries resolve against the project file's own directory, and a PCAN or Kvaser channel is
opened at its configured rate — so a project kept anywhere on disk, at any bitrate, behaves the
same either way. Paths you pass on the command line are made absolute before the wrapper
changes to the repository root, so `--project my.blobnet` works from whatever directory you
happen to be in.

See [scripting.md](scripting.md) for the test API.

## What it cannot do yet

- **Diagnostics are stateless between requests beyond session and security state.** A
  simulated ECU serves the DIDs and DTCs the project — or its description — gives it; it does
  not model transfer (`0x34`-`0x37`); routines (`0x31`), memory (`0x23`/`0x3D`) and IO control
  (`0x2F`) reach only what its `uds:` block or its description declares — a routine of the block
  answers the fixed record given for each control, whatever the request carries, and one of the
  description runs no application code. Neither writing a DID nor adjusting an `io:` DID affects
  the signals the ECU transmits; the `control` of a description's live DID does.
- **One logical address per DoIP channel.** An entity answers for itself; several ECUs over
  Ethernet means several channels.
- **LIN is its own kind of row.** A LIN bus is a project row (`adapter: lin`, schema v12) that
  runs headless, from Lua, C and Python, and in the GUI, simulating the LDF nodes its `simulate:` names (and running a master's schedule);
  it is not in recordings yet ([lin.md](lin.md)).
- **Generators are open-loop.** A signal's value follows its formula and cannot react to what
  the ECU under test sends. Closed-loop behaviour belongs in a Lua script.
