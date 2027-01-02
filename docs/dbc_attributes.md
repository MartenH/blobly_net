# DBC attributes blobly reads and writes

A DBC is the one file the whole bench shares: blobly_net reads it to decode, simulate and
check traffic, and blobly_emb's generator (loom2v) reads it to build the ECU. Where the DBC's
own grammar has no place for something both sides must agree on, we add a **message
attribute** (`BA_ … BO_ <id> …`), or a signal attribute where it protects a signal group. This page is the definition of every attribute we add, for
both repositories. Change it here first, and change both readers together.

Attributes we did not invent but do read are listed at the end, so the line between "ours" and
"the industry's" stays visible.

## Ours: the E2E contract

Declares how a message is protected with **AUTOSAR E2E Profile 1**: CRC-8 (polynomial 0x1D,
start 0x00, no final XOR) over the Data ID (low byte, then high) and every payload byte except
the CRC's, with a 4-bit alive counter counting 0..14. With no further configuration, a message
carrying these attributes is:
- stamped by blobly_net's simulated sender of it;
- stamped by blobly_emb's generated bridge when the ECU sends it, and checked when it receives it.

blobly_net checks a received frame in the GUI's trace only for messages a `verify:` entry names. A
script (Python or Lua) judges every frame it reads by the declaration (unless a `verify:` entry for
the message says otherwise), `E2ETimeout` included, and stamps the declaration on a message it
sends by name ([scripting_python.md](scripting_python.md#e2e-on-what-a-script-reads-and-sends)).

```
BA_DEF_ BO_ "E2ECounterSignal" STRING;
BA_DEF_ BO_ "E2ECrcSignal" STRING;
BA_DEF_ BO_ "E2EProfile" STRING;
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_DEF_ BO_ "E2ETimeout" INT 0 65535;
BA_DEF_DEF_ "E2ECounterSignal" "";
BA_DEF_DEF_ "E2ECrcSignal" "";
BA_DEF_DEF_ "E2EProfile" "";
BA_DEF_DEF_ "E2EDataId" 0;
BA_DEF_DEF_ "E2ETimeout" 0;
BA_ "E2ECounterSignal" BO_ 769 "BrakeCounter";
BA_ "E2ECrcSignal" BO_ 769 "BrakeCrc";
BA_ "E2EProfile" BO_ 769 "P01";
BA_ "E2EDataId" BO_ 769 68;
BA_ "E2ETimeout" BO_ 769 300;
```

| attribute | type | meaning |
|---|---|---|
| `E2ECounterSignal` | STRING | the signal holding the alive counter: for Profile 1, 4 bits — AUTOSAR lets it sit in either nibble, and blobly_net stamps it wherever its signal is, outside the CRC's byte; blobly_emb requires the low nibble of a byte other than the CRC's. For Profile 5, a whole byte, the one after the CRC's two |
| `E2ECrcSignal` | STRING | the signal holding the CRC: for Profile 1, 8 bits, exactly one byte; for Profile 5, 16 bits little-endian (Intel) on a byte boundary, so its low byte comes first |
| `E2EProfile` | STRING | the profile. `"P01"` is AUTOSAR E2E Profile 1. `"PROFILE_01"` (AUTOSAR's name) and `"autosar_p01"` (blobly_net's internal name, written by builds before the `P01` spelling) read the same. `"P05"` is AUTOSAR E2E Profile 5 (CRC-16/CCITT-FALSE, an 8-bit counter 0..255), `"PROFILE_05"` and `"autosar_p05"` read the same. Both sides implement P01 and P05 on CAN frames. blobly_net's simulation also knows the checksum primitives `crc8_j1850`, `crc8_autosar`, `sum8` and `xor8`, which no AUTOSAR receiver accepts and blobly_emb refuses |
| `E2EDataId` | INT | the 16-bit Data ID that goes into the CRC. 0 is a valid Data ID, so a message without this attribute has none, and Profiles 1 and 5 refuse it |
| `E2ETimeout` | INT, ms | the receiver's E2E sender-loss timeout: no *valid* frame within this time and the receiver reports `timeout` (blobly_emb REQ-E2E-002). A sender ignores it. 0 means no timeout. On its own it declares no protection |

### Several windows in one frame: signal groups

AUTOSAR protects a *signal group*, not a frame, so one frame can carry several groups, each a
window of bytes with its own CRC, counter and Data ID. A DBC converted from an AUTOSAR system
description says so with `SIG_GROUP_` records and the same five attributes at **`SG_` scope**,
stated on the group's CRC signal (its counter signal where it has no CRC):

```
BA_DEF_ SG_ "E2ECounterSignal" STRING;
BA_DEF_ SG_ "E2ECrcSignal" STRING;
BA_DEF_ SG_ "E2EProfile" STRING;
BA_DEF_ SG_ "E2EDataId" INT 0 65535;
BA_ "E2ECrcSignal" SG_ 291 Speed_CRC "Speed_CRC";
BA_ "E2ECounterSignal" SG_ 291 Speed_CRC "Speed_Counter";
BA_ "E2EProfile" SG_ 291 Speed_CRC "P01";
BA_ "E2EDataId" SG_ 291 Speed_CRC 68;
BA_ "E2ECrcSignal" SG_ 291 Torque_CRC "Torque_CRC";
BA_ "E2ECounterSignal" SG_ 291 Torque_CRC "Torque_Counter";
BA_ "E2EProfile" SG_ 291 Torque_CRC "P01";
BA_ "E2EDataId" SG_ 291 Torque_CRC 69;
SIG_GROUP_ 291 SpeedGroup 1 : Speed_CRC Speed_Counter Speed;
SIG_GROUP_ 291 TorqueGroup 1 : Torque_CRC Torque_Counter Torque;
```

- The **window** is the bytes the members of the `SIG_GROUP_` holding that signal span, from the
  first byte any of them touches to the last. The profile is computed over the window alone, as
  if it were the frame: Profile 1's CRC covers the window's bytes but the CRC's, Profile 5's
  header is at the window's first byte offset by the CRC's place in it. The CRC and counter must
  lie inside it. Profiles 1 and 5 and the primitives all work per window.
- A frame's windows must not overlap; a declaration whose window overlaps one before it is not
  applied, and the simulation says so. "Before" is the order a Save writes, not the file's: the
  `BO_`-scope declaration first, then by the signal each sits on, so a Save cannot change which
  one applies. A `BO_`-scope declaration is the whole payload, so it cannot sit beside a group's.
- A signal held by no `SIG_GROUP_`, or by several, has no window: the declaration is not applied,
  and the load notes say so. A file-wide default fills in a group's declaration as it does a
  message's.
- blobly_net writes the attributes back where it read them, `SG_`-scope ones with a `BA_DEF_ SG_`
  definition, and every `SIG_GROUP_` record. A file using both scopes gets a definition for each.
- An `E2E*` attribute at any other scope (`BU_`, `EV_`, a relation, the whole network) or naming a
  message the file does not define is not read, and the load notes say so; a Save drops it. The
  four network attributes [below](#a-groups-declaration-that-names-no-signals) are the exception.
  An attribute named `E2E…` that is none of this page's (a converter's receiver tolerances,
  `E2EP01MaxDeltaCounter` and the like) is counted with the records the reader does not take.
- blobly_emb reads the `BO_` scope only.

### A group's declaration that names no signals

A DBC converted from an AUTOSAR system description often names neither signal. It states the
profile, the Data ID and the data length on the group's CRC signal, and says once for the whole
file where a profile's fields sit, in network attributes ([`dbc/e2e_places.dbc`](../dbc/e2e_places.dbc)
is a small one):

```
BA_DEF_ SG_ "E2EProfile" STRING ;
BA_DEF_ SG_ "E2EDataId" INT 0 65535;
BA_DEF_ SG_ "E2EDataLength" INT 0 65535;
BA_DEF_ "E2EP01CrcOffset" INT 0 65535;
BA_DEF_ "E2EP01CounterOffset" INT 0 65535;
BA_DEF_ "E2EP01DataIdMode" ENUM "all16Bit","alternating8Bit","lower12Bit","lower8Bit";
BA_DEF_ "E2EP05Offset" INT 0 65535;
BA_DEF_DEF_ "E2EP01CrcOffset" 0;
BA_DEF_DEF_ "E2EP01CounterOffset" 8;
BA_DEF_DEF_ "E2EP01DataIdMode" "all16Bit";
BA_DEF_DEF_ "E2EP05Offset" 0;
BA_ "E2EProfile" SG_ 291 Speed_CRC "P01";
BA_ "E2EDataId" SG_ 291 Speed_CRC 68;
BA_ "E2EDataLength" SG_ 291 Speed_CRC 32;
SIG_GROUP_ 291 SpeedGroup 1 : Speed_CRC Speed_Counter Speed;
```

blobly_net reads an `SG_`-scope declaration of Profile 1 or 5 that names neither signal by
finding them, in a file that states where the profile's fields sit — `E2EP05Offset` for Profile
5; `E2EP01CrcOffset`, `E2EP01CounterOffset` and `E2EP01DataIdMode` for Profile 1 — each as the
file's default (`BA_DEF_DEF_`) or the network's own value (`BA_ "E2EP05Offset" 8;`), which wins.
Nothing is guessed: in a file that leaves one out, the declaration stays one that names no
signals.

- The window is the signal group's, as above, and the offsets are bits from its first byte.
- **The CRC is the signal the attributes sit on.** It must be the signal at the profile's place:
  8 bits at `E2EP01CrcOffset` for Profile 1, 16 bits at `E2EP05Offset` for Profile 5.
- **The counter is the signal of the same group at the profile's place**: 4 bits at
  `E2EP01CounterOffset` for Profile 1, the 8 bits after the CRC's 16 for Profile 5.
- `E2EDataLength`, in bits, must be the window's length where it is stated, on the signal or as
  the file's default (0 states nothing). It is read at `SG_` scope only.
- `E2EP01DataIdMode` must be `all16Bit`, the one mode these declarations are computed in: the
  choice itself, or an index into the file's own `ENUM`.

A declaration whose signals are not found so — a data length that is not the group's, a signal
that is not at the CRC's place, no signal of the group at the counter's, another Data ID mode,
an offset that is not a number — is not applied, and the load notes say why. Once found, the
declaration is the same as one that names its signals: a Save writes `E2ECrcSignal` and
`E2ECounterSignal` on it, and says that it leaves out the offsets and the data length, which the
saved file no longer needs. A declaration that was not placed is dropped by a Save, which says
so: written back without the attributes it was held to, a reload would place it by other rules.
The signals are found once, when the file is read; an edit in the DBC editor does not place a
declaration again. A network value (`BA_ "E2EP05Offset" 8;`) in a file with no declaration to
hold to it is a load note, since a Save drops it.

The place attributes say nothing about a declaration that names its signals: its Data ID goes
into the CRC low byte then high, as [above](#ours-the-e2e-contract), whatever `E2EP01DataIdMode`
the file states.

Rules both readers follow:

- **Positions come from the signals**, never from numbers in the attributes, so the layout is
  stated once, in the `SG_` lines. (The offsets above only say WHICH signals; a file that names
  them needs none.) For Profile 1 the CRC must be one whole byte and the counter 4
  bits; for Profile 5 the CRC two bytes (low first) and the counter the byte after them. Neither
  may be a multiplexed signal: it would be stamped into every frame, over another mux branch's
  bits.
- **A file-wide default (`BA_DEF_DEF_`) fills in only messages that declare protection of their
  own.** A message that states none is not protected by a default. `E2EDataId` never comes from
  a default, because a Data ID every frame shares identifies none. An `E2ETimeout` default of 0
  states nothing, and a message's own `E2ETimeout`, 0 included, is never overridden by a default.
- **A value that is not what the attribute holds is refused by name when read.** It is never read
  as absent: a missing Data ID and Data ID 0 give different checksums. An empty value is malformed
  too. blobly_net's editor does **not** write a malformed value back on Save, because under an
  `INT` definition it would make the file unreadable to every other tool; so a Save drops it, and
  says so. A malformed `E2EDataId` takes the message's whole E2E declaration with it, because a
  declaration written back without its Data ID is a different one: for a profile that needs no
  Data ID it would be applied after the reload where it had been refused. A malformed
  `E2ETimeout` is dropped on its own, and the message then has no timeout. Fix the value rather
  than saving over it.
- **The local configuration may override, but only on purpose.**
  - In blobly_net, a node's `protect:` entry for the message takes precedence, and the
    difference is reported (for example, a wrong Data ID to test a receiver's rejection path).
  - In blobly_emb, `[[frame]].e2e` fields that contradict the DBC are refused unless the table
    says `deviates_from_dbc = true`; a field it leaves out is the DBC's.
- **Writers emit `"P01"` and `"P05"`.** blobly_net's DBC editor writes the attributes from the
  model; it never writes `autosar_p01` or `autosar_p05`. `cmd/arxml2dbc` ([source checkout only](building.md#command-line-tools-source-checkout-only)) writes `"P01"` and
  `"P05"` too, and no other: its DBC is what blobly_emb builds from, and blobly_emb refuses any
  other profile.
- **From ARXML**, `cmd/arxml2dbc` exports the contract when the frame's E2E protection is
  PROFILE_01 with DATA-ID-MODE ALL-16-BIT, and its CRC and counter are signals at the declared
  offsets, and a PROFILE_05 protection likewise when its 16-bit CRC signal sits at its `OFFSET`
  and its 8-bit counter signal 16 bits on. The `[[frame]]` fragment carries the same contract:
  `e2e = { data_id, crc_pos, counter_pos }` for Profile 1, and `e2e = { profile = "P05",
  data_id, crc_pos, counter_pos }` for Profile 5, `crc_pos` the CRC's low byte and
  `counter_pos` two bytes on. Other Data ID modes (LOWER-8-BIT, ALTERNATING-8-BIT) cannot be stated with these
  attributes, so they are left out, and the export's notes say so. `E2ETimeout` is not taken
  from an ARXML file: the reader does not take a timeout from the E2E configuration, so the
  export leaves it for the DBC's author to add.

## Ours: provenance of an exported DBC

`cmd/arxml2dbc` writes one file-level comment saying where the DBC came from, so a generated
file is never mistaken for a hand-written one:

```
CM_ "arxml2dbc: source=<file> sha256=<hex> reader=<version> cluster=<name> schema=<AUTOSAR schema> inputs=<hex> dropped=<n> unresolved=<n> notes=<n>";
```

A system description read from several files (`arxml2dbc a.arxml b.arxml`, or a directory)
names each in `source`, comma-separated in the order read, and each one's hash in `sha256`, in
the same order, and in `schema` each distinct schema they declare; one file is written as it
always was.

`inputs` is a SHA-256 over everything the read depends on: the ARXML files and the model
file, its lists, the rules, policy, configuration and schema files it is merged by. A merge
rule or a schema changed changes it where `sha256` stays the same.

Nonzero `dropped`, `unresolved` or `notes` means the ARXML was read only partly, or that the
DBC cannot state all of it (`notes` counts a frame's fill of the bits no signal covers, its
UNUSED-BIT-PATTERN, too); re-run the export to see what was left out. Nothing reads this comment back.

## Read, not ours

| attribute | from | used for |
|---|---|---|
| `GenMsgCycleTime` (INT, ms) | Vector | a message's cycle time: the simulated senders' period, and blobly_emb's TX cadence. Its `BA_DEF_DEF_` gives the cycle of a message that states none |
| `GenMsgSendType` (ENUM) | Vector | when a message is sent: its index read against the file's own `BA_DEF_` (the choices differ between databases), or the quoted choice, as `VFrameFormat` is. A choice is read as cyclic (`cyclic`, `cyclicIfActive`, …), event (`spontaneous`, `OnChange`, `OnWrite`, …), mixed (cyclic and event, `cyclicAndSpontaneous`, `Mixed`, `POE`, …) or none (`NoMsgSendType`). A simulated node sends a message on its cycle unless it is event-only or none, and an event or mixed one when a generator or a value a script sets changes one of its signals. Written back with Vector's enum, a choice the database uses that is not in it appended |
| `GenMsgCycleTimeFast`, `GenMsgNrOfRepetition`, `GenMsgDelayTime`, `GenMsgStartDelayTime` (INT, ms or a count) | Vector | an event send's repetitions (after the first, a fast cycle apart), the least time between two sends of an event or mixed message (cyclic ones included), and the time from a simulated node's start to its first send. `arxml2dbc` writes these and `GenMsgSendType` from an ARXML PDU's transmission timing: its mode (`cyclic`; event `spontaneous`, `spontaneousWithRepetition` where it states repetitions, else `spontaneousWithDelay` where it states a minimum delay; mixed `cyclicAndSpontaneous`, `cyclicAndSpontaneousWithDelay` where it states a minimum delay), `NUMBER-OF-REPETITIONS`, `REPETITION-PERIOD` and `MINIMUM-DELAY`. Vector's enum has no choice for a delay beside repetitions or for repetitions on a mixed PDU: those are carried by `GenMsgDelayTime` / `GenMsgNrOfRepetition` alone |
| `GenSigStartValue` (INT, raw; a `BA_DEF_ SG_` attribute) | Vector | the raw value a node sends before anything sets the signal — a negative one two's complement for a signed signal. A simulated node and a `senders:` generator send it for a signal they do not set; a script's `encode` / `send_message` start at raw 0. The file-wide `BA_DEF_DEF_` is the start value of every signal that states none (0 included); a Save writes a default of 0 and a record per signal starting elsewhere |
| `GenSigSendType` (ENUM; a `BA_DEF_ SG_` attribute) | Vector | which signal sends its message: its index read against the file's own `BA_DEF_`, or the quoted choice, as `GenMsgSendType` is. A choice is read as cyclic (`Cyclic`), on write (`OnWrite`), on change (`OnChange`), if active (`IfActive`) or none (`NoSigSendType`), and `…WithRepetition` as repeated. A message one of whose signals is on write or on change is sent when the raw value of such a signal changes, whatever the message's own send type — a cyclic message besides its cycle, one with no send type of its own by this alone — and a change of its other signals sends nothing; the send is repeated `GenMsgNrOfRepetition` times only for a `…WithRepetition` signal. On write is read as on change: writing the value a signal already has sends nothing. If active is read and not acted on. Where no signal of an event or mixed message says so, a change of any of its signals sends it, a `Cyclic` or `NoSigSendType` one included: the message's type speaks there. A cycle is the message's own: a message whose send type is `NoMsgSendType` is not sent on a cycle, whatever its signals say. The file-wide `BA_DEF_DEF_` is the send type of every signal that states none. A value that is not one of the file's choices is said and not read. Written back with Vector's enum (default `Cyclic`) and a record per signal that states another choice; once the definition is written its default states every signal with no value, so a signal stating nothing beside stated ones reads back as cyclic, which sends the same. `GenSigCycleTime`, `GenSigCycleTimeActive` and `GenSigInactiveValue` are not read |
| `Baudrate`, `BaudrateCANFD` (INT, bit/s; network), `BusType` (STRING; network) | Vector | what the bus runs at: its arbitration rate, its CAN-FD data rate, and whether it is `CAN` or `CAN FD` (the file's own `BA_`, else `BA_DEF_DEF_`). Read into the database and used where a project is written from databases ([rest_bus_details.md](rest_bus_details.md#or-have-the-project-written)): the row's bitrate, CAN-FD setting and data rate. A project's own row is not changed by them. A rate that is not a number is a load note and not read. Written back on Save where the database states them |
| `VFrameFormat` (ENUM) | Vector | The message's frame format, read against the file's own enum (an index, or the quoted choice), per message or from `BA_DEF_DEF_`: `StandardCAN` / `ExtendedCAN` / `J1939PG` classic (`J1939PG` also marks a J1939 message, whose PGN blobly_net reads), `StandardCAN_FD` / `ExtendedCAN_FD` CAN-FD. blobly_net sends a message built by name — a simulated node, a generator, a script's send by name — in the format stated; written back on Save, and by `arxml2dbc`'s export. Read however the record's whitespace is spelled (CANdb++ writes `BA_DEF_DEF_  "VFrameFormat"` with two spaces) |
| `E2EDataLength` (INT, bits; `SG_`), `E2EP01CrcOffset`, `E2EP01CounterOffset`, `E2EP05Offset` (INT, bits; network), `E2EP01DataIdMode` (ENUM or STRING; network) | AUTOSAR-converted databases | where the CRC and counter of a group's E2E declaration sit, for one that names neither signal ([above](#a-groups-declaration-that-names-no-signals)). Not written back on Save |
| `NmAsrMessage` (ENUM `"No","Yes"`; `BO_`), `NmAsrNodeIdentifier` (HEX or INT, 0..255; `BU_`), `NmAsrCanMsgCycleTime`, `NmAsrTimeoutTime` (INT, ms; network) | Vector (AUTOSAR NM) | the bus's NM cluster ([nm.md](nm.md#where-the-nm-configuration-comes-from)): a message whose `NmAsrMessage` says yes (its own value, else the file's default; the choice or its index in the file's own enum) is an NM frame and carries its sender's NM PDU, a node's `NmAsrNodeIdentifier` is the NID it announces with (its own value only, never the file's default, which every node would share), and the network's cycle and timeout (its own `BA_`, else `BA_DEF_DEF_`) are what the simulated nodes announce on and how long a node counts as asking. A value that is not one is a load note and not read. Written back on Save where the database states them |
| `CanTpFcFrameId` (HEX; `BO_`), `CanTpBs`, `CanTpSTmin` (INT, 0..255; `BO_`) | AUTOSAR-converted databases | a message that crosses a classic bus by CAN TP (ISO 15765-2), since it is longer than a frame: `CanTpFcFrameId` on a message is the CAN id its receiver's Flow Control comes on, written as a `BO_` id is (bit 31 set for a 29-bit id). A value that is no CAN id — the usual default, `2147483647` — states none. The message of that id is the Flow Control's frame, and `CanTpBs` / `CanTpSTmin` on it (its own value, else its own file's default) are the block size and STmin byte that Flow Control states. A simulated node sends such a message as a Single Frame, or a First Frame and the Consecutive Frames the Flow Control clears, and the node that sends a Flow Control frame answers its message's First Frames with it ([rest_bus_details.md](rest_bus_details.md#messages-longer-than-a-frame-can-tp)). Two messages that name each other's id are each carried, and each id carries the other's Flow Control. A message and its Flow Control frame may be in two files of one bus: they are linked where the files are merged. Two messages naming one Flow Control id, a message naming itself, a value that is not a number, and a file-wide default that is a CAN id (one Flow Control frame for every message is not read) are load notes. Written back on Save: an id where a message states one, the block size and STmin with the file's defaults kept as defaults |
| `DiagRequest`, `DiagResponse`, `DiagState` (ENUM `"No","Yes"`; `BO_`), `DiagConnection` (INT; `BO_`) | Vector | which messages carry diagnostics (UDS over ISO-TP): a request to one ECU, that ECU's response, a request to every ECU (functional), each a message's own value or the file's default, an index or the quoted choice; and the number a request and its response share. `DiagConnection` counts only where a message has a value of its own, since a default is shared by every message. [Creating a rest bus](rest_bus_details.md#requests-the-ecu-under-test-sends) gives the nodes the ECU under test asks a diagnostic server by them. A response is sent when asked for and never on a cycle, whatever `GenMsgCycleTime` it gets from the file's default. A message said to be two of the three, and a value that is not one, are load notes. Written back on Save where a message states them |
| `CANFD_BRS` (ENUM `"0","1"`) | Vector | Whether a CAN-FD message switches its bit rate; unstated, `"1"` (the default of Vector's CAN-FD templates). Written back on Save for every CAN-FD message |
