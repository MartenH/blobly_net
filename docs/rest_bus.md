# Rest-bus simulation

An ECU on a bench is alone. It expects the car around it: the other nodes' cyclic messages, their
alive counters and checksums, network management, an answer when it asks. Without them it sets
timeout DTCs, refuses to leave its fallback mode, or simply goes to sleep. A **rest bus** is that
car, played by Blobly Net: the ECU under test is the one real node, and every other node on its
buses is simulated.

**Quick start.** In the project, add one line to the bus the ECU sits on, naming every node of its
database except the ECU under test and the tester you play yourself:

```yaml
    simulate: [BodyECU, ChassisECU, BatteryECU]
```

Set the bus's adapter, press **▶ Start**, and the `TX-S` rows in the trace are the rest bus.
With several buses, name the ECU under test once instead and every bus simulates the rest of
its database ([below](#or-name-the-ecu-under-test-once)), or have the whole project written from
the databases ([below](#or-have-the-project-written)).

![A DBC or ARXML database feeds Blobly Net's simulated nodes, which put cyclic frames on the CAN bus, with E2E counters and checksums where the database declares them; from the project they also answer UDS requests and, where the bus's NM cluster is configured, announce network management. The real ECU under test sits on the other side of the bus, and a Python or Lua test sets signals in the simulated nodes and checks what the ECU under test sends back.](rest-bus.drawio.svg)

There are two ways to build one:

| | from the database | from a recording |
|---|---|---|
| what you need | the bus's DBC or ARXML | a capture of the real car, and the DBC to say who sent what |
| what it sends | the other nodes' messages, at the database's timing | the capture, with the ECU under test's own frames taken out |
| counters and checksums | fresh per frame, where the database's E2E declaration or a `protect:` entry names them (otherwise a counter signal holds its start value) | the recorded ones; they jump back where a loop wraps |
| signal values | start values, generators, or values a script sets | the car's real values and jitter |
| answers requests | yes, through the project: the built-in UDS server or `uds:` servers, and `responses:` rules on a node | no |
| faults on demand | yes | no |

**Start from the database.** It needs nothing but the file the OEM already gave you, it behaves
the same on every run, and a test can set any signal a simulated node sends (all but the E2E
counter and checksum) or drop or corrupt any of its messages on purpose. Replay is the second way,
for when real signal behaviour matters more than control ([below](#from-a-recording-instead)).

This page is the guided path. [simulation.md](simulation.md) has the full rules for each piece.
A project lists its buses under `buses:`; each entry is a **row** (one row of the Buses panel)
with its adapter, its databases and what is simulated on it.

## From a DBC, in one line

**The rule: in `simulate:`, name every node except the ECU under test and the tester you play
yourself.** The node names are the DBC's `BU_` line, which the DBC editor shows under **ECU Nodes
(BU_)**. The network owns the database, so a simulated node never restates an id, a cycle time or
a signal's position; move a signal in the DBC and the rest bus follows
([the model](simulation.md#the-model-networks-own-the-database)).

[`projects/restbus-db.blobnet`](../projects/restbus-db.blobnet) is a complete rest bus, with no
hardware and no drivers:

```yaml
project:
  name: Rest bus from the database
  version: 2

buses:
  - name: CAN1
    adapter: virtual
    address: RESTBUS
    databases:
      - ../dbc/blobly_net.dbc
    simulate: [BodyECU, ChassisECU, BatteryECU]
```

The demo database names five nodes: `SUT`, `Tester`, `BodyECU`, `ChassisECU` and `BatteryECU`.
`SUT` is the ECU under test. `Tester` is the role your test plays: its only message, `Request`,
has no cycle, so a simulated `Tester` would send nothing anyway. Those two are left out.

In your own project, type the `simulate:` line under the bus in **Configuration ▸ File** and
press **Save text** (the Buses tab has no field for it). Then press **▶ Start** and check:

- the **Simulation** panel lists the bus with its simulated nodes;
- the trace fills with `TX-S` rows, one per simulated frame;
- headless, the start line says `simulating 3 node(s)`.

What each named node then sends, all read from the DBC:

- every **cyclic** message it transmits (as the `BO_` transmitter or in `BO_TX_BU_`), at its
  `GenMsgCycleTime` (else the file's default), the first one after `GenMsgStartDelayTime`;
- every signal at its **start value**: `GenSigStartValue`, else the file's `BA_DEF_DEF_` for it,
  else raw 0. Raw 0 is not physical 0: the demo's `InteriorTemp` has offset -40, so it reads
  -40 °C;
- an **event** or **mixed** message (`GenMsgSendType`) when the raw value of one of its signals
  changes, by a generator that moves with time (`sine`, `sawtooth`, `stepmod`) or by a value a
  script sets or clears: once plus `GenMsgNrOfRepetition` repetitions, `GenMsgCycleTimeFast` apart
  (10 ms where the file states neither that nor a delay), never closer than `GenMsgDelayTime`.
  A mixed message keeps its cycle as well;
- a message **one of whose signals says it sends it** (`GenSigSendType` on write or on change)
  when the raw value of such a signal changes, whatever the message's own send type: a cyclic
  message besides its cycle, a message with no send type of its own by this alone. A change of
  its other signals sends nothing, and the repetitions follow only a `…WithRepetition` signal;
- a **multiplexed** message with its multiplexor first and only the selected page's signals;
- a message in the **format** its database states for it (classic, CAN-FD, BRS), else the row's.

What it does not send:

- an event-only message nothing changes. A start value is not a change, and neither is a `const`
  or a `counter` generator, so such a message stays silent until a time-moving generator or a
  script changes one of its signals;
- a message with neither a cycle time, an event send type nor a signal that sends it, such as
  `Tester`'s `Request`;
- anything, if the node owns no message in the DBC. That is reported, since a node listed only in
  `BU_` transmits nothing.

The node's entry in the Simulation panel (expand it) and the headless runner's output say how
many of its messages are never sent, and the panel shows each such message in grey with the reason. [The whole rest of the bus, quickly](simulation.md#the-whole-rest-of-the-bus-quickly)
has the exact timing rules.

Do not list a node named **`SUT`** expecting the plain DBC-derived node: a `SUT` with no
`signals:` or `responses:` of its own gets the demo database's hand-tuned model instead
([the exception](simulation.md#the-whole-rest-of-the-bus-quickly)).
[`projects/restbus-2vcan.blobnet`](../projects/restbus-2vcan.blobnet) is the other way round:
on two vcan buses it simulates `SUT` too, with generators and a response rule of its own, as a
stand-in for an ECU that is not on the bench.

**On a bench**, change the adapter: `adapter: socketcan` with `address: can0` on Linux, with the
link brought up at the bus's bitrate (`ip link set can0 up type can bitrate 500000`), or
`adapter: pcan` / `kvaser` / `vector` with `bitrate: 500000` on Windows
([can_hardware.md](can_hardware.md), [windows_can_hardware.md](windows_can_hardware.md)). If the
ECU answers diagnostics on `0x7E0` / `0x7E8` itself, add `builtin_uds: false`
([below](#diagnostics-in-the-rest-bus)), or two ECUs answer every request. One row per bus the
ECU sits on, each with its own database and `simulate:` list.

## Or name the ECU under test once

An ECU on several buses needs a `simulate:` list per bus, and each list is the bus's database
minus the same one name. So say the name instead, once, under `project:`:

```yaml
project:
  name: Rest bus by the ECU under test
  version: 15
  under_test: [Body]

buses:
  - name: chassis
    adapter: virtual
    address: UT_CHASSIS
    databases:
      - ../dbc/e2e_places.dbc
  - name: cabin
    adapter: virtual
    address: UT_CABIN
    databases:
      - ../dbc/nm_attrs.dbc
```

That is [`projects/restbus-under-test.blobnet`](../projects/restbus-under-test.blobnet). On
every enabled CAN bus with a database, each node that database gives a message to send is
simulated, except the ones listed: `Brake` on `chassis`, `Door` and `Seat` on `cabin`, nothing of `Body`'s.
A database added to a bus, or a node added to a database, is in the rest bus at the next Start
with nothing to edit.

- **List everything real on the bench.** The ECU under test, a second real ECU beside it, and
  the tester node if the database has one whose messages your test sends itself. A tester node
  with no cyclic message may stay out of the list: simulated, it sends nothing.
- **A simulated node is an ordinary one.** It sends what a node named in `simulate:` sends, the
  Simulation panel lists it, and a fault or a value set from a script names it as any other. To
  give one of them generators or responses, write its `nodes:` entry on the bus
  ([below](#making-it-behave)); the entry is used in place of the plain node.
- **A bus with its own `simulate:` list keeps to it.** The list is that bus's whole rest bus
  and nothing is added, so one bus can differ from the rest of the project. A `nodes:` entry
  counts beside the derived nodes. A bus that names an ECU under test in either simulates it,
  and the project says so when it is opened.
- **A name no database has a message for** leaves nothing out; the Log, or the runner's output,
  says so.
- **Two rows on one wire**: the first enabled row with a database, in file order, carries the
  rest bus, so the wire is simulated once; a node the other row configures in its `nodes:` is
  that row's.
- **A wire that only listens** (`listen_only`), or one a row **replays a recording** onto
  ([below](#from-a-recording-instead)), gets none: nothing may be sent on the first, and the
  recording is the second's rest bus.
- **A node is left out, not a message.** A message with several transmitters (`BO_TX_BU_`) is
  sent by each simulated one, so one the ECU under test shares with a simulated node goes out
  beside the ECU's own. That is said too.
- The databases may be DBC or ARXML. DoIP, SOME/IP and LIN rows are not touched.

The key has no field in the Buses tab: type it in **Configuration ▸ File**. A project with it
declares `version: 15`; an older build would drop the key on its next Save.
[`tests/rest_bus_under_test.lua`](../tests/rest_bus_under_test.lua) is the demo's suite.

## Or have the project written

Given the databases and the name of the ECU under test, the project above can be written for
you: one bus per database, `under_test:` naming the ECU, nothing else to type.

**In the app**, the Configuration panel's **New rest bus...** does it:

1. **Add database...** once per bus: a `.dbc`, or an `.arxml`, which gives a bus per CAN cluster.
   Each row shows the rate its database states and starts on an in-process bus; pick its adapter
   and address there, or later in the Buses tab.
2. Tick the **ECU under test** among the nodes the databases name.
3. Read **What Create makes**: per bus the nodes that will be simulated, or why the plan is
   refused.
4. **Create** replaces the open project with the rest bus, unsaved; **File ▸ Save As** keeps it,
   and **▶ Start** runs it.

With a recording of the real network, the buses also learn what their databases do not state
([Written from a recording](#written-from-a-recording)):

1. **Recording...** takes an `.mf4` or a candump `.log`. Each row gets a **recorded bus** field:
   leave it empty and a bus learns from the recorded bus whose ids its database defines, or type
   the recorded bus's name where that is not the one.
2. **Create...** asks where the project goes, since what the buses learned is written in files
   beside it. The recording is read while the dialog says so; then the project and those files
   are written and the project opened in place of the open one, with what each bus learned in
   the Log. A file in the way is refused unless **replace existing files** is ticked, and Cancel
   while the recording is read writes nothing.

**From Python**, the same in one call:

```python
import os
import tempfile

import blobly

path = os.path.join(tempfile.mkdtemp(), "bench.blobnet")
notes = blobly.restbus.create(
    path, under_test="Body",
    buses={"chassis": "dbc/e2e_places.dbc", "cabin": "dbc/nm_attrs.dbc"})
print("\n".join(notes))

with blobly.Project(path) as net:
    net.wait_ready(5000)
    cabin = net.channels.cabin
    cabin.expect(cabin.messages.DoorState, 1000)
```

The notes say what was made:

```text
chassis on inproc:chassis (500000): simulates Brake; Body sends nothing here
cabin on inproc:cabin (500000): simulates Door, Seat; Body left out
chassis: its databases state no baudrate; set to 500000
cabin: its databases state no baudrate; set to 500000
```

- **A bus per database.** `buses` maps a bus's name to its database (a `.dbc`, an
  `.arxml#Cluster`, or a list of them for one bus); a plain list of databases names each bus
  after its file. The project holds references to the files, relative to itself where they share
  a folder above, never a copy.
- **In-process until you attach it.** A bus is an in-process one named after it, so the project
  runs with no hardware. `interfaces={"cabin": "can0"}` attaches a bus at creation; later, change
  the row's adapter, or attach it for one run (`blobly.Project(path, interfaces=...)`,
  `--interface` on the runner).
- **The rate is the database's.** A DBC's `Baudrate`, `BaudrateCANFD` and `BusType` attributes,
  or an ARXML cluster's rates, set the row's bitrate, CAN-FD and data rate. A database stating no
  rate gets 500000, and the notes say so. Check it against the bench before attaching an adapter.
- **Refused, with nothing written:** a database that does not load, an ECU under test no
  database names (the nodes they name are listed, so a misspelt name is caught here and not on
  the bench), two buses on one wire, and a file that already exists unless `overwrite=True`.
- **With a recording** (`recording=`), each bus also learns what its database does not state:
  [written from a recording](#written-from-a-recording).
- **The notes are worth reading.** They carry per bus which nodes a run will simulate, then a bus
  whose files state no rate or different ones (the first is used), then what the reader said
  about the databases. An ECU under test that only receives on these buses leaves nothing out, which is a
  valid rest bus and is said.
- The built-in diagnostic server is off in the created project (`builtin_uds: false` on each
  bus): the ECU under test is real, and nothing should answer diagnostics beside it.
- **The nodes the ECU under test asks answer it.** Where it sends diagnostic requests itself, as
  a gateway or a body computer does, each node it asks gets a diagnostic server of its own
  ([below](#requests-the-ecu-under-test-sends)).

From a source checkout, the same from the command line
([source checkout only](building.md#command-line-tools-source-checkout-only)):

```sh
restbus --create bench.blobnet --exclude Body \
    --dbc dbc/e2e_places.dbc --map cabin,can0,dbc/nm_attrs.dbc
```

`--dbc` is a bus named after its file on an in-process bus, `--map <name>,<interface>,<dbc>` one
with a name and an interface of its own; `--name` names the project and `--force` overwrites.

## From AUTOSAR ARXML

An ARXML system description is a database entry like a DBC. The shipped fixture
`dbc/example.arxml` has one CAN cluster, `Body`, and three ECUs; with `ECU_A` under test:

```yaml
  - name: CAN1
    adapter: virtual
    address: BODY
    protocol: canfd               # Body carries a CAN-FD frame
    bitrate: 500000
    data_bitrate: 2000000
    databases:
      - "../dbc/example.arxml#Body"
    simulate: [ECU_B, ECU_C]
```

`#Body` names the cluster, which a file with several clusters requires. The cluster carries a
CAN-FD frame, so the row is CAN-FD; Start warns when it is classic. `ECU_C` follows the rule but
sends nothing here: its one frame, `Wide`, is event-only, and nothing changes its signal until a
generator or a script does.

A PDU's transmission timing is read as a DBC's `GenMsg*` attributes are: its mode as the send
type (cyclic, event or mixed), its `NUMBER-OF-REPETITIONS` and `REPETITION-PERIOD` as the
repetitions and their spacing, its `MINIMUM-DELAY` as the least time between two sends. So an
event or mixed frame is sent on a change and repeated as the file says, by the rules above.

The file is read natively, so it stays the source of truth: nothing is regenerated when the OEM
sends a new one. What the reader could not resolve, or chose not to extract, is reported on load
rather than dropped, and so is what the simulation does differently from the file: an event or
mixed frame is sent on a change of any of its signals (`TRANSFER-PROPERTY`, which says which
signals trigger a send, is not read), a cyclic `TIME-OFFSET` is not kept, and a SecOC layout is
carried but not stamped.

**Import ARXML...** in the Configuration panel builds the rows for you. It takes an `.arxml`, an
`.arxmodel.toml` (several files merged as one description), or an ExtractEditor `.e3proj` (which
also ticks the ECU its extract is of):

1. map each CAN cluster onto an interface, or leave it out;
2. tick the ECUs under test;
3. leave **simulate every other ECU that sends on an imported cluster (rest bus)** ticked (it is
   by default);
4. **Import**.

Each mapped cluster becomes a row reading `net.arxml#<Cluster>` at the cluster's rate (CAN-FD
when the cluster carries an FD frame), with every ECU that sends on it but the ones under test in
`simulate:`. The rows hold references only: frames, timing and E2E stay in the file. The rates are
the one thing copied, so Start warns when a row no longer matches the cluster it reads, as a
reissued extract can leave it: its CAN-FD setting on any adapter, and its rate and data rate where
Blobly Net sets them (PCAN, Kvaser, Vector, CANsub; on SocketCAN the rate is `ip link`'s).

For a tool that needs a DBC, `cmd/arxml2dbc` ([source checkout only](building.md#command-line-tools-source-checkout-only)) exports one with the E2E contract as attributes
wherever the DBC attributes can express it (the load notes name any contract it leaves out).
[simulation.md](simulation.md#the-model-networks-own-the-database) has the reader's rules.

## Making it behave

Start values are enough for an ECU that only checks the messages arrive. When it reacts to their
content, give the signals behaviour. There are three ways, and they combine.

**Generators in the project**, per signal of a simulated node. The node keeps every other signal
at its start value:

```yaml
    simulation:
      - name: ChassisECU
        signals:
          - { name: WheelFL,       type: sine,     offset: 60, amplitude: 8, freq: 0.9 }
          - { name: BrakePressure, type: sawtooth, min: 0, max: 1500, period: 6 }
      - name: BodyECU          # no signals: the same as listing it in simulate:
```

The value sources are `const`, `sine`, `sawtooth`, `counter` and `stepmod`
([with real signal behaviour](simulation.md#with-real-signal-behaviour)). The GUI has no field to
type a value into a simulated signal; a value changes through a generator like these or a script.

**One signal set from a test**, while everything else goes on as the project makes it: a pedal
pressed, a door opened. The value is written over the node's own source and **before protection**,
so the checksum covers it and the receiver sees a valid frame:

```lua
sim.set("CAN1", "ChassisECU", "BrakeStatus", "BrakePedal", 80)   -- from the next frame
expect_signal("CAN1", 0x301, "BrakePedal", 80, 1000)
sim.clear("CAN1", "ChassisECU", "BrakeStatus", "BrakePedal")     -- back to the project's source
```

From Python it is `net.set_signal(...)` / `net.clear_signal(...)`, and from C `bb_sim_set` /
`bb_sim_clear`. A value that cannot reach the wire is refused: the E2E counter or checksum, a value
wider than the signal, a node or message that is not simulated there. A value past the signal's
declared range is allowed, since a test sends one on purpose
([setting a signal](simulation.md#setting-a-signal)).

**The bits no signal covers** go out as 0 unless the row or the ARXML states a fill byte, as an
AUTOSAR sender's unused-bit pattern does: `fill: 0xFF` on the row
([fill](simulation.md#the-bits-no-signal-covers-fill)).

## Protection and network management

A real ECU rejects a frame whose alive counter does not advance or whose checksum is wrong, and
usually sets a DTC for it. A rest bus that gets this wrong looks exactly like a broken bench.

**E2E is stamped by each simulated sender.** A message whose DBC declares it (`E2ECounterSignal`,
`E2ECrcSignal`, `E2EProfile`, `E2EDataId`, defined in [dbc_attributes.md](dbc_attributes.md)), or
whose ARXML states it, is protected with no configuration at all: the simulated `Chassis` of
[`projects/e2e-demo.blobnet`](../projects/e2e-demo.blobnet) stamps its `BrakeStatus` that way.
For a database that declares nothing, a `protect:` entry on the node says the same:

```yaml
    simulation:
      - name: Chassis
        protect:
          - { message: BrakeStatus, counter: BrakeCounter, crc: BrakeCrc, profile: autosar_p01, data_id: 0x1244 }
```

The counter and checksum are named by signal, so their width and position come from the database.
`autosar_p01` and `autosar_p05` are AUTOSAR E2E Profiles 1 and 5 as specified; the other profiles
are checksum primitives for OEM schemes. A `protect:` entry overrides the database's declaration,
for example a wrong Data ID on purpose
([end-to-end protection](simulation.md#end-to-end-protection-counter--checksum)). A declaration
Blobly Net cannot apply is reported at load, and the message goes out unprotected. From ARXML that
means a profile other than PROFILE_01 or PROFILE_05, a data-id mode other than ALL-16-BIT, or a
protected range that is not the whole frame.

**Network management.** To keep the network awake for the ECU under test, the simulated nodes
announce their NM PDU on the cluster's cycle while the run is up. A DBC that carries Vector's
AUTOSAR NM attributes (`NmAsrMessage` on its NM messages, `NmAsrNodeIdentifier` on its nodes,
the network's `NmAsrCanMsgCycleTime`) states all of it, and the nodes announce with nothing in
the project. With a DBC that does not, state the cluster on the row and each announcing node's
NM id and NID on the node:

```yaml
    nm: { lo: 0x500, hi: 0x53F, timeout_ms: 2000, cycle_ms: 200 }
    simulation:
      - name: BodyECU
        nm: { id: 0x511, nid: 0x11 }
```

A node without its own `nm:` entry announces nothing there, and a row's range with no `cycle_ms`
announces nothing at all. An ARXML cluster gives each ECU's NM id but not its NID, so a node adds
`nm: { nid: … }`; blobly_emb's `system.toml` (the system description of Blobly's embedded ECU
framework) gives both. A script releases the network, and the nodes fall silent, then requests it
again: Python `ch.nm().release()` / `ch.nm().request()`, Lua `nm.release(ch)` / `nm.request(ch)`
([network management](simulation.md#network-management), [nm.md](nm.md#simulated-nodes-announce)).

**Checking the ECU under test's own protection.** The node you do not simulate is the one whose
counter and checksum most need checking. Describe them in the row's `verify:` block:

```yaml
    verify:                       # what the ECU on the bench should be sending
      - { message: BrakeCommand, counter: CommandCounter, crc: CommandCrc, profile: autosar_p01, data_id: 0x2201 }
    simulation:                   # the rest of the bus
      - name: Chassis
```

A frame that fails shows `!CRC`, `!CNT stalled`, `!CNT skipped` or `!LEN` beside its name in the
trace, and a script reads a verdict on each received frame (the same ones, plus `timeout` where
the message declares `E2ETimeout`)
([checking the other side's protection](simulation.md#checking-the-other-sides-protection)).

## Messages longer than a frame: CAN TP

A classic CAN frame holds 8 bytes. A database converted from an AUTOSAR system description
gives some messages more, and says how they cross the bus: by CAN TP (ISO 15765-2), the
transport diagnostics use. In a DBC that is `CanTpFcFrameId` on the message — the id its
receiver's Flow Control comes on ([dbc_attributes.md](dbc_attributes.md#read-not-ours)).

```text
230  10 14 F4 01 00 00 00 00    Dash   First Frame: 20 bytes, and the first six of them
231  30 00 02 00 00 00 00 00    Body   Flow Control: go on, no block limit, 2 ms apart
230  21 00 00 00 00 00 00 00    Dash   Consecutive Frame 1
230  22 00 00 00 40 E2 01 00    Dash   Consecutive Frame 2, the last
```

The simulated nodes play both ends, with nothing in the project:

- **A node sends its own such message** as one Single Frame where it is up to 7 bytes, else as
  a First Frame, and the Consecutive Frames once the receiver's Flow Control clears them — as
  many as its block size allows, its STmin apart. Signals, generators, values a script sets,
  E2E and the cycle are the message's own, as for any message; only its way onto the bus
  differs. With no Flow Control within a second the message ends at its First Frame, said once
  (`Body_Status: no Flow Control within 1000 ms of its First Frame`); its next cycle starts
  again. A cycle that comes while the one before is still going out is left out; a change
  that would send it waits until that one has ended. A frame of it the bus does not take ends
  it, said once.
- **A node answers.** The message a `CanTpFcFrameId` names is that Flow Control's frame, and the
  node the database gives it to answers every First Frame of the message it belongs to — the
  ECU under test's too, which is the point: with nobody answering, each of its long messages
  ends at its First Frame, and most ECUs report the receiver missing. The Flow Control states
  the block size and STmin its database gives the frame (`CanTpBs`, `CanTpSTmin`), and a new one
  goes out after each block. Such a frame is never sent on a cycle of its own.
- **Between two simulated nodes** the whole exchange is on the bus.

The run says per node what it does this way:

```text
Body: by CAN TP, where the bus is classic: sends 1 of its messages as a First Frame and the
  Consecutive Frames its receiver's Flow Control clears; answers the First Frames of 2 messages
  with Flow Control
```

Every frame of it is a classic one. On a CAN-FD bus such a message is sent as the one frame it
is, and nothing is answered. Two messages that name each other's id — a request and its response
on one pair of ids — are each sent this way, and each id carries the other's Flow Control. A `drop`
[fault](#robustness-fault-injection) on a Flow Control frame has its node answer none, which is
how a script takes the receiver away; no other fault and no set value applies to it, since the
frame is not built from its signals.

`projects/cantp-demo.blobnet` is the example: `Ecu` is under test, `Body` and `Dash` are
simulated, and `tests/cantp.lua` plays the ECU with raw ISO-TP channels.

```sh
v -enable-globals run cmd/script --project projects/cantp-demo.blobnet tests/cantp.lua
```

In the GUI's trace each of those frames says what it is to the transport, and the frame that
completes a message is followed by a row of the message itself (flags `TP`), its payload whole:

```text
0x230  Dash_Info     CAN TP First Frame of 20 bytes                          8       10 14 F4 01 00 00 00 00
0x231  Dash_Info_FC  CAN TP Flow Control: continue, block size 0, STmin 2 ms 8       30 00 02 00 00 00 00 00
0x230  Dash_Info     CAN TP Consecutive Frame 1                              8       21 00 00 00 00 00 00 00
0x230  Dash_Info     CAN TP Consecutive Frame 2                              8       22 00 00 00 40 E2 01 00
0x230  Dash_Info     CAN TP · 20 bytes                                       20  TP  F4 01 00 00 00 00 00 00 …
```

The message's row is the one that expands into signals, that the Signals panel shows and a plot
reads, and that end-to-end protection is verified on; a transport frame is decoded
as nothing, since its bytes are the transport's and a piece of the payload. The two are
separate groups in the grouped view, so the message's count and cycle are its transfers'. A
loaded recording is shown the same way. A transfer that never completes has no row of the
message. The simulated nodes' own transfers are rejoined from their echo, so on an adapter that
hands none back (PCAN, Kvaser) the trace shows their frames only.

A recording is read as the bus is. The coverage report and the rest bus written from a recording
read a carried message once per transfer, whole, at the time of its First Frame: its cycle is its
transfers', its values its payload's, and where it came on no cycle its track holds each
occurrence as the sender's frames of it — the First Frame and the Consecutive Frames, as a log of
the bus holds a message longer than a frame — which the simulated node then sends by CAN TP
again, at the length it was recorded. The Flow Control frames are counted and are nobody's
message; nothing is learned of them, and a learned file that names one says so at Start. A
transfer cut short is no occurrence, though its message counts as recorded. On a recorded CAN-FD
bus a frame on such an id is the message itself.

## Diagnostics in the rest bus

Each wire with simulated nodes runs one built-in UDS server on `0x7E0` / `0x7E8` unless a node on
that wire has a `uds:` block of its own; the headless runner's start line says `+ UDS server`.
When the ECU on the bench answers those ids itself, turn it off with `builtin_uds: false` on the
row (any enabled row on the wire turns it off for the wire).

Give a simulated node a `uds:` block and it becomes its own diagnostic target, with its own
addresses, DIDs and DTCs, so a tester can address each simulated ECU apart
([a UDS server per ECU](simulation.md#diagnostics-a-uds-server-per-ecu)). A node's `responses:`
rules answer a request frame with a response frame ([answering requests](simulation.md#answering-requests)).
On a J1939 bus a simulated node answers a Request for a parameter group it sends, with nothing
to configure ([j1939.md](j1939.md#a-request-for-a-parameter-group)).

Over Ethernet, a `type: doip` row hosts a DoIP entity for the node listed in its own
`simulation:`. That node is addressed by the row's `tester_address` / `ecu_address` and has no
CAN ids; one entity per row, so give it the same DIDs to serve the same identity as a CAN node
([over Ethernet](simulation.md#the-same-ecu-over-ethernet-doip)). Where a blobly_emb `system.toml`
describes the ECUs, a simulated server addressed like one of its nodes answers as that node's
`ecu.toml` describes it: its DIDs at their sizes, its session and security gates, its faults
([described servers](simulation.md#described-servers-an-ecu-as-blobly_emb-describes-it)).

### Requests the ECU under test sends

An ECU that reads its neighbours by UDS (a gateway, a body computer) expects them to answer.
[Creating the rest bus](#or-have-the-project-written) gives each node it asks a `uds:` block, on
the ids the two use:

```yaml
    simulation:
      - name: Door
        uds:
          rx: "0x730"          # the ECU under test asks here
          tx: "0x738"          # Door answers here
          functional: "0x732"  # and it answers what is asked of every node
          dids:
            - { id: "0xF190", text: "YV1AB12C3D4567890" }
```

**Who answers whom** comes from the databases and from the recording, where there is one:

- A DBC says which messages are diagnostics with Vector's `DiagRequest`, `DiagResponse` and
  `DiagState` ([dbc_attributes.md](dbc_attributes.md)). A request the ECU under test sends is
  paired with the response whose Flow Control the two give each other (`CanTpFcFrameId`), else
  the one with its `DiagConnection`, else the one sent by the node that receives the request, which
  also decides where several fit. One that leaves several, or none, is said and gets no server.
- A recording shows the requests of the ECU under test and what came back, so a pair is found
  though the database states nothing, as long as it names who sends both messages. An exchange on
  ids no database defines is said and not set up. Where the recording shows another node
  answering than the databases state, the server is set up as recorded, and said.

**What a node answers with** is in no CAN database. With a recording, its server is given what
was read in it: each data identifier, read alone or with others, with the value it was mostly answered with, the trouble codes
with their last status, the routines with the records they returned. Then every different request
in the recording is put to the server, and the notes say how many it answers otherwise than the
real ECU did, and which. Without one, the server answers sessions and tester-present and refuses
every identifier; the notes name its ids, and its content is yours to list under `uds:`
([a UDS server per ECU](simulation.md#diagnostics-a-uds-server-per-ecu)).

What to know:

- A node has one server: one request id of its own and one for requests to every node
  (`functional`), answered on one id. Where the recording shows more, those with the most
  exchanges are served and the rest are said. A second request id that is not one for every node
  is served by the rules of one that is: single frames only, and no answer where a service or an
  identifier is not supported.
- The server is the one every simulated ECU has: it grants any session, its security access uses
  [the reference key](security_access.md), so an ECU under test with a key of its own is
  refused, and memory reads (`0x23`) and I/O control (`0x2F`) are answered only where you declare
  them.
- The message a node's server answers on is the server's to send. The simulation does not send it
  on a cycle, nothing is learned of it from a recording, and a fault or a value set on it is
  refused.
- On a CAN-FD bus the answers go out in frames of the length the recording shows, else of the
  length the database gives the response message, and in the frame format it states.

## Robustness: fault injection

A rest bus that only sends correct traffic answers one question: does the ECU work when everything
else does. The bench question is the opposite: does it notice when something is wrong. Break one
message of one simulated node, from the Simulation panel (untick the message to drop it; the others
are behind its `fault...` button) or a script:

| fault | what the ECU under test sees |
|---|---|
| `drop` | the message stops arriving: its timeout handling and DTC |
| `bad_crc` | the checksum no longer matches the payload |
| `freeze_counter` | traffic continues, the alive counter stops |
| `out_of_range` | one signal past its declared range, with a valid checksum |

```lua
sim.fault("CAN1", "ChassisECU", "WheelSpeeds", "drop")         -- until cleared
sim.fault("CAN1", "ChassisECU", "BrakeStatus", "drop", 3000)   -- 3 s, then it clears itself
sim.clear_fault("CAN1", "ChassisECU", "WheelSpeeds")
```

From Python: `net.fault(...)`, `net.clear_fault(...)`, `net.clear_faults()`. A fault that cannot
take effect is refused, for example `bad_crc` on a message the node stamps no checksum on (no
`protect:` entry and no E2E declaration in the database), so a test cannot pass for the wrong
reason ([fault injection](simulation.md#fault-injection)).

## From a recording instead

Replay a capture of the real car with the ECU under test **subtracted by DBC sender**: every frame
of a message the DBC says the excluded node transmits is withheld. The rest go out at their
recorded cadence, except remote frames, which are never replayed. A frame whose message has no
transmitter in the DBC, or is not in it, is replayed, so with an incomplete DBC some of the ECU's
own frames get through; check the counts **Scan recording** shows. In the GUI it is a
`mode: replay` row:

```yaml
  - name: CAN1
    adapter: socketcan
    address: can0
    mode: replay
    databases: [db/vehicle.dbc]
    replay: { source: logs/drive.mf4, bus: CAN1, exclude: [SUT_ECU], loop: true }
```

The row's **Scan recording** button lists the recording's buses and, per bus, the nodes the DBC
attributes frames to, with counts; tick the ECU under test to fill `exclude:`. The Replay panel
pauses, seeks, changes speed and loops while it runs.

### Diagnostics in a recording

A recording of a car with a tester attached holds the tester's requests and the ECU's answers,
usually on ids the DBC does not define (0x7E0/0x7E8, 0x18DAxxyy), so no node exclusion can
leave them out. Replayed, the recorded requests reach the live ECU, which answers them, and the
recorded answers go out too; a live multi-frame answer waits for a Flow Control, and the only
one coming is the recording's. **`withhold:`** lists ids that are not replayed, whoever sends
them, as ids and ranges:

```yaml
    replay: { source: logs/drive.mf4, bus: CAN1, exclude: [SUT_ECU],
              withhold: [0x7DF, 0x7E0-0x7EF, 0x18DA0000-0x18DAFFFF] }
```

An id matches a frame of that number of either kind (an 11-bit frame is never past 0x7FF). The
replay's report counts what the list withheld apart from what the exclusion did.

**Scan recording**, the replay's report and `restbus --dry-run` say which ids the DBC does not
define carry ISO-TP, and which of them answer each other:
`ISO-TP on ids the database does not define, replayed blind beside the live ECU: 0x7DF, 0x7E0,
0x7E8 (answering each other: 0x7E0 / 0x7E8) — add 0x7DF, 0x7E0, 0x7E8 to withhold: to leave them out`. An id is
named when every frame on it is a well-formed ISO-TP frame and one of them shows what only ISO-TP
does: a First Frame followed by its first Consecutive Frame, a Flow Control, or a Single Frame
carrying a UDS or OBD service or its answer. Cyclic signal data breaks the framing within a few
frames; a signal message that never does and whose first bytes spell a service would be named
too. In the GUI a **withhold them** button under the line adds the ids to the row's `withhold:`
field. `projects/replay-withhold.blobnet` replays a recording with a tester on it both ways.

### Answering requests during a replay

A replay row may simulate nodes as any CAN row does (`nodes:`): their `uds:` servers and their
`responses:` rules answer the live ECU while the recording plays, so with the recorded
diagnostics withheld the rest bus answers live instead of the recording answering beside it.
A node simulated on the replayed wire (by this row or another enabled row on it) sends its own
frames live, so where the recording holds them too, put the node in `exclude:` as well. The
replay's report says where it does not
(`SUT (20 frames) simulated on this wire and replayed too — add SUT to exclude: to send it live
only`), and Scan recording marks such a node beside its tick. Excluded, a node's recorded
messages that its simulation does not send (an event message nothing triggers) are not sent at
all:

```yaml
    mode: replay
    replay: { source: logs/drive.mf4, exclude: [SUT_ECU, BodyECU], withhold: [0x7DF, 0x7E0-0x7EF] }
    nodes:
      - name: BodyECU
        responses: [{ request: "0x101", response: "0x102", byte: 0, add: 1 }]
        uds: { rx: "0x7E0", tx: "0x7E8", dids: [{ id: "0xF190", text: "LIVE" }] }
```

`projects/replay-answer.blobnet` is the example.

Headless, `cmd/restbus` does the same from a source checkout (`./scripts/setup_env.sh` installs
the toolchain); `restbus` below stands for `v -enable-globals run cmd/restbus/main.v`:

```sh
restbus --source capture.mf4 --list                  # the buses the recording holds
restbus --source capture.mf4 --bus CAN1 --dbc db/vehicle.dbc --exclude SUT_ECU --iface can0
restbus ... --dry-run                                # what the subtraction would do, sending nothing
restbus ... --drop-unattributed                      # withhold frames no DBC transmitter claims
restbus ... --withhold 0x7DF,0x7E0-0x7EF             # withhold these ids, whoever sends them
restbus --source capture.mf4 --exclude SUT_ECU \
    --map CAN1,can0,db/CAN01.dbc --map CAN2,can1,db/CAN02.dbc
```

Several buses replay from **one clock**, so the cross-bus timing a gateway polices survives. An
`--exclude` naming a node that no mapped database declares is refused, because a typo would
subtract nothing; a node that only some of the databases declare is noted for the buses whose
database lacks it. A large `.mf4` or candump `.log` is streamed from the file rather than loaded. Lua's
`replay.start` and Python's `net.replay` play a recording onto a running project's row the same
way.

Prefer a recording when the ECU's behaviour depends on realistic signal values, jitter or event
traffic no generator reproduces. Prefer the database for everything else: a recording cannot
answer a request (withhold its recorded diagnostics and simulate the node that answers them,
above), its counters and checksums are the recorded ones (a receiver policing counter
continuity flags each loop wrap), and nothing in it can be changed or broken on demand. The two
mix: a replay row for one bus beside database-driven rows for the others. In the GUI the replay
row plays at Start; headless (the Lua runner, Python) it comes up as a plain bus and plays when
the script calls `replay.start` / `net.replay`
([replay](simulation.md#replay--playing-a-recording-onto-a-bus)).

## How much of the rest bus the databases give

Before choosing per bus between the database and a recording, measure. With the databases, a
recording of the vehicle and the name of the ECU under test, `restbus --coverage` says per
recorded bus what the nodes around the ECU sent, and what the simulated nodes send of it from
the database alone. It sends nothing and changes nothing.

```sh
restbus --coverage --source capture.mf4 --exclude SUT_ECU \
    --dbc db/CAN01.dbc --dbc db/CAN02.dbc
```

```text
CAN1 through db/CAN01.dbc: 60.0 s, 81250 frames, 98 of 100 ids defined
  other nodes sent 71 messages, 58012 frames; from the database alone the simulation
    sends at the recorded cycle                       52   81.3 % of the frames
    sends at another cycle than recorded               3    4.0 % of the frames
    never sends, though periodic in the recording      9   11.2 % of the frames
    never sends, and not periodic in the recording     7    3.5 % of the frames
  their protection: 14 windows declared
    stamped, and the recording reads as declared      11
    stamped, and the recording never populates it      1
    not stamped: the declaration cannot be applied     2
      2 x it names neither a counter nor a crc signal
  the ECU under test sent 27 messages, 23110 frames
  nobody's by the database: 2 ids it does not define (128 frames), 0 messages with no transmitter (0 frames)
  never recorded: 12 messages of other nodes, 5 of them sent by the simulation all the same
  nodes never heard: REAR_ECU
  answers to the ECU under test: 4 pairs found, of which about 0 by coincidence
    0x120 BodyCommand -> 0x2A0 DoorState
      WakeRequest -> Awake: 5 of 5 times, 60 to 160 ms; Off gives No, On gives Yes
    in doubt, something else may cause both: 3 (--detail lists them)
```

- **Which database a bus is read through.** The one defining the most of the ids the bus
  carries: by exact id, and for a database that declares J1939 by parameter group too. A bus is
  left unread, with the reason, where two databases define equally many or the nearest defines
  fewer than half; `--map CAN3,,db/CAN03.dbc` reads a bus through a database whatever its ids
  say.
- **The cycle.** A simulated node sends a message on the cycle its database states — an NM
  message (`NmAsrMessage`) on the network's NM cycle, where its sender has a node identifier to
  announce. That is the recorded cycle when the typical recorded gap lies within a fifth of it.
  A message the database gives no cycle — none stated, or a send type that is not cyclic — is
  never sent on its own; the recording says whether it came on a period all the same (eight gaps
  in ten within a quarter of the typical one, and at that gap for at least half of the bus's
  recording) or not. A burst now and then — a list's pages back to back, a message repeated
  while something is active — is not periodic: sent on its gap throughout, it would be many
  times the traffic recorded.
- **Protection.** Each E2E window a database declares is read against the recorded frames: the
  checksum computed again, the counter followed. A window reads as declared when no more than
  one frame in a hundred disagrees. A window whose counter and checksum never change over the
  recording, the checksum not the declared one, is one its sender does not populate in this
  vehicle: counted apart, since the
  simulation's live counter and checksum there are traffic the real bus never carried
  ([a recording says so](#written-from-a-recording)). A declaration that cannot be applied
  leaves its message unprotected, and the reason is counted.
- **Never recorded, never heard.** Messages the database defines and the recording does not
  show, and the nodes with none of their messages in it — nodes this vehicle does not have, most
  often. Naming them in `simulate:` adds traffic the ECU never met.
- **Answers.** What the other nodes seem to answer the ECU under test with
  ([below](#what-answers-the-ecu-under-test)).

`--detail` lists the messages behind every line but the first: each with the database's cycle and
the recorded one, each window that reads otherwise, each id nobody claims. A J1939 message
recorded from a source address its database does not spell is counted with its group, and said:
a simulated node sends it under the database's id. Frames of J1939 transfers and remote frames
are counted and not judged. On a bus whose database carries messages by CAN TP
([above](#messages-longer-than-a-frame-can-tp)) a line counts the transport's frames — `by CAN TP:
139 frames of messages longer than a frame, each message read whole; 35 Flow Control frames` —
and each such message is one frame per transfer in every other line. The databases' own load notes go to stderr. A large `.mf4` is read as
a stream. The report is the yardstick of [the rest bus built from a recording](rest_bus_design.md),
whose later steps move its numbers.

### What answers the ECU under test

A simulated node can answer a request with a [`responses:`](simulation.md#answering-requests) rule, if you know the
rule. The report's last block looks for candidates in the recording: a signal of another node that
follows a signal the ECU under test sends. It is a best effort and only a list to read. Nothing is
written to the project, and a recording shows that one thing came after another, never why.

A request is a change of a signal the ECU under test sends, or a frame of a message it sends on no
cycle. An answer is the same of another node on the same bus. A pair is listed when all of this
holds:

- The request came at least three times, and the answer followed in at least four of five, before
  the next request. The window is half a second, and one cycle more (at most a second) for an
  answer that travels in a cyclic message.
- The request's value decides the answer's, as often.
- The answer rarely changes without the request.
- Random moments would hardly do as well.

Each line gives how often the answer came, the shortest and the longest it took, and which value
gave which. An answer in a cyclic message waits for its next frame, so the shortest time is the
nearest to how fast the node reacts.

A pair is **in doubt** when something else may have caused both: another node's signal changes
before the request each time, or much of the bus changes at those moments, as at an ignition.
Those are counted, and listed with `--detail`. The number *by coincidence* is what the same search
finds when the requests are moved to other times, where nothing answers them: with 12 pairs found
and about 6 by coincidence, half the list is noise.

A short recording is enough if the function was used in it a few times. Switch it on and off three
times or more, some seconds apart, and at uneven intervals. What the search does not see: a signal
that takes more than 16 values or changes more than 1000 times (a measured value, a counter), the
counters and checksums of declared protection, messages in J1939 transfers, answers on another bus,
and an answer that was already at the value asked for.

## What a recording taught: `learned:`

The report's line *never sends, though periodic in the recording* is traffic the database could
not describe: it gives the message no cycle. That needs no replay row. It needs one fact per
message, written down beside the project, and then the simulated node sends the message itself,
with a live counter and checksum, a signal a test can set and a fault a test can inject. A bus
names that file with `learned:`:

```yaml
project:
  name: Rest bus
  version: 16
  under_test: [Body]

buses:
  - name: cabin
    adapter: socketcan
    address: can0
    databases: [db/cabin.dbc]
    learned: restbus/cabin.yaml
```

```yaml
# restbus/cabin.yaml
source: { recording: drive.mf4, bus: can1 }   # where it was read from; a remark, not opened
track: { file: cabin.log, span_s: 42.5 }      # the frames that came on no cycle, and how long the recording ran
messages:
  - message: LaneHeader      # no cycle in the database: on the bus it came every 50 ms
    cycle_ms: 50
    values:
      LaneCount: 2
      Quality: 87.5
  - message: DoorState       # the database's cycle is kept; one signal's value
    values:
      Angle: 35
  - message: SeatHeat        # declared protected; on the bus the window was never populated
    unpopulated: [SeatHeat]
    values:
      HeatCrc: 255
      HeatCounter: 15
  - message: DoorEvent       # came on no cycle: sent when the recording sent it
    track: true
    layout: "9aefab644f7d2faa"   # how the database read its frames then
```

Everything but a track's frames is by **name**, so the file follows a signal the database moves
or rescales.

- **`cycle_ms`** is the cycle the message is sent on, in place of the database's. A message the
  database sends on an event alone goes on being sent on a change too, and a minimum delay the
  database states between two sends of it still holds.
- **`values`** is where each signal starts, in physical units, in place of the database's start
  value. A generator in the project and a value a script sets still go over it, and clearing
  that value returns the signal to the learned one. A value the signal's bits cannot hold is
  held to the nearest they can.
- **`unpopulated`** names the protected windows of the message that its sender does not
  populate: each by its signal group's name, or by the message's where the window is the whole
  payload. The database's declaration no longer stamps such a window. Its counter and checksum
  are signals like the rest, sent at the values the file gives them, and a script reading the
  bus gets no E2E verdict for it. The message's other windows are stamped as declared, and a
  node's own `protect:` entry for the message still applies: that is the project's word.
- **`track: true`** is a message that came on no cycle: the simulated node sends it at the
  moments the recording did, the recording's span over and over. The file's own `track:` says
  where those are: `file`, a candump `.log` beside the learned file holding the frames of the
  tracked messages at their times from the recording's start, and `span_s`, how long the
  recording ran. Each occurrence goes out as a frame the node builds, not as a replayed one:
  the recorded payload, with a generator the project gives one of its signals and a value a
  script sets written over it, a fault injected into it, and its declared counter and checksum
  stamped live. Such a message is sent on no cycle and on no change, so a value set shows at
  its next occurrence, and the entry states no `cycle_ms`.
  [More below](#a-track).
- **`layout`** says how the database read a tracked message when it was recorded: a fingerprint
  of its id, its length, whether CAN TP carries it, and each signal's name, place, byte order,
  sign, scaling and multiplexing. The track holds bytes, so it does not follow a signal the
  database moves, as a value does; where the database defines the message otherwise by now, that
  is said when the project starts, and the recorded bytes still go out (none do where its id
  changed: the track has no frame of the new one). Create the rest bus from
  the recording again, or, where the track is still right, take the line out: a file without it
  (written by hand, or by an earlier version) is not checked.
- Only the frames the bus **builds** change: its simulated nodes and its generators. The trace
  decodes through the databases as they are. The frame a node announces network management on is
  its NM PDU on the cluster's cycle, and the file changes nothing of it.
- A message named `On`, `Off`, `Yes` or `No` is written in quotes, since YAML reads the bare word
  as a boolean.

What cannot be applied is said when the project starts, and the rest of the file still applies:

```text
warning: cabin: learned: the databases define no message LaneFooter
warning: cabin: learned: DoorState has no signal Ajar
warning: cabin: learned: SeatHeat declares no protected window Rear
warning: cabin: learned: the track holds no occurrence of DoorEvent
warning: cabin: learned: the databases have changed since the recording was read: DoorEvent is defined otherwise, and the track still sends the recorded bytes; create the rest bus from the recording again
```

A file that cannot be read, or that states something that is no cycle or no number, is said too,
and then nothing of it is applied to that bus; a strict load (`--strict`, `strict=True`) refuses
the project for either, and for a key the file carries that is not read. The file is read when the project is opened. A
project with the key declares `version: 16`; an older build would drop it on its next Save. The Configuration panel shows the row's file; the File tab is where it is named.

[`projects/restbus-learned.blobnet`](../projects/restbus-learned.blobnet) is the example, run by
[`tests/rest_bus_learned.lua`](../tests/rest_bus_learned.lua).

### A track

```text
(0.412000) can1 2A1#0100
(0.498000) can1 2A1#0000
(17.250000) can1 2A1#0100
```

The track is the format `candump -l` and the recorder write, so it can be read, cut and edited
by hand. Its interface column is not read.

- **Time** runs from 0 to `span_s`, and the track begins again when the span is over: the
  pause between its last frame and its first is the recording's own. A frame at or past the
  span is not sent, and said when the project is opened. The bus has one clock for its track:
  frames of several messages go out in the file's order, and a node switched on while the
  simulation runs joins the track where it stands.
- **Which frames.** Those whose id is a tracked message's in the bus's databases. Any other
  frame in the file is not sent, and counted in a warning at Start; a tracked message the file
  holds no frame of is named there too.
- **A message past 8 bytes** on a bus whose databases declare J1939 messages is in the file as
  a log of the bus holds it: the frames of its transfer, the announcement (a BAM, or the
  request of a connection) and the data packets after it.

  ```text
  (2.100000) can1 1CECFF21#20140003FFCAFE00
  (2.100000) can1 1CEBFF21#0140414243444546
  (2.100000) can1 1CEBFF21#024748494A4B4C4D
  (2.100000) can1 1CEBFF21#034E4F50515253FF
  ```

  The transfer is rejoined and is one occurrence of the message its group and source address
  name, at the time of the announcement; the node then sends it as it was recorded: every byte
  of it, whatever length the database gives the message (a database often gives a message 8
  bytes that is longer only now and then), and to the address it went to — a broadcast as a
  BAM, one to a node as a connection to that node ([J1939](j1939.md)) — paced as any the node
  sends. A group with no destination in its id (PDU2) is a BAM either way. The packets' own times are not kept. A transfer that is not whole (a packet missing,
  an abort) is not sent, and counted in a warning at Start; the answers of the receiving node
  need not be in the file.
- **The payload** is sent at the length the database gives the message. One recorded longer is
  cut, one recorded shorter is completed with the message's start values (on the multiplexor
  page it selects itself), and how many is said once when the simulation starts. Bits no signal covers go out as recorded: a `fill:` does
  not change them.
- **Who sends it.** The simulated node the database names as the message's sender. Where
  several simulated nodes send one message, the first of them sends each frame, once.
- **Falling behind.** For a simulation held up for more than 200 ms (a debugger, a sleeping
  laptop) the track's clock stood still: what was due follows at its recorded spacing, every
  message alike, and not in a burst. Editing the simulation while it runs (a node switched
  on, a generator changed) loses no frame: the track goes on after the last one it sent.
- A track file that cannot be read is said when the project is opened; its messages are then
  not sent, and the rest of the learned file still applies.

### Written from a recording

Nobody types that file. Creating the rest bus ([above](#or-have-the-project-written)) with a
recording of the real network writes one per bus:

```python
import os
import tempfile

import blobly

path = os.path.join(tempfile.mkdtemp(), "bench.blobnet")
notes = blobly.restbus.create(
    path, under_test="Body", buses={"cabin": "dbc/restbus_learned.dbc"},
    recording="projects/restbus-learned/drive.log")
print("\n".join(notes))
```

```text
cabin on inproc:cabin (500000): simulates Camera, Door; Body left out
cabin: learned from recorded bus can1 (3.9 s, 205 frames): 1 cycle its databases do not state, 6 signal values, 1 protected window its sender does not populate, 1 message that came on no cycle (5 frames in bench/cabin.log), in bench/cabin.yaml
cabin: its databases state no baudrate; set to 500000
```

From a source checkout
([source checkout only](building.md#command-line-tools-source-checkout-only)), `--source` on the
same command:

```sh
restbus --create bench.blobnet --exclude Body --dbc dbc/restbus_learned.dbc \
    --source projects/restbus-learned/drive.log
```

- **Which recorded bus.** Each bus is read from the recorded bus whose ids its databases define,
  as the coverage report matches them. Name it where that is not the one you mean:
  `recorded={"cabin": "can1"}`, `--recorded cabin=can1`. Where several recorded buses read
  through one bus's databases, the one with the most frames is learned from and the others are
  said; a recorded bus no database reads is said too.
- **A cycle** is learned for a message the database gives none and that came periodically, as
  the coverage report reads it, and for one whose recorded cycle lies more than a fifth from the
  database's. It is written to the
  millisecond, or as the round number it lies within a hundredth of: a message recorded every
  1002 ms is sent every 1000.
- **A value** is learned for each signal of another node's message, where it is not the
  database's start value: the value it held most, for a signal that held a few (up to
  sixteen); for one that moved, one from the middle of where it was (its median, to a
  sixty-fourth of the signal's range). A multiplexor or a signal with named values that held
  more than sixteen learns none, since the middle of names is no name.
- **A protected window never populated.** Some senders leave a declared E2E window empty: its
  counter and checksum hold one value through every recorded frame (two frames at least), and
  the checksum is not the one the declaration gives. The file names the window under
  `unpopulated:` and gives its counter and checksum the values they held, so the simulated node
  sends the window as it was recorded.
- **A message on no cycle**, one the database gives none and that came on none, is the bus's
  [track](#a-track)'s: the file marks it `track: true`, and the recorded frames of it are
  written to a track beside the file, each at its time from the recording's first frame. All
  buses' tracks begin there and span the same time, so they begin again together. Such a
  message learns no values, its payloads being the recorded ones. One recorded under another
  identity than the database's (a J1939 group from another source address) is written under
  the database's.
  - **A message that came as transfers** (J1939's transport protocol: one past 8 bytes)
    learns like any other: each whole transfer is one occurrence of the message, so its cycle
    and its signals' values are learned from them, and a message that came as single frames
    and as transfers is read from both, whatever priority its single frames carry. Where it
    came on no cycle it is the track's, and each whole transfer of it is written as a transfer
    of the database's message to the address it went to, at the time it was announced. A
    transfer the recording cuts short, or that was aborted, is not a whole one.
  - **A transfer the database's message would not go out as** — longer or shorter than the
    database gives the message, or to another address than its id names — cannot be sent from
    the database. Where the database gives the message no cycle it is the track's, though it
    came on one, and goes out as recorded. Where the database gives it a cycle it is sent as
    the database says, and the note counts such messages
    (`1 message came as transfers of another length, or to another address, than the database gives`).
  - A bus's track takes at most 100000 frames. Where one is full the tracks of every bus end
    there, and the note says how much of the recording they hold
    (`..., the recording's first 612.4 s`). Cycles and values are still learned from all of it.
  - A frame that answered something the ECU under test asked is in the track like any other:
    it goes out when the recording sent it, asked or not. A J1939 message is sent besides when
    a Request asks for its group ([j1939.md](j1939.md#a-request-for-a-parameter-group)).
- **Not learned:** the messages of the ECU under test; the counter and checksum of a protected
  window that was populated, which the simulated node stamps live; the frame a node announces
  network management on.
- **Where the files go.** A folder beside the project named after it (`bench.blobnet`:
  `bench/cabin.yaml`, and `bench/cabin.log` for its track). A bus that learned nothing gets no
  file. A file in the way is refused like the project's own, unless `overwrite=True`
  (`--force`).
- **The recording is not kept.** The project does not name it and a run never opens it; the file
  records its name and the recorded bus as a remark. Read the file, edit it, keep it in version
  control: it is the rest bus's own from then on.

The example's `restbus-learned/cabin.yaml` and `cabin.log` are what that command wrote from the
four-second recording beside them. The coverage report above measures the databases alone: the notes of a
create are what say how much a recording added.

## Running it

**In the GUI.** Open the project and press **▶ Start**. The **Simulation** panel lists each bus
with its simulated nodes; untick one while it runs to see what the ECU under test does when that
node goes quiet. The trace's `origin` column tells the parties apart: `TX-S` is the rest bus
(simulated nodes and a replayed recording), `TX` is you as tester, and `RX` is everything Blobly
Net did not send: the ECU under test, plus any other real node on the bus. Type `rx` in the trace
filter to see only frames that were not ours
([whose frame is this](simulation.md#whose-frame-is-this-the-traces-origin-column)). The
**Script** panel runs a Lua suite such as [`tests/rest_bus.lua`](../tests/rest_bus.lua) against
the running project.

**Headless, from Lua.** A suite names its project in a `-- @project` line in its leading comment,
resolved relative to the script, so it runs from any directory:

```lua
-- @project ../projects/restbus-db.blobnet
test("the brake pedal reaches the bus", function()
  sim.set("CAN1", "ChassisECU", "BrakeStatus", "BrakePedal", 80)
  expect_signal("CAN1", 0x301, "BrakePedal", 80, 1000)
end)
```

From a source checkout, `./scripts/runtests.sh` runs it (the first run compiles the runner):

```sh
./scripts/runtests.sh tests/rest_bus.lua
```

```
project: Rest bus from the database  (.../projects/restbus-db.blobnet)
channel CAN1 (inproc:RESTBUS): simulating 3 node(s) + UDS server

=== .../tests/rest_bus.lua ===
  ok   the rest bus is up
BodyStatus    0x200 from BodyECU    every  200.0 ms (DBC: 200 ms)
WheelSpeeds   0x300 from ChassisECU every   20.0 ms (DBC: 20 ms)
BrakeStatus   0x301 from ChassisECU every   50.0 ms (DBC: 50 ms)
BatteryStatus 0x400 from BatteryECU every  500.1 ms (DBC: 500 ms)
  ok   each simulated node sends its messages at the database's cycle
  ok   with no ECU attached, nothing of SUT's is on the bus
  ...
```

The measured cycles vary a little from run to run, and `UDS server` is the built-in one on
`0x7E0` / `0x7E8`. The runner exits non-zero when a test fails, and `--report run.json` writes the
verdict as data ([scripting.md](scripting.md#exit-status-and-the-run-report)).

**From Python.** The rest bus runs inside the script's own process. With `blobly` installed
(`pip install blobly`, or a checkout's `python/` on the path:
[setting up](scripting_python.md#1-setting-up)):

```python
import blobly

with blobly.Project("projects/restbus-db.blobnet") as net:
    net.wait_ready(5000)
    can1 = net.channels.CAN1
    net.set_signal(can1, "ChassisECU", "BrakeStatus", "BrakePedal", 80)
    frame, pedal = can1.expect_signal("BrakeStatus", "BrakePedal", 80, 1000)
    net.fault(can1, "ChassisECU", "WheelSpeeds", "drop", ms=500)
```

[`python/examples/rest_bus.py`](../python/examples/rest_bus.py) is the same story as a complete
script. For a test suite, blobly's pytest plugin starts the project once per module (or once per
session) and begins each test with every channel's queue read away, so a test hears only what
arrives during it; handlers and faults a test leaves behind are cleared after it
([testing with pytest](scripting_python.md#15-testing-with-pytest)).

**In CI.** Both run with no hardware on an `inproc:` bus, and the bench and the CI run can share
one project file: `--interface CAN1=inproc:CI` on `scripts/runtests.sh` attaches a row to another
interface for one run ([scripting.md](scripting.md#usage)); from Python it is
`blobly.Project(path, interfaces={"CAN1": "inproc:CI"})`, and the pytest plugin takes
`blobly_interfaces` / `--blobly-interface` the same way. A test of the rest bus alone runs
anywhere; a test of the ECU's answers needs the ECU, or a stand-in for it in CI. `tests/rest_bus.lua`
is the first kind, and its check that nothing of `SUT`'s is on the bus holds only with no ECU
attached.

## Limits

- **Generators are open-loop.** A signal follows its formula and cannot react to what the ECU under
  test sends; closed-loop behaviour belongs in a script.
- **An event-only message is silent** until a time-moving generator (`sine`, `sawtooth`,
  `stepmod`) changes one of its signals or a script sets one; `const` and `counter` never trigger
  it. A message with neither a cycle time, an event send type nor a signal that sends it
  (`GenSigSendType`) is never sent.
- **No GUI field sets a simulated signal.** Use a generator in the project or a script (the Script
  panel runs Lua).
- **A recording cannot answer**: a node simulated on the replayed wire answers in its place. Its
  counters and checksums are the recorded ones.

[What it cannot do yet](simulation.md#what-it-cannot-do-yet) lists the rest, diagnostics and DoIP
included.
