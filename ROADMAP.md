# Blobly Net — Roadmap

The host-side automotive bus tester (CAN + Ethernet protocols), written in V. This file is the
forward-looking "what's coming"; shipped detail lives in git and [`docs/`](docs/), and the
archived development log is [`docs/history.md`](docs/history.md).

Status keys: ✅ shipped · 🔨 in progress · ⏭️ next · 🧭 planned · ⛔ out of scope

---

## Next

- ⏭️ **Replay hot paths — what is left.** Streaming shipped (see the shipped list); the smaller
  items the reviews named beside it remain: the wire identity resolved once per channel and tap at
  open, a per-group index for the grouped Trace view, and the Replay panel's census not loading a
  file below the streaming threshold a second time.

- ⏭️ **A `-prod` build**, once CI exercises one. Releases themselves are routine since
  `v0.1.0` (2026-08-21) — see the shipped list and [docs/releasing.md](docs/releasing.md) — and
  the shipped binaries are built gcc `-O2` through `-cflags` (`RELEASE=1`, #697), which sets no
  `prod`.
  **There is now a known blocker, measured:** `-prod` plus a Boehm GC mode makes every call out
  of a frame holding a pointerful array BY VALUE cost O(len) — a 1.23 M-frame replay went from
  real time to about thirteen days (~17,000×), and nothing profiles as hot. Its entry in
  [docs/known_issues.md](docs/known_issues.md); upstream
  [vlang/v#28418](https://github.com/vlang/v/issues/28418), **fixed** by
  [vlang/v#28426](https://github.com/vlang/v/pull/28426), which is in the V3 pin the toolchain
  now uses; the repro has not been re-run on it yet. `cmd/restbus` is **done** — its
  transmit loop is `pump()`, which holds nothing big by value and replays 1,069,214 frames in
  66 s under `-prod` where the inline version managed 562 in ten minutes. What is left, measured
  as `collect_keepalive` sites in the `-prod` C: `main__draw_dbc_editor` 1959,
  `main__replay_group` 1014, `main__draw_buses` 636, `main__draw_replay_config` 549. Only
  `replay_group` is a per-frame loop, and it is deliberately untouched — it has no test of its
  own (#161 moved only its command protocol out, to `player/control.v`) and its comments
  record four codex rounds of mid-run stop/seek defects, so it is not a thing to restructure for a benefit no test can observe. Do it in the
  same change that turns `-prod` on, with a large-recording replay actually timed.
- ⏭️ **`fill_rect` / drawlist binding in `vgui`** — the blocker for two shipped-adjacent features:
  **trace-manifest rows** and a **drawn topology graph** in the System panel both wait on it.
- ⏭️ **System wizards** ([`docs/dbc_editor.md`](docs/dbc_editor.md)) — "add a signal/frame"
  generators that emit correctly-shaped TOML blocks to **append**. Deliberately *not* a TOML
  editor: mutations must never rewrite the file, so comments survive and diffs stay clean.
- ⏭️ **UDS server — finish it.** `blobly/uds/server.v` already exists and is load-bearing: it
  backs the Lua test runner, the GUI's simulated diagnostics and `doip_smoke`, and it serves
  **0x10** session control, **0x22**/**0x2E** RDBI/WDBI, **0x27** security access, **0x11**
  ECUReset, **0x14** ClearDiagnosticInformation, **0x19** ReadDTCInformation (`01`/`02`/`0A` and
  the records `03`/`04`/`06`), **0x85** ControlDTCSetting, **0x3E** tester present, functional
  requests, and suppress-positive-response — plus DID **0xF186** from the session, and **0x2F**
  and **0x23**/**0x3D** on the IO DIDs and memory ranges a node's `uds:` block declares. What is
  missing:
  - ✅ **Config-driven per node** — a simulated server addressed like a node of the project's
    `system.toml` is built from that node's `ecu.toml` (`uds.server_from`, `sim.describe`): its
    DIDs, gates, services table, 0x27 levels and key (or **0x29** authentication, where the node
    authenticates), parameters and DTCs, answering as the board does (cross-checked against zone_a; `docs/simulation.md`, "Described servers").
    Without a description, `default_server()` and the project's `uds:` content as before.
  - **0x31 RoutineControl** — start/stop/requestResults; nothing today.
  - **0x28 CommunicationControl** — refused, because nothing in the simulation gates its
    traffic yet, and an acknowledgement it does not act on would be a lie a test could pass on.
  - **Session and security state actually gating access** — done for a DESCRIBED server (its
    services table and DID gates); a server configured only by the project's `uds:` block still
    gates nothing, since that block states no gates.
  - **Per-connection state** for DoIP (shared with the threading item below).

## Planned

- 🧭 **SOME/IP-SD** (service discovery) + the SOME/IP **sim service** — explicitly deferred in
  [`docs/ethernet_architecture.md`](docs/ethernet_architecture.md).
- 🧭 **DoIP per-connection handler state** — deferred pending the threading change.
- 🧭 **DoIP discovery — beyond the local IPv4 segment.** The tester half has shipped (see the
  shipped list): `doip.identify` collects every answer to one identification request, each with
  the address it answered from, and Configure → **Discover…** asks one address or broadcasts on
  the segment and adds what answers as channels. What remains:
  (a) *A routed subnet.* A broadcast does not cross a router, so an entity there that did not
  announce while you listened still needs an address you know; a sweep is not built.
  (b) *Answer on the entity side.* `DoipServer.listen()` binds UDP to its own unicast
  `host:port` and joins no multicast group, so the simulated entities receive neither an IPv4
  subnet broadcast nor an IPv6 multicast — a broadcast request does not reach the repo's own
  virtual ECUs, leaving nothing hermetic to test it against.
  (c) *Send per interface.* Link-scoped multicast needs an outbound interface, and one send
  covers one link; a multi-homed host must enumerate eligible interfaces and transmit on each,
  keeping the scope that replied.
  (d) *IPv6.* **Find on network** is an IPv4 broadcast, and IPv6 has no broadcast at all, so it
  needs link-local multicast — and passive collection on `ff02::1` is implemented but unproven.
  This repo supports IPv6 DoIP endpoints (`blobly/doip/server.v`, round-tripped in
  `blobly/doip/net_test.v`), so they stay findable only by an address you name. Core
  tester behaviour, not blobly_emb integration — any ISO 13400 entity answers, and it is
  recorded as a known limitation in [`docs/doip.md`](docs/doip.md).
- 🔨 **LIN** — contained in its own modules, never a CAN bus (`docs/lin.md`). Built: `blobly/lin`
  (frame, codec, the in-process bus, schedules, `Row`, the serial `tty:`/`pty:` backend on Linux)
  and `blobly/lindb` (LDF), `cmd/lin_monitor`; a LIN bus as a project row of its own kind
  (`adapter: lin`, `RowKind.lin`) with the headless run, Lua, the C ABI and Python; and in the GUI,
  View ▸ LIN and LIN frames in the trace. Next, each its own PR: LIN in recordings; PEAK PLIN on
  Windows (the bench PCAN-USB Pro FD's two LIN channels); and a real LIN node on a system_full board
  (zone_a, USART2 in LIN mode, behind a transceiver).
- 🧭 **Split `cmd/blobly_net/main.v`** — *the mechanical half landed via #123: per-concern
  files (49 today, 29,269 lines between them, `main.v` itself 594), pure moves, build targets
  the directory. What remains here is the second half below — the app state and the
  telemetry-speaking core paths, which no file move dislodges.*
  The motivation, as measured before the split (2026-08-10): one file of **7,475 lines /
  231 KB** (11,328 by the time it was split) that essentially every GUI change touched. The
  cost was not aesthetic, it was measurable in four places: GitHub
  renders its diffs slowly enough to be painful on every PR; review findings arrive as line
  numbers into one enormous file; two GUI branches almost always collide there; and the editor
  and language server carry it on every keystroke. The split is per-panel (Trace, Graphics,
  System, DBC editor, Diagnostics, Shell, Generators, and **Flash** — `draw_flash`, its worker
  and their state, without which the core keeps importing `flash` and the module boundary below
  cannot hold) plus the app state, which is roughly how
  the file is already organised internally — so the panel bodies are a mechanical move rather
  than a redesign. **Two things around them are not.**
  First, the build entry point — *done in #123: `run_gui.sh` (both its default and the
  `.blobnet` branch that re-assigns the target) and `windows.yml` now compile the directory,
  verified before anything moved.*
  Second — and now the whole of what remains — **the app state — and the core paths that speak telemetry.** `App` embeds the optional modules' types directly
  (`telem.Manifest`, `sysview.System`), so moving panel functions into new files leaves the core
  importing exactly what the tiering item below says it must not. Extracting or abstracting that
  state — an interface, or a side table the optional panels own — is part of this work, not a
  free consequence of it, and it is the part to schedule time for.
  It reaches past the state, too — and the split makes the reach visible by file: `TRec` — the
  core trace row — embeds a `telem.Record` (`trace.v`); the CAN RX path decodes trace
  responses inline (`rx_loop`, `workers.v`); and project rebuilding loads and classifies
  manifests (`rebuild_from_proj`, `app.v`). Those are core responsibilities that happen to speak an optional module's
  types, so no amount of moving *panels* dislodges them. They go behind a callback the
  optional panel registers, or into the telemetry-owned file — decided as part of this item,
  because it is what determines whether `core must not import telem` is achievable at all.
  Deliberately **not** urgent: it touches the one file every in-flight branch also touches, so
  it wants a quiet moment with nothing else open, not a slot between features. It is also the
  **lever for the tiering below** — panels cannot be separated while they all live in one file.
- 🧭 **Tier the UI: standard tester vs. blobly_emb integration.** Most people who pick this up
  want the ordinary thing — trace, DBC decode, send, generators, simulation, diagnostics,
  scripting, logging. A large part of the GUI is not that: the **Shell**, **flash**, the
  **trace manifest** and swimlane (`tchart.v` — since #123 each is one file to lift), the
  **System** panel and `system.toml` (`panel_system.v`), and the SOME/IP module bindings, plus the `sysview`, `telem` and
  `flash` modules and the `flash` / `trace_dump` CLI tools. All of it speaks protocols and
  config formats that only **blobly_emb** produces, so for anyone without that stack it is
  surface area that cannot do anything — which is why those panels are hidden until
  **View ▸ blobly_emb panels** is ticked.
  The fix is not a build flag (that fragments testing) but two cheaper moves: **discovery** —
  a panel is *promoted* when its artifact is present (a `system.toml` beside the project, a
  manifest on a channel, a bootloader-capable target) rather than being equally prominent
  always; and a **module boundary** —
  the core must not import `sysview`/`telem`/`flash`, so "works without emb" is enforced rather
  than asserted. The **visible** half of this already exists and is the baseline to build on,
  not remaining work: Trace Chart, Flash, Shell and System are grouped under a
  `blobly_emb target` separator in both the View menu and the activity bar
  (`draw_menubar`/`draw_activity_bar`, `panel_misc.v`), and are offered only once
  **View ▸ blobly_emb panels** is ticked (off by default, remembered as `emb_panels` in the
  settings file). One *promotion* also already ships: `load_project` finds a `system.toml` beside
  the project and sets `show_sys = sys_loaded && prefs.emb_panels` (`app.v`), opening the System
  panel by itself where those panels are offered.
  So the remaining promotion work is the manifest and bootloader cases, not all three.
  **Discovery must not gate the entry points that create the thing being discovered.** Two in
  particular are circular: the System panel holds the *only* `system.toml` path input
  (`draw_system`, `panel_system.v`), so hiding it until a `system.toml` is found beside the project leaves no
  way to open one from anywhere else; and the Flash panel is where a running application is
  driven into its bootloader, so hiding it until a bootloader is on the bus means it never
  will be. The project schema stores neither a system path nor a target capability, so a user
  cannot configure their way out either. Promotion may reorder, collapse or de-emphasise —
  it may not be the only route to a panel that is itself the precondition.

## Out of scope

- ⛔ **Automotive Ethernet PHYs** (100BASE-T1, 1000BASE-T1) and **TSN/AVB**. Ethernet here is
  ordinary TCP/UDP sockets; what is automotive is the protocols on top (DoIP, SOME/IP).

---

## Cross-repo: blobly_emb

blobly_net is the **tester**; [blobly_emb](https://github.com/MartenH/blobly_emb) is the **SUT**
(the embedded ECU stack; [how the two meet](docs/blobly_emb_synergies.md)). Wire formats — trace records, SOME/IP datagrams, telemetry, the flashing
protocol — are pinned by **golden vectors on both sides**, so they change together. When emb adds
a wire-visible feature, the matching host support usually lands here in the same period.

---

## Already shipped

- ✅ **The engine from Python** (`pip install blobly`; `python/blobly`,
  [docs/scripting_python.md](docs/scripting_python.md)): a ctypes package over **libblobly**
  (`cmd/libblobly`), the engine built as a shared library with a C ABI stated once in `bb.h`. A
  project comes up in the caller's process as the headless Lua runner brings it up; channels and
  DBC messages complete in a REPL, frames are sent and received directly, messages are encoded
  and decoded by signal name, and `on_message` / `on_timer` / `on_health` with `run()` follow the
  rules of the Lua `run()`. Wheels for Linux x86_64 (manylinux) and Windows x64, published to
  PyPI by the release workflow. Since then it has grown the rest of Lua's surface: UDS over CAN
  and DoIP (DTCs, functional addressing, 0x27 and 0x29), raw ISO-TP, flashing, SOME/IP, J1939,
  NM, LIN, nodes of the system model by name, background senders and a keep-alive, fault
  injection and E2E, replay and recording, and a pytest plugin. VS Code is its console
  ([docs/vscode.md](docs/vscode.md)); there is no console in the GUI, by decision.
- ✅ **J1939 understood, read-side** (#171, `blobly/j1939`, [docs/j1939.md](docs/j1939.md)): the
  trace's name column reads a 29-bit id as PGN / source (and destination) address, BAM and RTS/CTS
  transfers are rejoined into rows of their own (flags `TP`, the whole parameter group as data,
  decoded against the DBC by PGN) with failed transfers said in the Log (twenty per wire per run,
  orphans once), address claims name the nodes, and rest-bus subtraction matches a DECLARED J1939
  message by PGN — the placeholder
  source address in a J1939 DBC's ids had made every frame of the SUT "unknown" and replayed it
  back at itself. Gated PER WIRE by what its databases declare, with the Trace panel's tri-state
  tick as the override, because a 29-bit id alone does not say what protocol it belongs to. No address is claimed;
  a simulated node answers a Request for a group it sends, and the transport protocol is SENT since — a BAM (#619), and an RTS/CTS
  connection both ways (#620: a message to one node sent by a script, a background sender or a
  simulated node, and an RTS answered by a simulated node for its own addresses or by a script for
  the one it names). Composing playback with nodes that react (an RTS aimed at a node
  only the recording has) is the follow-on the issue's thread describes.
- ✅ **Vector (XL family) CAN backend** — `vector:<channel>[@<bitrate>][,silent]` on Windows,
  addressed by APPLICATION channel as Vector Hardware Manager numbers them. `vxlapi64.dll` is
  loaded at runtime and found in the XL Driver Library's own install directory, because it does
  not install onto the search path and we may not redistribute it. Reads the driver's hardware
  configuration (device names, transceivers, serial numbers, configured rates), and `,silent`
  puts the transceiver in ACK-free mode BEFORE the channel goes on the bus — the only ordering
  that is safe against a running vehicle. Hardware-verified on a VN1630A: Channel 1 to Channel 3
  over real transceivers at bus saturation, 43,773 frames sent and received with none malformed.
  CAN-FD too, as its own entry below. `cmd/vectorcheck` brings a channel up and proves it.
  **Done, not automatically checked:** no CI runner has a VN device or may hold `vxlapi64.dll`,
  so the ✅ rests on that one bench run — one adapter, one bitrate, two channels wired together.
  CI compiles and links the backend and asserts its struct sizes at compile time; it never
  opens a channel. [windows_can_hardware.md](docs/windows_can_hardware.md) spells out the limits.
- ✅ **Vector CAN-FD** — `vector:<channel>@<arbitration>/<data>` opens the port at XL interface
  **V4** and configures both phases with `xlCanFdSetConfiguration`; transmit is
  `xlCanTransmitEx`, receive `xlCanReceive`. The data rate in the address is what asks for FD,
  so there is no second flag to contradict it, and `@500000/500000` is FD without a bit-rate
  switch. An FD channel still carries classic frames (`fd` sets EDL, `brs` the switch); a
  classic channel refuses an FD frame rather than truncating it, as before. The protocol and its
  data rate are **pinned by the open ports** exactly as the mode and the nominal rate are
  (-1011/-1012), because the interface version decides the event layout on a port's queue — a
  sibling that disagreed would decode every frame through the wrong struct.
  **Hardware-verified on a VN1630A** (serial 545980, 2026-08-24): Channel 1 to Channel 3, 64-byte
  payloads with BRS at data phases of 2, 4, 5 and **8 Mbit/s**, every byte of every payload
  checked against what was sent — 100% arrived, none malformed, none duplicated, at bus
  saturation. `cmd/vectorcheck --pair A,B --fd [--dbitrate N]` is that run, and
  `--modecheck` proves the four pin cases against the driver. Segment timing is derived
  (`vector_fd_segments`) against an assumed 80 MHz controller clock — the one number here that
  is hardware and not standard, stated because `XLcanFdConf` has no prescaler field and nothing
  in the API reports what it divided. Kvaser and PCAN have it too, below.

- ✅ **CAN-FD on Kvaser** — `kvaser:<ch>@<arb>/<data>`, the data rate in the address asking for FD
  exactly as it does on Vector. `canOpenChannel(canOPEN_CAN_FD)` + `canSetBusParamsFd`, and the
  FD/BRS flags are read back per frame because an FD channel carries classic frames too.
  Bench-verified on a **Kvaser USBcan Pro 5xHS**, connector CH1 to CH2 over real transceivers with
  two 120 Ω terminators: payload lengths 8/12/16/24/32/48/64 bytes at data rates 500k, 1M, 2M,
  4M and 8M, with zero error frames and both controllers error-active throughout. FD arbitration
  is 500k or 1M — the 80% sample-point family, matching the data phase and matching Vector. `cmd/kvasercheck --ladder` is that run, reproducible. A data rate canlib has no
  constant for is refused by name rather than rounded to a neighbour. **Done, not automatically
  checked:** no CI runner has an adapter, so the ✅ rests on that bench; what CI holds is
  `kvaser_names.v` — the address and the two rate maps — which is why they live outside the
  `_windows.v` file.

- ✅ **CAN-FD on PCAN** — `pcan:<channel>@<arb>/<data>`, the data rate in the address asking for
  FD as it does on Vector and Kvaser. This one completes the set: every CAN backend now carries FD.
  PCANBasic takes neither a rate constant nor a segment struct but a **bit-rate string of register
  values** (`f_clock=80000000,nom_brp=1,nom_tseg1=127,…`), so the timing is SOLVED rather than
  looked up — `pcan_fd_bitrate` in `blobly/transport/pcan_names.v`, deliberately outside the
  `_windows.v` file so CI can check the arithmetic on a runner with no adapter. And on an
  FD-initialized channel `CAN_Write` is refused outright (`PCAN_ERROR_ILLOPERATION`), so **every**
  send on such a channel goes through `CAN_WriteFD`, classic frames included. Bench-verified
  cross-vendor, a **PCAN-USB Pro FD** CAN1 against a **Kvaser USBcan Pro 5xHS** CH3 on one
  terminated bus: 18/18 cases in both directions at 1, 2, 4 and 8 Mbit/s. 5 Mbit/s is
  solver-verified only — the Kvaser refuses it (canlib has five fixed FD constants) and the two
  PCAN channels are not wired to each other. **Done, not automatically checked**, for the same
  reason as Kvaser's entry: what CI holds is `pcan_names.v`.

- ✅ **Listen-only at the transceiver, on every vendor backend** — the tick promised "no ACKs" and
  on PCAN and Kvaser stopped only THIS PROCESS transmitting, while the controller acknowledged
  every frame it saw. An ACK is hardware, so not calling send cannot suppress it, and on a bus with
  one other node ours is the difference between that node's frames succeeding and it going
  error-passive: a tester marked listen-only was changing the thing it came to observe. PCAN uses
  `CAN_SetValue` with `PCAN_LISTEN_ONLY`, Kvaser `canSetBusOutputControl(canDRIVER_SILENT)` (which
  canlib takes only while bus-OFF, so the bus is bounced around it), both reading the same
  process-wide table as the send path — asked PER RECEIVE, so a row toggled mid-run reaches the
  controller within one poll rather than at the next Start. The first reconcile always WRITES: the
  mode outlives the handle, and Kvaser's `canClose` does not reset it, so a run that ended while a
  wire was marked left the next opener silent on a row nobody had ticked. Bench-verified with
  `cmd/silentcheck` on a PCAN-USB Pro FD and a Kvaser USBcan Pro 5xHS, four pairings including
  cross-vendor and 500k/2M CAN-FD: the silenced node drives the talker to error-passive while still
  hearing every retransmission, and lifting the mark restores it without reopening anything. Vector
  is the one backend that cannot follow a mid-run toggle — an XL channel's mode is fixed by the
  ports open on it, which is why `,silent` lives in its address and a clash is refused rather than
  reconciled.

**Buses & transport**
- ✅ **SocketCAN** (Linux) — `vcan0` virtual and real adapters
- ✅ **PEAK PCAN**, ✅ **Kvaser** and ✅ **Vector XL** (Windows) — vendor DLLs at runtime, all three
  hardware-verified
- ✅ **CANsub** (CSS Electronics) — the one hardware backend that is neither a vendor DLL nor
  platform-gated: a USB network adapter over REST + WebSocket, HW-verified classic and FD
- ✅ Software buses — in-process (`inproc:`) and localhost UDP multicast (`udp:`) — driver-free
  tests and demos
- ✅ **CAN bridge** (#451, #587) — `bridge:<name>/<channel>`, another host's CAN interfaces over one
  TCP connection (`cmd/canbridge` dials in); the Windows build starts it in a WSL distribution from
  the Discover dialog and reaches its `vcan`s, and a bridge on the LAN dials in to a listener
  set by `BLOBLY_BRIDGE_LISTEN` ([docs/wsl_bridge.md](docs/wsl_bridge.md); the wire format is
  public, [docs/bridge_protocol.md](docs/bridge_protocol.md))
- ✅ **Receive timestamps** (#149 steps 1, 2 and 4) — a frame carries its receive time and the
  clock that read it (`blobly/timebase`), and the trace places each row by it; the vendor
  backends' stamps (step 3) are what is left
- ✅ **Releases** — `v0.1.0` cut 2026-08-21; `release.yml` proves tag = `v.mod` and the tagged
  commit is on `main`, `windows.yml` publishes only behind that guard. **No vendor CAN library
  ships, ever** — `vxlapi64.dll`, `PCANBasic.dll`, `canlib32.dll` are the user's to install
  with the vendor's driver, and the Vector XL terms forbid redistributing theirs; only the
  mingw runtime DLLs are ours. The bundle payload list lives once, in `scripts/stage_bundle.sh`

**CAN & databases**
- ✅ Live trace, send panel, signal decode
- ✅ **DBC** parse/decode/encode (`candb`), incl. multiplexing and value tables
- ✅ **DBC editor** — forms, bit-matrix grid, live-loop save, read-only while running, and a
  **canonical writer** so a save/load cycle never drifts a file (git diffs show real changes only)
- ✅ **AUTOSAR ARXML** (#272, #461) — read natively into the same `Database`, one per CAN cluster,
  several files merged as one system through the vendored arxmodel — a set named on the command
  line, by a model file (`.arxmodel.toml`) or by an ExtractEditor project (`.e3proj`); **Import ARXML…** makes a
  project's channels from one (#439); `cmd/arxml2dbc` exports a DBC plus an `ecu.toml` fragment
- ✅ **AUTOSAR E2E Profile 1** (#271) — stamped and verified as specified, declared in the DBC
  (`E2E*` attributes, [docs/dbc_attributes.md](docs/dbc_attributes.md)) or by a node's
  `protect:`/`verify:`; Lua's `e2e.p01_crc` / `e2e.p01_protect` for frames a script builds
- ✅ **AUTOSAR E2E Profile 5** (#616) — the 16-bit CRC and 8-bit counter CAN-FD payloads carry,
  the same ways (`"P05"`, `autosar_p05`, ARXML `PROFILE_05` from its `OFFSET`); `e2e.p05_crc` /
  `e2e.p05_protect` in Lua, Python and the C ABI

**Diagnostics**
- ✅ **ISO-TP** (ISO 15765-2) · ✅ **UDS client** · ✅ **DoIP** (ISO 13400 — UDS over TCP)
- ✅ **UDS client, complete enough to test with** — a response must answer its request, P2/P2*
  timing, 0x11/0x14/0x28/0x85, 0x31/0x2F/0x23/0x3D, **0x29 authentication** and
  suppress-positive-response, DTCs as a model with snapshots and
  extended data (0x19 01/02/0A/03/04/06), and **functional addressing** on CAN and DoIP
- ✅ **Diagnostics panel** — one held connection per target with tester-present, a request log
  that **Copy as Lua** turns into a script, DTC and DID tabs named from a blobly_emb `ecu.toml`,
  writes behind a stated plan, and security-access Unlock / Lock
  ([docs/security_access.md](docs/security_access.md))
- ✅ **Described simulated servers** — a simulated node addressed like a node of the project's
  `system.toml` answers as its `ecu.toml` describes it (DIDs, gates, services, 0x27 levels or 0x29
  authentication, DTCs)
- ✅ **DoIP discovery on the local segment** — `doip.identify` (every answer to one request, with
  the address to dial) and Configure → **Discover…** adding what answers as channels; a client
  can be retargeted to a node behind a DoIP gateway
- ✅ **Flashing** — `cmd/flash`, the GUI Flash panel, Lua's and Python's `flash.program` and the
  C ABI's `bb_flash_program`; UDS firmware
  download against a blobly_emb bootloader, with **0x29 challenge/response** auth (retired 0x27
  seed/key)
- ✅ **Diagnostic nodes from ODX / PDX** (#659, #688) — a CAN node named by its ODX description,
  its DIDs read and written with their scaled values and its DTCs by name
  ([docs/odx.md](docs/odx.md))

**Ethernet services**
- ✅ **SOME/IP** — 16-byte header codec, envelope validation, golden vectors, an **RPC client**
  (with the eth shell in the GUI) cross-checked against blobly_emb by an oracle, and a **passive
  listener** (Lua `someip.listen`: any port or multicast group, header-decoded, payload raw) — also
  as a **`someip` channel** in a project, so the GUI trace shows the stream, with the events a
  blobly_emb `system.toml` declares decoded by name (sender, receivers, values, rate, E2E) — and
  `someip.send` / `someip.call` from Lua, Python and the C ABI, which send from a port and hear
  that port.
  What the tester does and does not do on SOME/IP is fixed in
  [`docs/ethernet_architecture.md`](docs/ethernet_architecture.md)

**Simulation, logs & replay**
- ✅ Simulated ECUs (`sim`) — tests need no hardware; a rest bus from the database alone
  ([docs/rest_bus.md](docs/rest_bus.md))
- ✅ `candump -l` logs · ✅ native **ASAM MDF4** (`.mf4`) reader
- ✅ **Replay** — end to end since #111/#113 (this line said "nothing drives it" long after that
  stopped being true): replay channels play on Start, every bus of one recording shares one
  clock, and the **Replay panel** is the live transport surface (pause / seek / speed / loop,
  position-preserving via `player.set_speed`)
- ✅ **Streaming replay** (#172) — a recording that does not fit in memory: an `.mf4` from
  `BLOBLY_MF4_STREAM_MB` (64 MiB) up, and a candump `.log` from `BLOBLY_LOG_STREAM_MB` (#571), is
  read a chunk at a time by a reader thread (`mf4.Stream`, `canlog.LineStream`, `player.Chunker`), held to the in-memory playback by golden tests, in the GUI,
  `cmd/restbus`, Lua, the C ABI and Python ([docs/streaming_replay.md](docs/streaming_replay.md))
- ✅ **Rest bus from a recording** (#98) — the ECU under test subtracted by DBC sender
  (`replay.exclude`), several recorded buses of one `.mf4` mapped onto several live channels
  from one clock (`replay.bus`), the Scan-recording dialog to pick both; `cmd/restbus` headless

**Observability**
- ✅ **`Bus.diagnostics()`** (#213) — dropped, controller-error and undecodable counts beside
  health on every backend, a chip on the Buses row, narrated by the Log, printed by the
  headless runner at close
- ✅ **Fault ladder on a wire nobody reads** (#142) — a generator's target wire reports its
  controller state, asked on the transmit tap already open
- ✅ **Performance panel** — each frame's work and the garbage collector, for a stutter
- ✅ **Network Management panel** (#550) — who reports in on each CAN NM cluster and who keeps the
  network awake; simulated nodes announce their NM PDU, and a script releases and requests the
  network (#655, [docs/nm.md](docs/nm.md))
- ✅ **Trace chart** — handler/thread swimlanes, derived idle lane, execution-vs-response bars,
  preemption cut-links, per-core lanes, RTOS priority labels, multi-block dump
- ✅ **Cross-core time correlation** — a satellite core's block carries its measured clock offset
  and the error bound, so a multi-core swimlane is one timeline instead of several
- ✅ **System panel** (`sysview`) — read-only view of a blobly_emb `system.toml` + node
  `ecu.toml`s: communication matrix, node identities, per-bus id allocation with collisions
- ✅ **Shell panel** — interactive console to the target over CAN

**Platform**
- ✅ **Dear ImGui + ImPlot** GUI · ✅ Windows build + CI (MSYS2 UCRT64)
- ✅ **macOS (Apple Silicon)** (#585) — the GUI and the driver-free transports (`inproc:`, `udp:`,
  `bridge:`, `cansub:`) build and run; no CI runner and no release bundle
- ✅ **V3 toolchain** — one pinned V for this repo and blobly_emb; the engine's modules live in
  `blobly/` and are imported as `blobly.<name>` (#447)
- ✅ **Lua scripting** — test framework, headless runner for CI, Script panel in the GUI
- ✅ `.blobnet` project files

Kept last: this is where the roadmap ends, not where it starts.
