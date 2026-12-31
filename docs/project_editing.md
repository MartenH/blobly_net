# Project editing — build a `.blobnet` from a blank project in the GUI

Status: **IMPLEMENTED** 2026-07-05 (schema v2 + File lifecycle + file browser + Configuration
editor + per-bus Trace, all 7 steps). Target: the Dear ImGui app `cmd/blobly_net`.

## Two tabs: Buses and File

The **Configuration** window (activity bar ▸ **Cfg**, or View ▸ Configuration, or
Buses ▸ Configure…) has two views of the same project:

- **Buses** — the structured editor: add, remove, enable, adapter, address, bitrate, DBCs,
  DoIP addresses, replay source. What the rest of this document describes.
- **File** — the `.blobnet` itself, edited as text.

The File tab exists because the structured editor covers **buses only**, while most of what a
project says has no form at all: simulated ECUs and their signal generators, response rules,
`protect:`, per-ECU `uds:` and channel-level `verify:`. (Interactive senders do have one — the
Generators panel adds, edits, removes and saves them.) Without it those are reachable only by
leaving the application.

It edits the **text**, and saves the text — `to_yaml()` does not preserve comments, and a
`.blobnet` is where a bench setup explains itself to the next person. Round-tripping through the
model would silently strip every comment in the file.

**What the check does and does not tell you.** The status line reads *"YAML well-formed · N
channel(s) — syntax only, not a config check"*, and that wording is deliberate: `project.parse`
rejects malformed YAML (unterminated flow collections, tab indentation) and little else. A file
with no `project:` key, a channel with no name or a non-numeric bitrate all parse happily —
defaulted. The channel count is shown because it is the number that reveals an edit which quietly
emptied something.

**A key given twice, or anything after the first document, is refused with its line.** A
mapping that names one key twice, a second YAML document (a `---` after the first, a trailing one
included) or content after a `...` stops a project from loading — `yaml: duplicate mapping key
'bitrate' on line 6` — and leaves a `learned:` file unapplied, with that reason in the load notes.
An older build took the last value, merged the documents or read past the `...` without a word.

