# A rest bus from the databases and a recording — design

> Status: phases 0 to 3 are built. Of phase 4, a J1939 Request is answered and messages longer than a frame are carried by CAN TP, sent, answered and read from a recording, and the UDS requests the ECU under test sends are answered, and the coverage report lists what seems to answer the ECU under test; the rest is plan. [rest_bus.md](rest_bus.md) is what exists today.
> Each phase records here what it shipped when it lands.

## Why

An ECU on a bench needs the car around it. Today there are two ways to play that car, chosen per
bus ([rest_bus.md](rest_bus.md)): simulated nodes from the database, which a test can steer but
which send only what the database states; or a replayed recording, which is real but cannot be
steered, answers nothing, and carries the recorded counters and checksums.

On a real multi-bus project neither is enough, because of what its databases leave out:

- **Messages whose send type sits on their signals.** A message with no message-level send type
  and signals marked on-write, on-change or if-active is read today as never sent.
- **Messages the application sends on a timer of its own.** Periodic on the wire, no cycle time
  in the file. Only the wire knows the period.
- **Traffic with no period at all**: object lists in bursts, transport sessions, events.
- **Protection and NM declared in another spelling** than the one the reader takes: E2E on the
  CRC signal with file-level offsets, NM through the database's NM attributes. Unread, every such
  frame goes out unprotected and no node announces.
- **Start values are init values.** A running vehicle sends something else in most signals.

A recording of the vehicle holds all of it. The plan is to take it from there once, into files,
and let the simulation send it.

## The idea

