# DBC editor — design

> Status: P1 SHIPPED (2026-07-20): the candb serializer (net#50) and the
> editor panel (this PR). System viewer/wizards are roadmap (§ below),
> deliberately NOT editors.
>
> An **ARXML-backed** database (a `databases:` entry naming an `.arxml`, with or without a `#Cluster`
> fragment, an `.arxmodel.toml` model file, or an ExtractEditor `.e3proj` project; #272, #461) opens in the
> editor **read-only**: Save serialises DBC text to the selected path, and that path is the
> customer's system description. Export with `cmd/arxml2dbc` ([source checkout only](building.md#command-line-tools-source-checkout-only)) and edit the DBC it produces.

## The one idea

The editor's killer feature is live decode: **edit a signal next to the live
trace and watch real traffic re-decode instantly**. It opens as a floating
window (an editor wants room a dock tab beside small monitors cannot give);
drag it into the dock next to the Trace when you want the side-by-side loop,
or clean out of the app onto another monitor — both stick. CANdb++ and the
free alternatives all make DBC authoring a dead loop (edit → save → restart →
replay); blobly_net already has live decode against loaded `candb.Database`s
— the editor closes the loop by making those databases writable. Everything
else (forms, validation, the bit grid) is table stakes.

## The write half: canonical serialization (`candb.to_dbc`)

`candb` was parse-only; the editor needs the inverse. The serializer emits the
exact record subset the parser reads — `BU_`, `BO_`, `SG_` (incl. mux
markers, receivers), `BO_TX_BU_`, `CM_ SG_`, `VAL_`, `SIG_GROUP_`, the message attributes
`GenMsgCycleTime`, the send attributes (`GenMsgSendType`, `GenMsgCycleTimeFast`,
`GenMsgNrOfRepetition`, `GenMsgDelayTime`, `GenMsgStartDelayTime`), `VFrameFormat`, `CANFD_BRS` and the E2E
contract, and the signal attributes `GenSigStartValue` and `GenSigSendType` ([dbc_attributes.md](dbc_attributes.md))
with their `BA_DEF_`s, and the standard preamble — in **canonical order**: messages by id, signals by
start_bit then name, value-table keys ascending, nodes sorted. Two laws, both
tested (`dbc_write_test.v`):

- **round trip**: everything the parser models survives write→parse — ids
  (incl. the EFF high bit on extended ids), layout, order/sign, scaling,
  ranges, units, comments, value tables, multiplexing, senders, cycle times;
- **fixpoint**: `to_dbc(parse_dbc(to_dbc(db))) == to_dbc(db)` — an editor
  save/load cycle can never drift a file, and canonical order means a git
  diff shows real changes only (the file stays PR-reviewable — the same
  config-as-text discipline as everything else).

What the parser does not read is therefore not written, and the load says what that is: every
other record is counted by kind (`dbc_unread.v`) into one load note per file, `u.dbc: not read:
SIG_VALTYPE_ × 3, attribute "GenSigTimeoutTime" × 40` — left out are only the `VERSION`
label, the `NS_` list, `BS_`, an attribute's definition (`BA_DEF_`) and the comments (`CM_` on
the network, a node, a message or an env var, which change neither a decode nor the simulation;
a signal's is read). A Save says it drops them (`save_drops`), and a strict
load refuses a project whose databases have any.

Embedded double quotes in units/comments/labels are sanitized to single
quotes: the DBC record format cannot carry them and a writer must never emit
a file its own parser rejects.

## P1 — the editor panel (shipped)

A dockable blobly_net panel, the Shell-panel precedent:

- message list → signal table → edit forms (name, id/ext, dlc, sender, cycle;
  start/length/order/sign, factor/offset, min/max, unit, desc);
- the **bit-matrix grid** — 8×DLC cells, each signal's span colored, Intel and
  Motorola sawtooth rendered honestly — with **overlap detection** and
  out-of-frame errors inline (this visual is 80% of why people tolerate
  CANdb++);
- save = `to_dbc` to the loaded path; the trace panel re-decodes against the
  edited database immediately (same in-memory `dbs` — no reload step);
- unsaved-changes marker + revert; no autosave (the file is git-tracked).
- **one database per rebuild** (#445): the simulated ECUs and `verify:` are built from the
  same in-memory databases the trace decodes with, the editor's unsaved copy included, never
  from a second read of the file. They take an edit when the runtime view is next rebuilt — a
  Save or Revert of any database, a configuration change or a project load. Start
  still refuses while edits are unsaved, so a run never encodes with a schema that is not in
  the file.

The editor is READ-ONLY while a measurement runs: rx/sim/generator workers
read the databases lock-free, and saving rebuilds runtime caches — both are
only safe stopped. Editing a stopped capture still re-decodes it live (the
trace decodes signal values at draw time), so the live loop survives.

Value-table and multiplexing editing have since landed. Out of P1 scope and still absent:
J1939 attributes, creating files from scratch (open-and-edit first), and RENAME REFACTORING —
renaming a message/signal does not retarget project generators that reference
the old name (they fail loud with `message "…" is not in the channel databases`); a
rename-aware sweep over the sender model is its own rung.

## Roadmap: system VIEWER, not a system editor

`system.toml`/`ecu.toml` are the opposite file class from DBC: hand-written,
comment-rich, PR-reviewed — and their validation brain (ecucheck/sysmodel)
lives in blobly_emb. A round-tripping TOML editor would destroy comments and
duplicate schema knowledge, so:

- **viewer first — SHIPPED** (blobly/sysview + the System panel): reads
  system.toml + node ecu.tomls, derives consumers from the FB reads, and
  renders the communication matrix (P/C, with undeclared writers flagged W?),
  node identities, and per-bus id allocation (DBC frames via candb + NM alive
  ids + diag pairs) with collision highlights. Read-only; no schema
  ownership; degrades gracefully on unreadable node files. Trace-manifest
  rows and a drawn topology graph await the fill_rect binding.
  While a run is going, each node's **last heard** is beside it: how long ago
  the buses last carried something the model names that node for, and what —
  a DBC frame whose one transmitter it is, its NM alive frame or diagnostic
  response on a CAN row named after its bus, or a SOME/IP message from its
  endpoint address on a `someip` row (`sysview.Ear`). Frames this run sends
  never count, and a rest-bus node the run simulates says so instead. The node list
  notes a node quiet for more than two seconds, or never heard; a node nothing
  the project reads would name says that. It states a fact and judges no
  silence, as `last RX` on the Buses panel does. Under WSL, inbound UDP that
  no traffic from the PC opened is dropped by Windows, so a `someip` row there
  hears a board's cyclic events only once a Hyper-V firewall rule lets that
  port in;
- **wizards second**: "add a signal/frame" generators that emit
  correctly-shaped TOML blocks to append — mutations that never rewrite the
  file, so comments survive and diffs stay clean;
- full graphical TOML editing only if the wizards prove insufficient.