**An unknown key is said, not refused.** Every section of a `.blobnet` has one list of the keys it
may carry (`blobly/project/keys.v`: the top level, `project:`, a CAN, DoIP or SOME/IP row and its
`timing:`, `replay:`, `nm:`, `diagnostics:`, `verify:`, `simulation:` nodes with their `signals:`,
`uds:` (`dids:`, `dtcs:`, `io:`, `memory:`), `protect:`, `nm:` and `responses:`, and `senders:` with
their `signals:`). A key no list names is dropped and its default applies — a misspelt `protec:`
leaves the node unprotected — so the load says each one, with where it sits:
`unknown key `cycle_msec` in channel "CAN1" / generator "G" (known: name, key, ...)`. Opening the
project or applying the File tab puts these in the Log; the headless runner and `bb_load` on
stderr; Python as `net.notes`. A LIN row is stricter: an unknown key there refuses the file.
A word a key does not take is said the same way: a row's `mode:` and `protocol:` (`type:` in an
older file) and a generator's `trigger:` read any other word as their default, so a
`trigger: cylic` never sends by itself (`unknown value `cylic` of `trigger` in channel "CAN1" /
generator "G" (known: manual, key, cyclic)`). `mode: listen_only` is said too, and the row does
listen only; the key for that is `listen_only: true`. A strict load (`cmd/script --strict` ([source checkout only](building.md#command-line-tools-source-checkout-only)), `blobly.Project(path, strict=True)`, `BB_LOAD_STRICT`) refuses
every unknown key and word, and every record of the project's DBCs the reader does not take
(`u.dbc: not read: SIG_VALTYPE_ × 3, attribute "GenSigTimeoutTime" × 40`). A file of a newer schema
than the build reading it may carry keys that build cannot know: they are said, never refused.

One save is refused outright: text that is well-formed but yields **no channels** over a project
that had some. That is a truncated buffer or a mangled top level, never an intended edit.

Switching to File with unsaved bus edits says so, and offers to save them first or discard them
— the two tabs edit different things (the in-memory project versus the file on disk) and merging
them silently would lose one side.

## Goal

Let a user start from nothing and, entirely in the GUI, **add buses, pick an adapter,
attach DBCs, set each bus's config, and save it to a `.blobnet` file** — then reopen it
and get the same setup back. (As written in 2026-07-05: the app could only *load* a project,
the Bus Config panel was read-only and the File menu had no New/Open/Save/Save As. All of that
has since shipped, and the read-only panel has been folded into the Configuration window — see
the two tabs above.)

## Vocabulary (agreed)

Comparable tools use a three-tier model; we deliberately **merge it into one first-class entity, the
Bus**, with a lightweight `network` label for grouping. One user-facing word — **Bus** —
replaces the overloaded "channel".

| Term | Definition | Where it lives |
|------|-----------|----------------|
| **Adapter** | The transport backend — *how* frames reach the wire (the driver). The thing you pick when adding a bus. | `bus.adapter` + `bus.address` |
| **Bus** | One access point onto one wire: adapter + address + operating params (protocol, mode, bitrate, listen-only) + its databases + nodes. The first-class configured entity. | one entry in `buses:` |
| **Network** | Optional *label* grouping buses that form one logical vehicle network (for the tree/display). NOT a separate table. | `bus.network` (a string) |
| **Database (DBC)** | Describes the messages/signals of the network. Conceptually network-scoped; stored on the bus. | `bus.databases[]` |
| **Node (ECU)** | A simulated/real participant, defined by a DBC transmitter. | `bus.simulate[]` / `bus.simulation[]` |

**Is a bus a channel?** Yes — 1:1 for us. Comparable tools map a logical *network* onto a hardware
*channel*; we've never needed the indirection, so Bus = network-on-a-wire.

**Adapters offered** (the picker; `inproc` is renamed for the user, scheme string unchanged):

| UI name | `adapter` | `address` example | scheme (internal `iface`) |
|---------|-----------|-------------------|---------------------------|
| Virtual (in-process) | `virtual` | `CAN1` | `inproc:CAN1` |
| Virtual CAN (vcan) | `vcan` | `vcan0` | `vcan0` |
| SocketCAN | `socketcan` | `can0` | `can0` |
| UDP software bus | `udp` | `239.0.0.1:5000` | `udp:239.0.0.1:5000` |
| PCAN | `pcan` | `PCAN_USBBUS1` | `pcan:PCAN_USBBUS1` |
| Kvaser | `kvaser` | `0` | `kvaser:0` |
| Vector | `vector` | `1` | `vector:1` |
| CANsub | `cansub` | `e5a16adf/1` | `cansub:e5a16adf/1` |
| CAN bridge (WSL or LAN) | `bridge` | `Ubuntu-24.04/vcan0` | `bridge:Ubuntu-24.04/vcan0` |
| DoIP (Ethernet diag) | `doip` | `127.0.0.1:13400` | `doip:127.0.0.1:13400` |
| SOME/IP (Ethernet listen) | `someip` | `0.0.0.0:30490` | `someip:0.0.0.0:30490` |

The picker is platform-filtered (`project.windows_adapters` / `linux_adapters`): `vcan`,
`socketcan` on Linux only, `pcan`/`kvaser`/`vector`/`bridge` on Windows only, `cansub`, `doip`
and `someip` on both.

The two Ethernet adapters are not CAN buses, so the editor hides `protocol`, `bitrate`, `mode`,
`listen_only` and replay for them; `someip` offers a `group` instead (the multicast group to
join) and the interface it is joined on (`group_iface`), and `doip` its logical addresses.

The transport layer is untouched: parse composes `adapter`+`address` into the existing
`iface` scheme string that `transport.open()` already consumes.

## Schema (evolved, back-compatible)

`schema_version` bumps to 2 (now 20: a Save writes the version the project's features need,
`version_for` in `blobly/project/project.v`). New files use `buses:` + `adapter`/`address`/`network`; old
files (`channels:` + `interface:`) still load — the parser accepts the legacy keys and
decomposes `interface:` into `adapter`+`address`.

```yaml
project:
  name: My rig
  version: 2

buses:
  - name: CAN1
    network: Powertrain          # optional grouping label
    color: "#E69F00"             # optional: its colour in the trace and the panels (else the palette's next)
    adapter: virtual             # virtual | vcan | socketcan | udp | pcan | kvaser | vector | cansub | bridge | doip | someip
    address: CAN1                # adapter-specific
    protocol: can                # can | canfd
    bitrate: 500000
    mode: normal                 # normal | replay
    databases: [../dbc/blobly_net.dbc]   # relative to this project file
    simulate: [Engine]
```

`project:` may also carry `under_test: [ECU, ...]`, the ECUs under test: every CAN bus with a
database then simulates each other node its database gives a message to send, with no
`simulate:` per bus ([rest_bus_details.md](rest_bus_details.md#or-name-the-ecu-under-test-once)). A project with
it is written as v15; the key is edited in the File tab.

A CAN row's `learned:` names a file beside the project holding what a recording taught about
the bus — per message the cycle it came on and the value each signal held — which the row's
simulated nodes and generators then send by
([rest_bus_details.md](rest_bus_details.md#what-a-recording-taught-learned)). A project with it is written as v16.
The Configuration panel shows the file; it is named in the File tab.

A LIN bus is a row of `buses:` with `adapter: lin`: `name`, `address` (`inproc:<name>`,
`tty:<path>[@baud]`, `pty:<path>[@baud][,plain]`), and optionally `bitrate`, `ldf`, `role`
(master | slave | monitor), `simulate`, `schedule` and `enabled`; a project that has one is written
as v12, and a v11 file's top-level `lin:` list is read as such rows. In the Configuration panel
its row edits the address and rate; the rest is edited in the File tab. The fields and what runs
them are in [lin.md](lin.md#in-a-project).

A CAN row's `sample_point` (percent) places where the controller samples, and on CAN-FD
`data_sample_point` the data phase's (unset, where `sample_point` is; a project with one is
written as v13). Edited in the File tab. A Vector channel honours both, and refuses a point its
clock cannot place; PCAN and CANsub refuse anything but the point they use, and a data-phase point
on any adapter but Vector (see [windows_can_hardware.md](windows_can_hardware.md)).

A CAN row may name the diagnostic servers on it by their ODX description: `diagnostics:`, a list
of `{ node, odx, variant, tx, rx }` (a project that has one is written as v13). It is edited in the
File tab; what it reads and what a script then names is in [odx.md](odx.md).

## Example configurations

How a range of setups look under the merged **Bus + `network` label** model. A subgraph is
a network (grouping label); buses sit inside it with their adapter, DBC, and any sim nodes.

**1 — Single virtual network (driver-free sim, like `sim-demo`)**

```mermaid
flowchart TD
  subgraph PT["Powertrain (virtual)"]
    B1["Bus: CAN1<br/>adapter: virtual · addr CAN1<br/>mode: normal"]
    DBC1[("blobly_net.dbc")]
    N1(["node: Engine (sim)"])
    B1 --- DBC1
    B1 --- N1
  end
```

**2 — Two independent networks in one vehicle (each its own wire + DBC)**

```mermaid
flowchart TD
  subgraph PT["Powertrain"]
    B1["Bus: PT_CAN<br/>adapter: socketcan · addr can0<br/>500 kbit · monitor"]
    D1[("powertrain.dbc")]
    B1 --- D1
  end
  subgraph BODY["Body"]
    B2["Bus: BODY_CAN<br/>adapter: socketcan · addr can1<br/>125 kbit · monitor"]
    D2[("body.dbc")]
    B2 --- D2
  end
```

**3 — One network, two buses on the same wire (monitor + hosted sim)**

The pattern the engine already supports — a sim node on one bus, a passive monitor on
another, both sharing the network's DBC.

```mermaid
flowchart TD
  subgraph PT["Powertrain (virtual: CAN1)"]
    B1["Bus: Sim<br/>adapter: virtual · addr CAN1<br/>mode: normal"]
    N1(["node: Engine (sim)"])
    B2["Bus: Tester<br/>adapter: virtual · addr CAN1<br/>mode: normal · listen-only"]
    DBC1[("blobly_net.dbc")]
    B1 --- N1
    B1 -. same wire .- B2
    B1 --- DBC1
    B2 --- DBC1
  end
```

**4 — Real hardware, cross-vendor bench (two physical adapters, two networks)**

```mermaid
flowchart TD
  subgraph PT["Powertrain"]
    B1["Bus: PCAN1<br/>adapter: pcan · addr PCAN_USBBUS1<br/>500 kbit · monitor"]
    D1[("blobly_net.dbc")]
    B1 --- D1
  end
  subgraph CH["Chassis"]
    B2["Bus: KV0<br/>adapter: kvaser · addr 0<br/>500 kbit · monitor"]
    D2[("chassis.dbc")]
    B2 --- D2
  end
```

**5 — Replay + live monitor (offline analysis alongside a real bus)**

```mermaid
flowchart TD
  subgraph LOG["Recorded (virtual)"]
    B1["Bus: Replay<br/>adapter: virtual · addr REPLAY<br/>mode: replay"]
    R[["drive.mf4 · 1.0× · loop"]]
    D1[("blobly_net.dbc")]
    B1 --- R
    B1 --- D1
  end
  subgraph LIVE["Vehicle"]
    B2["Bus: Live<br/>adapter: vcan · addr vcan0<br/>mode: normal"]
    B2 --- D1
  end
```

**6 — Full mixed rig: two CAN networks + a DoIP diagnostic endpoint**

DoIP is just another adapter (Ethernet/TCP), so it's a bus with no CAN bitrate — it carries
the tester/ECU logical addresses instead.

```mermaid
flowchart TD
  subgraph PT["Powertrain"]
    B1["Bus: PT_CAN<br/>adapter: socketcan · can0<br/>monitor"]
    D1[("powertrain.dbc")]
    N1(["node: Engine (sim)"])
    B1 --- D1
    B1 --- N1
  end
  subgraph BODY["Body"]
    B2["Bus: BODY_CAN<br/>adapter: virtual · CAN2<br/>monitor"]
    D2[("body.dbc")]
    B2 --- D2
  end
  subgraph DIAG["Diagnostics (Ethernet)"]
    B3["Bus: Gateway<br/>adapter: doip · 127.0.0.1:13400<br/>tester 0x0E80 → ecu 0x1000"]
  end
```

`.blobnet` for rig #6:

```yaml
project: { name: Mixed rig, version: 2 }
buses:
  - { name: PT_CAN,   network: Powertrain,  adapter: socketcan, address: can0,
      protocol: can, bitrate: 500000, mode: normal,
      databases: [dbc/powertrain.dbc], simulate: [Engine] }
  - { name: BODY_CAN, network: Body,        adapter: virtual,   address: CAN2,
      protocol: can, bitrate: 500000, mode: normal,
      databases: [dbc/body.dbc] }
  - { name: Gateway,  network: Diagnostics, adapter: doip,      address: 127.0.0.1:13400,
      tester_address: 0x0E80, ecu_address: 0x1000 }
```

The **network** is purely a grouping label — buses with the same `network:` string render
under one node in the Buses tree; nothing enforces it, so the common 1 bus : 1 network case
needs no ceremony (omit `network:` and the bus stands alone).

## Data model: one file, one edited copy, one derived runtime view

No new persistence, no second source of truth:

| Name | What it is | Lifetime |
|------|-----------|----------|
| the `.blobnet` file | source of truth, on disk (YAML) | persistent |
| `app.proj` (`project.Project`) | the parsed file in RAM — **the edited model** | while a project is open |
| `app.chans` (`[]Chan`) | the live runtime view (open buses, RX threads, counters) | while measuring |

```mermaid
flowchart LR
  F[".blobnet file<br/>(source of truth)"] -- "load / parse" --> P["app.proj<br/>(edited model)"]
  P -- "p.save()" --> F
  P -- "rebuild_from_proj()" --> C["app.chans<br/>(runtime view)"]
  C -- "Start / Stop reads" --> M(("measurement"))
```

**Rule: the editor mutates `app.proj`; `app.chans` is always derived from it** (so Save
captures every edit). `load_project`'s inline derivation (now `rebuild_from_proj` in `cmd/blobly_net/app.v`) is extracted
into a reusable `rebuild_from_proj()`.

## Editing is a dedicated, stopped-only surface

The normal measurement view is **read-only**; editing is a distinct **Configuration
editor** you open, use, and close — only when stopped (a conventional tool's measurement view vs. its
Configuration dialog).

- **Buses panel** = always-on read-only view; shows live state when running. (The separate
  read-only *Bus Config* panel this line used to name is gone — its content is the
  Configuration window's Buses tab, which can also edit.) The one control on it is the
  **enable tick**, and since **#120** that is stopped-only too: which buses a measurement
  opens is fixed at Start, and ticking a row while running refuses with a line naming the
  row. Everything else the panel shows — health, load, silence, diagnostics — is live.
- **Configuration editor** = opened from File → Configure… (or a toolbar button), enabled
  only when `!app.running`. Add/edit/remove buses, pick adapters, attach DBCs; **Close**
  returns to the view (unsaved edits are folded into the model). Not an always-editable
  inline panel. It has no Save of its own (#247): saving is **File ▸ Save** or **Ctrl+S**,
  from anywhere in the main window. The one exception is the **File tab**, which holds the
  project as TEXT in its own buffer and has its own **Save text** button — and while that
  tab is showing with unsaved text, Ctrl+S and the menu save THAT text (a model save would
  only refuse, because one would overwrite the other). Neither is allowed while running:
  saving the text rebuilds the runtime from it, and that is stopped-only.

## File lifecycle + dirty tracking

Generalize `gen_dirty` → `app.dirty`. Title/toolbar shows `name ●` while dirty.

| Item | Action |
|------|--------|
| **New** | `app.proj = Project{ name: 'untitled' }`, `proj_path = ''`, rebuild → blank (0 buses) |
| **Open…** | file browser → `load_project(path)`; an ExtractEditor `.e3proj` opens **Import ARXML...** over its extract (`open_e3proj`), whose **Import** replaces the project with a new, unsaved one named after the file (**Cancel** keeps the open one); an `.e3proj` on the command line does the same over the project the app starts with |
| **Save** (Ctrl+S) | File tab showing dirty text → save that text; else `proj_path == ''` → Save As; else `app.proj.save(proj_path)`, clear dirty. The toolbar answers with `saved` beside the project name for three seconds |
| **Save As…** | file browser (save) → set `proj_path`, save |
| **Configure…** | open the Configuration editor (disabled while running) |
| Open Example ▸ / Reload / Exit | unchanged |

## File browser (in-imgui, simple)

imgui has no native dialog and WSL isn't the primary target, so there is a small
self-contained imgui browser (`draw_filebrowser`, `cmd/blobly_net/panel_config.v`): a plain
window — not a modal — listing `os.ls(dir)` (dirs, then files), `*.blobnet` (+ `*.yml`/`*.yaml`, and an ExtractEditor
`*.e3proj`) filter in open mode, a filename input in save mode, Open/Save and Cancel. Starts in the current
project's dir, else `projects/`.

Its grammar is VS Code's picker's, and it is a tested rule (`cmd/blobly_net/pickrule/`, #270):
a click **enters** a folder and **selects** a file, a double click **accepts** a file (in save
mode it only selects: the picker has no "replace?" prompt, so only the Save button writes), and
Enter or the Open button act on the selection the same way. #270 had made a click select only,
because a hand that double-clicks a folder lands its second click in the folder the first one
entered; that click is now recognised as the second of a double and ignored, so one click per
folder is back. The price: a click ON A ROW within ImGui's double-click window of one that
changed the listing — 300 ms, and within 6 px of it — does nothing, whatever changed the
listing (a row, the drive dropdown, `.. up`, a typed path), so a hand descending a tree by the
top row faster than that loses every second click; wait a beat, or move the mouse. The guard
is for the rows, which move under the pointer; the buttons stay where they are and behave as
buttons, so a double click on `.. up` is two ups. The path field at the top takes a typed
folder or file — Enter or **Open path**. On Windows a **drive
dropdown** offers every drive (`C:\`, `D:\`, … from `GetLogicalDrives`; `fs_roots` in
`roots_windows.v` / `roots_nix.v`) and every WSL distribution (`wsl: Ubuntu`, entering
`\\wsl.localhost\Ubuntu\`; the names come from the registry, `wsl_roots`) from the start
(#306); `.. up` from a drive root shows the same list as a view. Paths under a share are joined
by hand (`fb_join`): `os.join_path` collapses a UNC prefix. On Linux `/` is its own parent
and neither appears. The picker is a dialog: it cannot be docked, its title-bar X is Cancel,
and — like every dialog (Configuration, Discover, Preferences) — it cannot
leave the main window: dragged past an edge it parks there, and it is never given an OS
window of its own the way a torn-off panel is (`vgui.begin_dialog`).

**What a picked file is written as** (#440): relative to the project's own directory
(`project.asset_ref` — `../dbc/x.dbc` for a project in `projects/`), so it resolves wherever the
program is started; absolute where the two share nothing but the root; and, for a project never
saved, relative to the working directory as before. Computed over real paths, since the kernel
walks `../` physically through a symlinked directory. **Save As rebases** every relative
reference (`Project.rebase_assets`: databases with their `#Cluster`, the manifest, a replay
source) by `resolve_asset`'s own rule, so it names the same file from the new directory — one
that resolves only from the working directory too (a `dbc/…` written against the folder the program was started in), and one that
resolves nowhere today keeps naming where it would be looked for first. A saved project's
absolute reference is left as written. A Save As that does not write puts the references back.

**A reference that resolves only from the working directory is said** (#494). A relative
reference is read against the project's directory first; when that misses, the loader opens it
as written, from the folder the program was started in — so the same project loads an empty
database when started anywhere else. It still loads, and the load says so once per reference
(`project.cwd_only_note`, collected by `project.load` and `project.parse_at`):

```
CAN1: `dbc/x.dbc` resolves only from the folder the program was started in (/home/me/work); write it relative to the project file (`../dbc/x.dbc`)
```

The GUI puts it in the Log when the
project is opened (and when the Configuration panel's File tab applies text naming a new one),
the headless runner, `bb_load` and Python's `Project` on stderr, and `sim_startup_check` on
stderr. A Save As writes the suggested spelling itself.

## Configuration editor — the Bus fields

Per bus (a tree row `CAN1   [virtual:CAN1]  ·  Powertrain` with its enable tick beside it, and
**remove this bus** at the bottom of its fields):

| Field | Widget | Notes |
|-------|--------|-------|
| name | `input_text` | |
| network | `input_text` | optional grouping label |
| adapter | toggle row (the picker above) | drives address hint + which fields show |
| address | `input_text` + per-adapter hint | `CAN1` / `vcan0` / `can0` / `grp:port` / `PCAN_USBBUS1` / `host:port` |
| protocol | toggle `can | canfd` | CAN adapters only |
| enabled | `checkbox` | |
| mode | toggle `normal | replay` | CAN only (`off` and `monitor` still load: an unticked row, and normal) |
| bitrate, data_bitrate | int input | data_bitrate only for canfd; hidden for doip |
| listen_only | `checkbox` | CAN only |
| j1939 | `checkbox` | CAN only — read this wire as SAE J1939 ([j1939.md](j1939.md)) |
| **Import ARXML...** | one channel per CAN cluster of an AUTOSAR system description, mapped to an interface; the ECUs under test (an ExtractEditor `.e3proj` ticks its `EcuInstance`); rest-bus `simulate:` for the others (`cmd/blobly_net/arxml_import.v`, rows from `project.import_arxml`) | appends `buses` |
| **New rest bus...** | a new project from databases and the ECU under test ([rest_bus_details.md](rest_bus_details.md#or-have-the-project-written)): a bus per database at the rate it states, each on an interface, `under_test:` naming the ECU (`cmd/blobly_net/restbus_new.v`, the project from `restbus.create`) | replaces the project, unsaved |
| **DBCs** | list + Remove each + **＋ Add DBC** (browser, `*.dbc` / `*.arxml` / `*.arxmodel.toml` / `*.e3proj`; an ARXML with several CAN clusters asks which one, and an attached ARXML's **cluster...** changes it) | `bus.databases` |
| manifest | `input_text` + **…** | telemetry CSV |
| DoIP: tester/ecu addr, vin, eid | `input_text` | doip adapter only |
| Replay: source / speed / loop / withhold (ids not replayed, `withhold:`), plus **Scan recording** — pick the recorded bus (`bus:`), tick nodes to subtract (`exclude:`), and withhold the ids it finds carrying ISO-TP | inputs + dialog | mode==replay only |

Panel: **＋ Add bus** (append default `virtual` bus), **● modified**. Senders stay
owned by the Generators panel; simulated nodes are edited in the File tab (the Simulation panel
only enables/disables them and injects faults). All edit the same `app.proj`, so one Save —
File ▸ Save or Ctrl+S, from anywhere — writes everything; no panel has a Save of its own. Enum pickers use toggle-button rows — no `combo` widget needed for the
first cut.

> The step-by-step plan that follows is the 2026-07 design and is kept for the reasoning; where
> it names an API that shipped differently — the file browser is a plain window (no
> `vgui.modal_*`), `draw_busconfig` was removed rather than kept, and the trace's bus filter is
> `app.filter_bus` ahead of `trace_pass` rather than a parameter on it — the code is right.

## Trace: per-bus / per-network view

Today the Trace merges all buses into one view with a `ch` column; the only way to narrow
to a bus is typing its name into the substring filter (`trace_pass`, `cmd/blobly_net/panel_trace.v`, matches
id/name/**ch**/origin/data). There is no first-class "watch this bus" control, which is
awkward for the common multi-bus case (e.g. a 2-vcan ECU restbus — you want vcan0 and vcan1
separable). Since the config now defines the bus/network list, the Trace reads it directly.

**Bus chips.** A row at the top of the Trace panel, one toggle-chip per configured bus, plus
**All**:

```
show:  [All]  [CAN0 · vcan0]  [CAN1 · vcan1]        (grouped under network headers when set)
```

Clicking a chip restricts the view to that bus; **All** clears. Backed by `app.trace_bus`
(`''` = all), applied by `app.filter_bus` *before* the text filter (`trace_pass` is unchanged),
so the two compose (pick a bus, then still text-search within it).

**Bindable second panel.** The existing "Trace (filter)" panel gains its own bus binding
(`ftrace_bus`), so you can have `Trace → vcan0` and `Trace (filter) → vcan1` open side by
side — the natural 2-vcan layout — independent of the frame-ID watch list it already has.

**Grouped by network.** When buses carry a `network:` label, the chip row groups them under
network headings, and the grouped trace view can show a network/bus header row. Optional
polish; the per-bus chips are the core.

No new vgui widget — chips are `toggle_button`s (already used by Generators). The chip list
is derived from `app.chans` (which comes from `app.proj`), so adding a bus in the editor
makes a new chip appear automatically.

## Blank-project walkthrough (acceptance test)

1. **File → New** → 0 buses; title `untitled ●`.
2. **Configure… → ＋ Add bus** → name `CAN1`, network `Powertrain`, adapter Virtual,
   address `CAN1`, mode normal.
3. **＋ Add DBC** → browser → `dbc/blobly_net.dbc`.
4. **Save As** → `projects/myrig.blobnet`.
5. **New**, then **Open** `myrig.blobnet` → identical setup (round-trip).
6. **Close editor → Start** → CAN1 attaches, DBC decodes live.

## Verification

- **Round-trip unit test** (`blobly/project/save_test.v`): build a `Project` from blank
  (a virtual bus + DBC, a doip bus, a replay bus, a `network` label), `to_yaml()` →
  `parse()` → assert equality. Also a legacy-file test (`channels:`/`interface:` still
  loads). Covers persistence independent of the GUI.
- **GUI smoke** (headless `VGUI_FRAMES` + `VGUI_SHOT`): seed the editor buffers, drive
  New → add bus → add DBC → Save As to a temp path, assert `project.load()` on the written
  file yields the expected bus. Click-through screenshot-verified on Windows (input works).

## Implementation plan

Ordered so each step builds + runs on its own. Model/persistence first (pure V, testable),
then the GUI surfaces. All GUI work is in `cmd/blobly_net/` (one `module main` split across per-concern files; the config editor itself is mostly `panel_config.v` and `config.v`).

### Step 1 — schema v2 in `blobly/project` (pure V, no GUI)
- `project.v`: add `Channel` fields `adapter string`, `address string`, `network string`,
  `protocol string` (`can`/`canfd`; supersedes `type` for CAN, `type: doip` still sets the
  doip adapter). Keep `iface` as the **derived internal** field.
- `parse_channel`: accept both new and legacy keys — top-level `buses:` **or** `channels:`;
  per-entry `adapter`+`address` **or** legacy `interface:`. When `adapter`/`address` are
  given, compose `iface` from them (`compose_iface(adapter, address)`); when only
  `interface:` is given, keep it and back-fill `adapter`/`address` (`decompose_iface`).
  Map `type: doip` → `adapter: doip`.
- `save.v` `to_yaml`: emit v2 — `buses:` with `adapter`/`address`/`network`/`protocol`;
  bump the written `version` to 2. (Old readers already warn on a newer version via
  `is_supported`/`version_note`.)
- `compose_iface`/`decompose_iface` helpers (adapter+address ↔ scheme string) using the
  table in this doc; unit-tested both directions.
- Tests (`save_test.v`, `project_test.v`): from-blank round-trip (virtual + doip + replay
  buses, a `network:` label); a legacy-file test (`channels:`/`interface:`/`type:` still
  loads and decomposes correctly). **Gate: `v test blobly/project/` green.**

### Step 2 — `rebuild_from_proj()` extraction (now `cmd/blobly_net/app.v`)
- Extract the derivation loop currently inline in `load_project` (since extracted to `rebuild_from_proj`, `app.v`) — the
  bit that builds `app.chans`/`app.dbs`/`app.sims`/`app.senders`/`gen_bufs`/manifest/`sel_id`
  from `app.proj.channels` — into `fn (mut app App) rebuild_from_proj()`.
- `load_project` becomes: `stop → reset → app.proj = project.load(path) → rebuild_from_proj()`.
- No behaviour change. **Gate: build + `sim-demo` runs as before (screenshot).**

### Step 3 — File lifecycle + dirty flag (now `config.v` + `panel_misc.v`)
- Rename/generalize `gen_dirty` → `dirty` (config or generator edits set it).
- File menu (`draw_menubar`, `panel_misc.v`): add **New**, **Open…**, **Save**, **Save As…**,
  **Configure…** (Configure disabled while `app.running`). Keep Open Example/Reload/Exit.
- `new_project()` (`app.proj = Project{name:'untitled'}`, `proj_path=''`, rebuild),
  `save_project()` (generalized `save_generators`, now `save_project` in `config.v`; `proj_path==''` → Save As).
- Title/toolbar (`draw_toolbar`, `panel_misc.v`) shows `name ●` when dirty.
- **Gate: New → 0 buses; Save on a loaded project rewrites the file byte-for-byte-ish
  (round-trips through parse).**

### Step 4 — imgui file browser (now `panel_config.v` + tiny vgui glue)
- Add `vgui.modal_begin(title) bool` / `vgui.modal_end()` (imgui `OpenPopup`+`BeginPopupModal`)
  to `libs/vgui` (then a C++ glue file; vgui is V over v-imgui now).
- `App` state: `fb_open bool`, `fb_mode` (open|save), `fb_dir string`, `fb_name_buf []u8`,
  `fb_target` (which action runs on OK). `draw_filebrowser(mut app)`: `os.ls(dir)` → parent,
  dirs, files; `*.blobnet`/`*.yml`/`*.yaml` filter in open mode; filename input in save mode;
  Cancel/OK. Wire Open…/Save As…/＋Add DBC/manifest browse through it.
- **Gate: Open… navigates + loads a project; Save As… writes to a chosen path.**

### Step 5 — Configuration editor (now `panel_config.v` + `config.v`)
- `draw_config(mut app)` — a dedicated window (`show_config`, opened by Configure…), rendered
  only when stopped; while running show "Stop to edit". Replaces the read-only
  `draw_busconfig` as the *edit* surface (keep `draw_busconfig` as the running-view read-only
  panel).
- Per-bus editors per the Bus-fields table (name/network/adapter-toggle/address/protocol/
  mode/bitrate/listen_only/enabled, DBC list + ＋Add DBC via browser, manifest, DoIP fields,
  replay block). Each edit mutates `app.proj.channels[i]`, sets `dirty`, calls
  `rebuild_from_proj()`. **＋ Add bus** appends a default virtual bus; **Remove** deletes.
  Saving is File ▸ Save / Ctrl+S = `save_what_is_being_edited()`, which is `save_project()`
  unless the File tab is drawn with unsaved text.
- Per-bus edit buffers (parallel arrays, like `gen_bufs`) rebuilt on load/add/remove.
- **Gate: the blank-project walkthrough (New→Add bus→Add DBC→Save As→reopen) works end to
  end; screenshot.**

### Step 6 — Trace per-bus/network view (now `panel_trace.v`)
- `App`: `trace_bus string` (main Trace) + `ftrace_bus string` (second panel); `''` = all.
- Bus chips row in `draw_trace`/`draw_ftrace` (toggle_buttons from `app.chans`, **All** +
  one per bus, grouped by `network:` when set).
- `trace_pass` gains a `bus` param: `if bus != '' && r.ch != bus { return false }` before the
  text match. Grouped view optionally shows a network/bus header.
- **Gate: on the 2-vcan restbus demo, `Trace → vcan0` and `Trace (filter) → vcan1` show
  disjoint traffic.**

### Step 7 — demo + docs
- Ship a `projects/restbus-2vcan.blobnet` (two vcan buses, a DBC + simulated transmitters
  each, a request/response rule on vcan0) as the worked example.
- Update `docs/` + the status log; note the `DEPS=1`-on-glue-change gotcha in `run_gui.sh`.

### Verification summary
- `v test blobly/project/` (round-trip + legacy) — Step 1.
- Headless GUI smoke (`VGUI_FRAMES`+`VGUI_SHOT`, seeded buffers) driving New→add bus→add
  DBC→Save As, asserting `project.load()` on the output — Steps 3–5.
- Manual/screenshot: blank walkthrough + 2-vcan trace split — Steps 5–6.

## Open questions (proposals)

1. **New** starts blank (0 buses, professional) — proposal: blank; the walkthrough adds one.
2. File-browser default dir — proposal: current project's dir, else `projects/`.
3. **Recent projects** list — proposal: defer (not needed for blank→save).
4. Trace bus selection single-select (`trace_bus string`) vs multi-select
   (`map[string]bool`) — proposal: single-select + **All** (simplest; two panels cover the
   2-bus case).