![The databases, the ECU under test's name and an optional recording go into New rest bus, a dialog that is also one call from Python or the command line. It makes a bus per database with every sender but the ECU under test simulated, matches recorded buses to the databases by the ids they carry, extracts per message the cycle the database does not state, the steady values and the non-periodic occurrences, and prints a coverage report. It writes the project, and beside it per bus a profile of learned cycles and steady values and a track of the non-periodic messages. At run time Blobly Net is the only sender: a generator per message, timed by the database's cycle, a learned cycle or the track, sending start values, steady values, the track's payload or what a script sets, each frame stamped with a fresh E2E counter and CRC. No recording is played at run time.](rest-bus-plan.drawio.svg)

**There is one sender, the simulation engine, and the recording only builds its generators.**
The recording is read once, when the rest bus is created. What it teaches is written to files
beside the project, and at run time nothing plays it. So everything the database-driven rest bus
can do holds for every message: counters and checksums are stamped per frame, a test sets any
signal, and any message can be dropped or corrupted on purpose.

The database stays the source of truth for what it does state. The files add only what it does
not.

## Per message: when and what

![Four kinds of message. Cyclic as declared: the generator sends on the database's cycle, with steady values from the profile. Cyclic with more sends on a change: the cycle plus a change of a signal that declares it, with steady values and a value track where the changes matter. No cycle declared but periodic on the wire: a cycle learned from the recording, or for NM the database's NM attributes, with steady values. Sporadic or in bursts: the track gives both the occurrences and the payloads. Whatever the source, the engine stamps each frame's E2E counter and CRC fresh, and a fault or a value a script sets is applied before the checksum.](rest-bus-sources.drawio.svg)

The extract holds each message of the other nodes against its database entry and files it as one
of these four, by how regular its intervals are and whether they match a declared cycle. The
class decides where the generator's timing and values come from. A message the recording never
shows keeps what the database says about it.

## New rest bus…

A dialog, in the Configuration panel beside **Import ARXML...**:

1. add the databases, one bus each, and give each an interface;
2. pick the ECU under test from the nodes the databases name;
3. optionally add a recording. Its buses are matched to the databases by the ids they carry, and
   the match is shown for correction;
4. read the coverage report, then **Create**.

It writes a complete project and the files beside it, and opens it. Underneath is one GUI-free
function in `blobly/`, so Python and `cmd/restbus`
([source checkout only](building.md#command-line-tools-source-checkout-only)) create the same
rest bus from the same inputs.

## The files

```yaml
project:
  name: Rest bus
  under_test: [SUT_ECU]            # every other sender of every row's database is simulated

buses:
  - name: CAN1
    adapter: socketcan
    address: can0
    databases: [db/CAN1.dbc]
    learned: restbus/CAN1.yaml     # optional: what the recording taught
```

The profile, one per bus, by message and signal **name**, so it follows a signal the database
moves:

```yaml
source: { recording: drive.mf4, bus: CAN1 }
track: { file: CAN1.log, span_s: 312.4 }      # phase 3: the frames, and how long the recording ran
messages:
  - { message: WheelSpeeds, values: { WheelFL: 61.5, WheelFR: 61.4 } }   # declared cyclic
  - { message: LaneHeader,  cycle_ms: 70, values: { LaneCount: 2 } }     # no cycle in the database
  - { message: Object00,    track: true, layout: "9f2c…" }               # non-periodic, phase 3
```

The track is a candump `.log`, the format the recorder already writes: only the frames of the
tracked messages. The engine sends them at their recorded offsets on its own clock, looped, each
through the node's normal send path.

A profile says how the database read each tracked message when it was extracted (`layout:`).
Start says when the database reads one otherwise since: a track's payloads are raw bytes and need
extracting again. Learned cycles and values apply by name whatever moved, so a change there is
not said, and neither is one that changes no reading of a tracked payload.

## Phases

![Five phases in order. 0, the yardstick: a coverage report of what the rest bus sends right, with the wrong timing, or never, held against a recording. 1, the database read fully: E2E as the file spells it, signal send types, NM from its attributes, under_test in one line. 2, the profile: learned cycles and steady values by name in a file beside the project. 3, the track: non-periodic messages sent by the engine and re-stamped, J1939 transfers re-sent as messages. 4, answers: request and answer pairs found in the recording and proposed as rules, UDS for the ECU's own requests. The New rest bus dialog grows with them.](rest-bus-phases.drawio.svg)

0. **The yardstick.** A coverage report from the databases, a recording and the ECU under test:
   per bus, which of the other nodes' messages the rest bus would send with the right timing, the
   wrong timing, or never, and which E2E declarations hold when the CRC is recomputed over the
   recorded frames. Every later phase is judged by this report moving.
   *Built:* `restbus --coverage` ([rest_bus_details.md](rest_bus_details.md#how-much-of-the-rest-bus-the-databases-give)),
   over `blobly/restbus`.
1. **The database, read fully.** No recording needed.
   - E2E declared on the CRC signal (`E2EProfile`, `E2EDataId`, `E2EDataLength`, the file's
     Profile 1 and 5 offsets), onto the per-window protection that exists. *Built:* the reader
     finds the counter and CRC signals at the file's places
     ([dbc_attributes.md](dbc_attributes.md#a-groups-declaration-that-names-no-signals)), so the
     simulated nodes stamp such a database's windows with nothing in the project.
   - Signal send types (`GenSigSendType` and its cycle attributes): a message with no
     message-level type is sent as its signals say, and only a signal that declares it triggers a
     send. *Built:* `GenSigSendType` is read
     ([dbc_attributes.md](dbc_attributes.md#read-not-ours)): a message is sent when a signal
     that says on write or on change changes, repeated where the signal says so. If active and
     the signal cycle attributes are not acted on.
   - NM from the database's NM attributes, as one more source of a wire's NM configuration, so
     the simulated nodes announce with nothing in the project. *Built:* a DBC's `NmAsrMessage`,
     `NmAsrNodeIdentifier`, `NmAsrCanMsgCycleTime` and `NmAsrTimeoutTime`
     ([nm.md](nm.md#where-the-nm-configuration-comes-from)); the coverage report holds an NM
     message to the cycle its sender announces on.
   - `under_test:`, and the dialog's first form: databases and the ECU in, a project out.
     *Built:* `under_test:`
     ([rest_bus_details.md](rest_bus_details.md#or-name-the-ecu-under-test-once)): named once under `project:`,
     and every CAN bus with a database simulates each node its database gives a message to
     send but those, derived when the databases are loaded, so nothing is written per bus.
     A node is left out, not a message: one the ECU under test shares with another
     transmitter is still sent by that one, and said.
     *Built:* the function under the dialog's first form
     ([rest_bus_details.md](rest_bus_details.md#or-have-the-project-written)): databases and the ECU in, a
     project out, each bus at the rates its database states (a DBC's `Baudrate`,
     `BaudrateCANFD` and `BusType`, an ARXML cluster's own). The Configuration panel's
     **New rest bus...**, `restbus --create` and Python's `blobly.restbus.create` all call it.
2. **The profile.** The extract, learned cycles and steady values, the `learned:` key, and the
   recording in the dialog. A protected window whose recorded bytes never change — its counter
   still, its CRC with it — is one its sender does not populate in this vehicle: the profile says
   so, and the window is sent as recorded, not stamped.
   *Built:* the `learned:` key and its file
   ([rest_bus_details.md](rest_bus_details.md#what-a-recording-taught-learned)): per message by name a cycle and
   the values its signals start from, put onto the database a bus builds its frames from, so the
   simulated nodes send by it.
   *Built:* the extract ([rest_bus_details.md](rest_bus_details.md#written-from-a-recording)): creating a rest bus
   with a recording reads each bus from the recorded bus its databases define and writes its
   file — a cycle the database does not state or states otherwise, and each signal's usual value
   where that is not its start value. `restbus --create --source` and Python's
   `blobly.restbus.create(recording=)`, and the dialog's **Recording...**, whose **Create...**
   asks where the project goes, reads the recording off the GUI thread and opens what it wrote.
   *Built:* the unpopulated window ([rest_bus_details.md](rest_bus_details.md#written-from-a-recording)): the
   coverage report counts apart a window whose counter and checksum never change, the checksum
   not the declared one; the extract names it in the file (`unpopulated:`) with the values its
   counter and checksum held; and a bus with the file sends the window as recorded: nothing
   stamps it.
3. **The track.** Non-periodic messages through the engine. A J1939 transport session in the
   recording is rejoined and sent as its message, by the sender that exists.
   *Built:* the engine's half ([rest_bus_details.md](rest_bus_details.md#a-track)): a learned file's `track:`
   and a message's `track: true`, read with the project; the simulated node sends such a
   message at the track's occurrences, the span over again, each through its own send path.
   And the extract's ([rest_bus_details.md](rest_bus_details.md#written-from-a-recording)): a rest bus created
   with a recording gets, per bus, the frames of the messages that came on no cycle as its
   track. And the transport session: a whole transfer of another node's message is an
   occurrence of the message, which learns its cycle and values from them like any other; one
   that is sent on no cycle is in the track as a transfer of the database's message to the
   address it went to, rejoined when the row is brought up and sent by the node's own BAM or
   connection, at its recorded length. A message the database gives no cycle stays the track's
   where its transfers are not what the database's message goes out as (another length,
   another address); with a cycle in the database it is sent as the database says, and said.
   And the changed database ([rest_bus_details.md](rest_bus_details.md#what-a-recording-taught-learned)): the
   file keeps each tracked message's layout, and Start names those the database reads otherwise.
4. **Answers.** What the ECU under test sends and expects an answer to: pairs found in the
   recording (a message of another node that follows a change in one of ours at a steady delay, a
   status signal that follows a request signal) are proposed as rules for a person to confirm;
   UDS requests the ECU sends as a client are answered by the per-node servers. Its shape is
   decided after phases 0–3 show what is still missing. One answer is built: a J1939 Request is
   answered by the simulated node that sends the group asked for
   ([j1939.md](j1939.md#a-request-for-a-parameter-group)).
   *Measured:* a rest bus created from a recording was run and recorded, and held against the
   recording message by message. What was missing first was not a rule to find: the messages
   longer than a frame, which a classic bus carries by CAN TP. The simulated nodes sent none of
   theirs, and answered none of the ECU under test's, each of which ends at its First Frame
   with no Flow Control.
   *Built:* that answer ([rest_bus_details.md](rest_bus_details.md#messages-longer-than-a-frame-can-tp)): a
   DBC's `CanTpFcFrameId` is read, a simulated node sends such a message as a First Frame and
   the Consecutive Frames its receiver's Flow Control clears, and the node the database gives a
   Flow Control frame answers the First Frames of its message, the ECU under test's included.
   *Built:* a recording read the same way: the coverage report, the extract and the track
   take a carried message once per transfer, whole, and leave the Flow Control frames out.
   Run against the recording again, the simulated nodes send their long messages at the
   recorded rate, and every First Frame of the ECU under test is answered.
   *Built:* the search for pairs, as a block of the coverage report
   ([rest_bus_details.md](rest_bus_details.md#what-answers-the-ecu-under-test)). It proposes only: writing a
   confirmed pair as a rule is by hand.
   *Built:* the UDS requests the ECU under test sends
   ([rest_bus_details.md](rest_bus_details.md#requests-the-ecu-under-test-sends)): creating a rest bus gives
   each node it asks a server on the ids the DBC's `DiagRequest` / `DiagResponse` or the
   recording pair, with the identifiers, trouble codes and routines the recording shows, and
   says which recorded requests that server answers otherwise.

## What stays out

- **A bus with no database** stays a plain replay row, as today.
- **Container PDUs and SecOC**: not read, said at load.
- **Closed-loop behaviour beyond a rule** belongs in a script.
