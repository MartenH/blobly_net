# CAN hardware on Windows

Windows has no OS-level CAN standard, so each vendor is its own backend. This is what
Blobly Net supports there, how it is addressed, and how far the support has actually been
verified. (On Linux the kernel owns the adapter and everything is SocketCAN — see
[can_hardware.md](can_hardware.md).)

The bench tools this page names — `vectorcheck`, `kvasercheck`, `silentcheck`, `crosscheck` and
`can_smoke` — are **not in the release bundle**: they are built from a source checkout
([command-line tools](building.md#command-line-tools-source-checkout-only)). With the bundle alone, the Discover dialog lists the adapters and
assigns Vector channels, and a channel's Buses row shows its state.

## What is supported

| vendor | interface string | library | status |
|---|---|---|---|
| **PEAK PCAN** | `pcan:PCAN_USBBUS1@500000` | `PCANBasic.dll` | ✅ verified on hardware |
| **Kvaser** | `kvaser:0@500000` | `canlib32.dll` | ✅ verified on hardware |
| **Vector XL** | `vector:1@500000` | `vxlapi64.dll` | ✅ verified on hardware |
| **CANsub** (CSS Electronics) | `cansub:<device-id>/1@500000` — Discover finds the id by mDNS (#235) | none — REST + WebSocket, the same code on Linux | ✅ verified on hardware |
| slcan (USB-serial) | `slcan:COM5@500000` | none — serial | ❌ not implemented |

**CAN-FD on all four** — Vector, Kvaser, PCAN (since #217) and CANsub. In every one the data rate
in the address is what asks for it (`vector:1@500000/2000000`), so nothing else can contradict it.
A *classic* channel refuses an FD frame rather than truncating: the channel decides, not the frame,
because a handle opened classic would put a classic frame on the wire and report success.

Software buses (`inproc:`, `udp:`) work on Windows exactly as on Linux and need no driver.

## Backend parity — what "finished" means

A backend is finished when every row below is a ✅, or an ❌ that is a **property of the driver**
rather than work not done — stated, with the reason.

That distinction is the whole point, and the table is unreadable without it. An ❌ of the second
kind is a decision somebody made and can defend; an ❌ of the first is a job nobody has done yet,
and it blocks. **Every ❌ in the table today is the first kind**, which is why the list under it
says none of the four is finished — `Hardware timestamps` is unbuilt on three of them. "Leave it as
done" is then a fact somebody can check rather than a feeling.

| | PCAN | Kvaser | Vector | CANsub |
|---|---|---|---|---|
| Classic CAN | ✅ | ✅ | ✅ | ✅ |
| CAN-FD | ✅ #217 | ✅ #200 | ✅ | ✅ cross-vendor to Kvaser CH1 at 500k/2M, 2026-08-27 |
| Refuses FD on a classic channel | ✅ | ✅ | ✅ | ✅ |
| Bus health (fault ladder) | ✅ | ✅ | ✅ | ✅ |
| Listen-only **at the transceiver** | ✅ #219 | ✅ #219 | ✅ `,silent` | ✅ PHY |
| Listen-only follows a **mid-run** toggle | ✅ | ✅ | ❌ pinned by the ports | ❌ the device refuses a PHY PUT on a live channel (measured) |
| Idle wire (transmit taps only) costs the driver almost nothing | ✅ #224 (measured: ~520 reads in a handle's first, attentive second, then 5 reads/5 s — one zero-timeout drain a second; ~520/s once a handle receives) | ✅ own handles, no hub | ✅ own ports | n/a — its reader is a channel wait, not a driver call |
| Discover | ✅ | ✅ | ✅ + assignment | ✅ mDNS (#235; bench-verified from Linux/WSL, the Windows half type-checked only) |
| Honours project timing / sample point | refuses a point it cannot place (fixed BTR classic, 80% FD); `timing{}` not read | ❌ ignored | ✅ `sample_point` / `data_sample_point` on FD; classic through `xlCanSetChannelParams`, not yet bench-verified (the check is under *Interface strings*); `timing{}` not read | refuses non-default |
| Hardware timestamps | ❌ | ❌ | ✅ #149: the device's receive time (`timeStamp`, `timeStampSync` on FD), one domain per device and protocol (`vector-hw:<type>:<index>/fd` or `/classic`); measured on a VN1630A, a second port's stamps identical to the first's to the nanosecond | ❌ |
| Bench record below | ✅ | ✅ | ✅ | ✅ |
| A monitor reads its own health | ✅ | ✅ | ✅ | ✅ from the receive counter (#241): the firmware starts every channel at **TEC 129 / error-passive** with nothing on the wire — measured alone and even opened listen-only — and a node that never transmits cannot lower that counter, so `state` alone painted a healthy monitor errP for the life of the run |
| Own sends do not come back as RX | ✅ one handle per channel | ✅ claimed by `wiretap` (#255): canlib delivers one handle's writes to every other handle on the channel, and the app opens several per wire — each cyclic frame showed twice, TX then RX 0.5 ms later, until `echoes_own_sends` named Kvaser. The echo is left ON at the driver: it is also how another process's frames on this channel, and canlib's virtual channels, reach us | ✅ the shim drops the transmitting port's confirmation; the other ports' copies are claimed by `wiretap` | ✅ the echo says it is one, and is claimed |
| A monitor's health is its OWN counters | ✅ | ✅ (measured #239: a Kvaser at 250 k under 500 k traffic receives nothing and stays `ok`; the unacknowledged *transmitter* climbs to warning) | ✅ | ✅ |
| First contact after a pause | n/a | n/a | n/a | one cold mDNS lookup, **2.7 s** on Windows (measured; the request itself is 0.11 s, and the OS forgets the answer within a minute). Resolved once per process and dialled by address since #240, so a run pays it once instead of per connection |

**The gaps that stop any of them being called finished**, in the order they matter:

1. **Kvaser project timing.** `sample_point` and `timing{}` are ignored *silently*, which is the
   failure mode this repo refuses elsewhere. Honour it or refuse it as CANsub does.
2. **Hardware timestamps** (#149, step 3) — `transport.CanFrame` carries one (`hw_ns` /
   `hw_domain`); SocketCAN and Vector fill it. PCAN passes `NULL` where a `TPCANTimestamp*`
   goes, Kvaser's `canReadWait` time is not read, CANsub decodes a synchronised device stamp and
   drops it.

*Listen-only at the transceiver used to head this list and was closed by #219.* The one row where
the four still differ is whether the mode follows a **mid-run** toggle: PCAN and Kvaser
reconfigure the controller when a row is ticked while a run is going; Vector cannot — an XL
channel's mode is fixed by the ports open on it, which is why `,silent` is part of the address
there and a clash is *refused* rather than reconciled (`pinned.v`) — and **neither can CANsub**:
the device answers the identical PHY PUT with 200 when nothing holds the channel and **500 while
any client holds its WebSocket** (measured with curl on a CANsub.4, 02.04.00). Both apply the mark
at the next Start. They differ in what they *say* meanwhile: CANsub records the refusal as a
declared fault, so its Buses row shows NOT SILENT and `silentcheck` reports phases 2 and 5 as not
applicable in the device's own words; **Vector records nothing yet**, so a Vector listener fails
those phases outright — a known gap in reporting, not in behaviour. Properties of the drivers, not
gaps to close.

Closed since: #208 (the vendor send paths ask the shared frame rules in `frame_rules.v`), #211 (`shared_open` held a process-wide lock across I/O; it now reserves the wire and opens
outside it), #212 (a second open subscribes rather than competing for frames), #213 (a backend can
now report what is neither a frame nor a health rung — `Bus.diagnostics()`).

### What "verified" means here

By hand, on one bench, on the date given — **not** by CI. Nothing in CI opens a CAN channel;
no runner has an adapter, and for Vector no runner may even hold `vxlapi64.dll`, which cannot
be redistributed. The Windows job proves the code **compiles and links**: enough to catch a
signature that drifted, not enough to catch a bitrate that never reaches the transceiver.

- **PCAN CAN-FD + Kvaser, 2026-08-27** — cross-vendor on one bus: Kvaser USBcan Pro 5xHS connector
  **CH3** (`kvaser:2`) ↔ **PCAN-USB Pro FD** channel 1 (`pcan:PCAN_USBBUS1`), arbitration 500
  kbit/s, every payload verified byte for byte against what was sent. Classic **and** FD with BRS,
  both directions, at data phases **1, 2, 4 and 8 Mbit/s** — 18/18 legs at each. Run with
  `crosscheck kvaser:2@500000/<d> pcan:PCAN_USBBUS1@500000/<d> --fd` (the two addresses are
  positional).

  Two things the bench decided that reading could not. **CAN_Write is refused outright on an
  FD-initialised channel** (`PCAN_ERROR_ILLOPERATION`, 0x8000000) — so a *classic* frame on an FD
  channel has to go out through `CAN_WriteFD` with the FD flag clear. Every FD leg passed while
  every classic leg failed, which is what pointed at it. And **5 Mbit/s is refused by the Kvaser,
  not by PCAN**: canlib exposes a fixed set of FD constants and 5M is not among them, while PCAN's
  timing is solved from the clock and handles any rate that divides it. 5 Mbit/s on PCAN is
  therefore solver-verified but **not** wire-verified — the two PCAN channels on this bench are not
  wired to each other, so there is no partner for it.

- **PCAN + Kvaser, 2026-06-18** — cross-vendor on one 500 kbit/s bus (Kvaser Leaf Light v2 ↔
  PCAN-USB Pro FD): Kvaser TX `0x123#DEADBEEF` → PCAN RX byte-identical, and PCAN TX
  `0x456#CAFE` → Kvaser RX, via `cmd/can_smoke`. Two vendor stacks agreeing on the wire is
  itself the oracle.
- **Vector, 2026-08-19** — VN1630A (serial 545980), Channel 1 → Channel 3 over real
  transceivers (CANpiggy 1057Gcap → on-board 1051cap) at 500 kbit/s: **43,773 frames sent and
  received, none malformed**, sequence-checked end to end. That is ~4,400 frames/s, a
  saturated wire for eight data bytes — 111 bits per frame caps 500 kbit/s at ~4,504/s.
  One adapter, one bitrate, two channels of one device wired to each other; not a vehicle bus.

The **ABI is the exception**: `_Static_assert`s in `vector_shim.h` (and two in
`vector_windows.v`) pin every struct size and offset used by
the Vector backend, and those are compile-time, so the mingw job checks them on every push.
`vxlapi.h` (25.20.14) was read for each typedef and signature — `XLstatus` is `short`,
`XLportHandle` is `long` (32-bit here), `XLevent` is 48 bytes, `XLchannelConfig` 227,
`XLdriverConfig` 14576 — but the header is **not** included at build time, because we cannot
depend on a library we may not redistribute.

## Interface strings

```
pcan:PCAN_USBBUS1      # PEAK channel handle name (or pcan:usb1)
kvaser:0               # Kvaser channel number
kvaser:5               # a Kvaser SOFTWARE virtual channel (no hardware needed). Its NUMBER
                       # depends on the machine -- canlib numbers virtual channels alongside
                       # physical ones -- so read it off `kvasercheck --list`, which marks them.
vector:1               # Vector APPLICATION channel, as Vector Hardware Manager numbers them
vector:1@250000        # …at 250 kbit/s
vector:1@500000,silent # …listen-only: the transceiver never acknowledges
```

A channel added through Discover starts **normal** — able to transmit and acknowledge — since
2026-08-29; it started listen-only before that, on the argument that the 500 kbit/s default is a
guess and a node joining a live bus at the wrong bitrate floods error frames. That argument still
holds on a live vehicle: tick **listen-only** on the row before Start there. There is no Vector
software-virtual bus in Blobly Net — use `inproc:` for driver-free
work. (Vector's own virtual channels exist and `cmd/vectorcheck --selftest` uses them.)

A project `Channel` carries `bitrate`, `fd`, `data_bitrate`, `sample_point`,
`data_sample_point`, `timing{brp,tseg1,tseg2,sjw}` and `listen_only`. The rates and listen-only
reach every backend's init call (PCAN's classic rates through its fixed `TPCANBaudrate` codes, its
FD ones solved into a bit-timing string); a sample point reaches Vector only — PCAN and CANsub
refuse one they cannot place, Kvaser ignores it — and `timing{}` is read by none yet.

**A sample point on Vector** (#621). `sample_point` (and, for a CAN-FD data phase,
`data_sample_point`, schema v13; unset it is `sample_point`) reaches the address as
`,sp=<percent>` / `,dsp=<percent>` — options like `,silent`, so the wire's identity ignores them:
`vector:1@500000/2000000,sp=75,dsp=70`. `transport.vector_phase_timing` solves each FD phase on the
80 MHz clock: the division of the bit whose realised point is nearest the one asked (a tie to the
finer), refused by name when that is more than 2 points away (PCAN's allowance) — 76% at an
8 Mbit/s data phase, which has ten quanta a bit, is refused, naming 80%. FD hands the segments to
`xlCanFdSetConfiguration` as before; a classic channel with a sample point is configured through
`xlCanSetChannelParams` (without one, `xlCanSetChannelBitrate` and the driver's own timing, as
before), whose `XLchipParams` is the SJA1000-style timing of a 16 MHz clock (python-can fills it
only for that clock): so a classic sample point is solved on 16 MHz within those registers —
prescaler 1..64, tseg1 1..16, tseg2 1..8, sjw 1..4 — and its rate must divide that clock (500k at
75% is 16 quanta, 11/4/4; 10 kbit/s samples at 68% and nowhere else). That clock is python-can's
reading, not yet measured here: the bench check below is what confirms it. Unset, an FD phase samples where it always did
(~80%). The ports pin the segments like the rates (`-1014`, `wire_pin_clash`), two rows on one
wire that ask for different points are refused from the file (`destination_conflicts`), and a
point typed into the address field instead of the row's keys is refused. Bench check:
`vectorcheck --pair 0,2 --fd --dbitrate 2000000 --sp 75 --dsp 70 --verbose` (the segments are in
the `xlCanFdSetConfiguration` line) and `vectorcheck --pair 0,2 --sp 87.5 --verbose`
(`xlCanSetChannelParams`).

## Why a backend per vendor

On **Linux**, CAN is an OS service: SocketCAN lives in the kernel behind one standard API
(`AF_CAN`), which is why `blobly/transport/socketcan_linux.v` is thin. On **Windows** a vendor's
driver package makes the device work and ships the vendor's user-mode DLL, but each exposes
its own proprietary API.

| | Linux | Windows |
|---|---|---|
| CAN API | one kernel standard (`AF_CAN`) | none — per-vendor DLLs |
| What the user installs | (kernel has it) | vendor driver package |
| What Blobly Net needs | one SocketCAN backend | one backend **per vendor** |

## The seam

Callers depend only on `transport.Bus` (`send`/`recv`/`close`) and `transport.open(iface) !Bus`.
The dispatcher is per-OS: `open_linux.v` handles `inproc:` / `udp:` / `bridge:` / `cansub:` / SocketCAN;
`open_windows.v` handles `inproc:` / `udp:` / `bridge:` / `pcan:` / `kvaser:` / `vector:` / `cansub:` and
errors otherwise; `open_macos.v` handles `inproc:` / `udp:` / `bridge:` / `cansub:`. Each DLL backend is one `blobly/transport/<vendor>_windows.v` file — V gates it to
Windows by the `_windows.v` suffix, as with `socketcan_linux.v` — so a new vendor is additive
and never compiles off-Windows. CANsub is the exception: HTTP and WebSocket, not a DLL, so it
is one `cansub.v` that compiles on every platform.

## No SDK, no MSVC: the DLL is loaded at runtime

Each backend declares the function prototypes it needs from the vendor's documented ABI and
resolves them with `LoadLibraryW`/`GetProcAddress` through a small `*_shim.h`. So:

- no import `.lib`, so mingw/MSYS2 is enough and MSVC is never required;
- nothing of the vendor's is redistributed — the user installs the driver, we bind to it if
  present and give a clean error if not;
- all three vendor APIs are plain C, so there is no C++ ABI to match.

## Per-vendor notes

Each vendor's API, and then **what it does that you would not predict** — the things that cost a
bench day and are invisible in the header file.

Two rules keep this section from rotting, because a stale quirk is worse than an undocumented one:

- **Every quirk names what enforces it** — the function, the test, or the bench command. If the
  claim here and the code disagree, the pointer is how you find out which is wrong.
- **Measured, not inferred.** Where a claim came from an experiment, the experiment is named. A
  driver's documentation is not evidence about that driver's behaviour; several of the entries
  below contradict it.

The code comments stay where they are and say something different: they justify a local decision
to whoever is editing that line. This is the index.

**PCAN (PEAK)** — `PCANBasic.dll`; nine calls in the backend (`CAN_Initialize`/`CAN_InitializeFD`,
`CAN_Uninitialize`, `CAN_Read`/`CAN_ReadFD`, `CAN_Write`/`CAN_WriteFD`, `CAN_GetStatus`,
`CAN_SetValue`) plus `CAN_GetValue` in the optional discovery shim. Frames are
`TPCANMsg{ID u32; MSGTYPE u8; LEN u8; DATA [8]u8}`, with extended carried in the
MSGTYPE flags. The free driver has no software virtual channel, so testing needs the adapter.

Quirks, all of them found by trying:

| what it does | why it matters | enforced by |
|---|---|---|
| **`CAN_Write` is REFUSED on an FD-initialised channel** (`PCAN_ERROR_ILLOPERATION`, `0x8000000`) | every send on such a channel must go through `CAN_WriteFD`, *classic frames included*, with the FD flag clear. Found when every FD leg of the bench passed and every classic one failed | `pcan_windows.v` `send` |
| **`TPCANMsgFD.DLC` is a DLC code where `TPCANMsg.LEN` is a byte count** | reading one as the other turns a 12-byte frame into 12 bytes of a 24-byte payload, silently | `fd_dlc_for` / `fd_len_for`, `transport.v` |
| **The status word is a bit field with the fault ladder ORed in** — on reads *and* writes | `st != 0` treats a degraded-but-working wire as a failure. And the two sides must disagree about one rung: `BUSOFF` is a write failure and not a read failure | `pcan_read_verdict`, `pcan_write_verdict`, `health.v` |
| **`CAN_InitializeFD` takes a bit-rate STRING of register values**, not a rate constant | the timing is *solved* against an 80 MHz clock rather than looked up, so any rate that divides is available — where canlib offers five | `pcan_fd_bitrate`, `pcan_names.v` |
| **The classic rates are a fixed BTR table whose sample points differ**: 1 Mbit/s samples at **75%**, 800k at 80%, 125k–500k at **87.5%**, 10k–100k at 85% | one sample-point rule cannot cover both modes. Applying the FD default to a classic row refused what the channel actually does and accepted what it does not | `pcan_classic_sample_point`, pinned for all nine codes in `pcan_names_test.v` |
| **`PCAN_LISTEN_ONLY` can be set on a channel that is NOT yet initialized, and survives `CAN_Initialize`** | so a listen-only channel is never bus-on in the wrong mode, not even for an instant. **Measured** by setting it before init and reading it back after — `PCAN_ERROR_OK` alone proves nothing, since an accepted-and-discarded value looks identical | `open_pcan` |
| **`CAN_Uninitialize` RESETS the mode** | the opposite of Kvaser, and the record of what a wire was told must be dropped when it happens or it outlives the state it describes | `PcanBus.close` → `forget_wire_silence` |
| **One `CAN_Initialize` per channel per process** | the app opens each wire several times per Start, so `pcan:` opens share one raw reader through a sequence-ring hub | `shared.v` |
| **`XMTFULL` / `QXMTFULL` mean "no room", not "failed"** | a dense replay meets a full queue constantly by construction; treating it as terminal puts holes in the replay exactly where the recording was busiest | `busy_error` / `is_backpressure`, `vendor_spec.v` |

**Kvaser (CANlib)** — `canlib32.dll` (`canInitializeLibrary`, `canOpenChannel`,
`canSetBusParams`, `canBusOn`, `canWrite`, `canReadWait`, `canBusOff`, `canClose`).
`canSetBusParams` takes bitrate plus segment timing, so `timing{}` would map straight onto it —
it is not passed yet (the first gap above).
**Software virtual channels** exercise the backend with no bus at all. They are ordinary canlib
channel numbers — on a bench with a 5-channel adapter fitted they are 5 and 6, on a machine with
no Kvaser hardware they are 0 and 1 — so `kvasercheck --list` is what tells you which. (`kvaser:virtual0`
was once documented here and never worked as advertised: it parsed as channel 0, which is physical
wherever an adapter is present.)

Quirks. The first one is the worst thing in this file, and everything under it follows from it:

| what it does | why it matters | enforced by |
|---|---|---|
| **`canSetBusOutputControl` is obeyed ONLY through the handle holding the channel's initialisation access** — canlib's first opener. Asked through any other handle it **returns success and does nothing** | there is no way to tell an ignored call from an applied one, so *no return value in this path can be trusted*. A wire with several handles open reported itself silenced and went on acknowledging every frame. **Measured both ways**: through the first handle it takes effect, through any later one it does not, with every handle bus-off in both cases — so it is about WHICH handle, not about bus state | the mode is applied through **every** handle and **all** must succeed: `ct_kvaser_set_silent_all` over the handles `kvaser_handles` returns; `silentcheck --handles` is the bench that sees it |
| **`canClose` does NOT reset the driver mode** | the opposite of PCAN. A run that ends while a wire is marked leaves the *next* process opening a channel that is already silent, with no mark to say so | the applied-mode table is empty at process start, so a wire's first attempt always reaches the driver: `silence.v` |
| **Bus-off is a precondition for the mode call** — and, per the first row, a call that is not accepted can still return success | discarding a `canBusOff` error and asking anyway is a third route to caching a mode the controller never took | every handle must reach bus-off or the call fails, restoring bus-on first: `ct_kvaser_set_silent_all` |
| **canlib has five fixed CAN-FD data-rate constants** | a rate without one is refused by name rather than rounded to a neighbour — which is why the bench proves 1/2/4/8 Mbit/s and 5 Mbit/s is solver-verified only | `kvaser_fd_data_code`, `kvaser_names.v` |
| **FD arbitration must come from the 80% sample-point family** | canlib's *classic* constants sample at 62.5%, and a loopback bench cannot tell the difference — both ends are wrong together | `kvaser_fd_arb_code` |
| **`canWrite` takes a BYTE COUNT for FD**, where PCAN takes a DLC code | the two vendors differ on the same argument | `ct_kvaser_write_fd` |
| **`canERR_TXBUFOFL` means "no room", not "failed"** | as PCAN's queue-full does | `kvaser_err_txbufofl` → `busy_error` |
| **A second open is a second SUBSCRIBER**, with its own receive queue | so `kvaser:` is deliberately NOT routed through the shared sequence-ring hub that `pcan:` needs — sharing it would hand every reader one bus and lose frames (#212) | `open_windows.v`; the handle registry coordinates only the *mode*, not the handles |

**Vector (XL Driver Library)** — `vxlapi64.dll`, the most verbose of the three DLL backends
(`xlOpenDriver`, `xlGetApplConfig`, `xlGetChannelMask`, `xlOpenPort`, `xlCanSetChannelBitrate`,
`xlCanSetChannelOutput`, `xlActivateChannel`, `xlCanTransmit`, `xlReceive`, `xlClosePort`,
`xlCloseDriver`). Several things are specific to it:

- **Addressed by application channel**, because that is what `xlGetApplConfig` and
  `xlGetChannelMask` take and what Vector Hardware Manager numbers. `vector:1` is the channel
  the operator sees in that dialog.
- **An application channel is not a physical channel**, and the dialog will let two of them
  point at one piece of hardware. To this app those are two wires — `destination_key` resolves
  the application channel and nothing else — and to the driver they are one, which means the
  rate check, the listen-only check, the one-monitor rule, the transmit lock and the pin guard
  each reason about half a wire. Refused at Start rather than run that way (#167): a project
  whose enabled rows resolve to one physical channel under two different names is told so and
  does not start. `cmd/vectorcheck --list` prints the assignment triple beside each channel and
  warns if two share one, so the configuration can be seen before a project is written against
  it. Nothing without the XL driver can answer the question, and there the check says nothing at
  all rather than guessing.
- **`vxlapi64.dll` is a separate download from the hardware drivers** and does not install
  onto the search path: its installer puts it under
  `C:\Users\Public\Documents\Vector\XL Driver Library <version>\bin`. The loader tries the
  bare name first, then that directory. A bench can have a healthy VN device and Vector
  Hardware Manager installed with no XL library present at all.
- **Each port has its own receive queue, and only its own reads empty it** — Vector is not
  behind the shared reader, so a script that pauses reading leaves its frames there. A port asks
  for the most the XL API allows (`vector_rx_queue`, `vector_names.v`: 32768 events classic,
  524288 bytes CAN-FD, about 16 s of a 2000 frame/s bus classic and, at the 128 bytes a
  maximum-size FD event takes, about 2 s on FD); a driver that refuses that size is opened at
  256 events / 64 KiB and says so in the Log line announcing the row (and once on stderr, for a
  console host). An overflow is still counted: the event after the loss carries the
  queue-overflow bit in its header (`XL_EVENT_FLAG_OVERRUN` in a classic event's `flags`,
  `XL_CAN_QUEUE_OVERFLOW` in an FD event's `flagsChip`), and a classic message the driver or
  controller overran before carries `XL_CAN_MSG_FLAG_OVERRUN`; `diagnostics().dropped` counts
  those events — overruns, not frames, since the driver does not say how many were lost.
- **`,silent` reaches the transceiver** — ACK-free output is set *before* the channel is
  activated, the only ordering that is safe against a running vehicle. A project's
  `listen_only:` is translated to it, and `cmd/vectorcheck --channel N` defaults to silent.
  Every vendor backend reaches the transceiver now (PCAN and Kvaser since #219), so what is
  left that is specific to Vector is the *ordering*: the mode is part of the address and fixed
  before the port opens, which is also why Vector alone cannot follow a mid-run toggle. What
  happens everywhere, since #117, is the software half — `transport.open` hands back a bus that
  refuses to send on a silenced wire, so no emitter can route around it. Two tiers, and the
  tooltip states both.
- **An open port PINS the channel** — its mode, its bitrate, and (since CAN-FD) its PROTOCOL and
  data phase, and where it samples (#621). A second port asking for the other mode is refused
  (`-1004`), a second bitrate likewise (`-1005`), classic-versus-FD `-1011`, a second data rate
  `-1012` and other bit-timing segments `-1014`; no software
  policy can talk the driver out of any of them: the configuration belongs to the ports, not to
  the project. The protocol is the strictest of the four, because it is not merely a setting —
  the XL interface version a port is opened with (V3 classic, V4 FD) decides the layout of the
  events on that port's receive queue, so a sibling that disagreed would decode every frame
  through the wrong struct rather than simply running at the wrong speed. Not quite "until the last port closes", and the exception is worse rather than
  better — initialisation access belongs to one PORT, so when that port closes while siblings
  stay open XL releases it, and the next port to win it reconfigures the channel under those
  siblings, which go on running against a mode they never asked for. This is why the front ends ask
  `transport.wire_pin_clash` before they open anything (`blobly/transport/pinned.v`), and it
  is the one rule here a disabled channel can still break — a disabled row keeps its transmit
  taps open on purpose, so its ports go on holding a channel the project no longer mentions
  (issue #165).

**CANsub (CSS Electronics)** — the one hardware backend that is neither a vendor DLL nor
platform-gated: it enumerates as a USB **network** adapter, so no driver lists it — Discover finds
it by an mDNS browse for `_cansub._tcp` (#235) — and the same code reaches it from Linux and
Windows. Configuration is REST, frames are HDLC over
one WebSocket per channel, and the vendor's 20 published test vectors are pinned in
`cansub_codec_test.v` — which is what lets CI cover a format no runner has hardware for.

| what it does | why it matters | enforced by |
|---|---|---|
| **V's `net.http` cannot talk to it at all** | its status line has no reason phrase and V demands three tokens | a hand-rolled client, `cansub_http.v` |
| **A PHY PUT is refused unless the object is COMPLETE** — `timing_data` included, on a channel that will never send an FD frame | a partial update reads as a malformed one | `cansub_phy_json` |
| **The data-phase timing registers are far narrower than the nominal ones** | a nominal solution copied across is answered with a bare HTTP 500 | `cansub_timing.v` |
| **It ECHOES its own sends**, with a start-of-frame hardware timestamp on the acknowledgement | so TX acknowledgements are delivered and `wiretap` claims them, or every transmitted frame is filed twice as the ECU's (#139's lesson) | `cansub.v` |
| **One client per channel WebSocket** | like PCAN, opens share one raw reader through a sequence-ring hub | `shared_open` |
| **Addressed by device id through mDNS, never an IP** | a firmware update clears persistent data and the device returns on a different subnet (seen going 10.63.38.1 → 10.215.129.1) while `<id>-usb.local` follows it | the address grammar, `cansub.v` |
| **`GET /api/can/<ch>` takes ~2.8 s under HTTP/1.1 keep-alive and 0.11 s with `Connection: close` or HTTP/1.0** (`/phy` is fast either way) | a curl without `-H Connection:close` reads as a slow device and it is not; the app's own client already closes per request, so its health polls are fast — what it does have is a first sample that lands a few hundred ms after open, which is why `silentcheck` now waits for it before judging | `cansub_http.v` sends `Connection: close`; measured with curl `time_starttransfer` three ways |
| **An unacknowledged frame is NOT retried until an acknowledger appears** — six sends accepted with nobody on the bus, an acknowledging node joining 20 s later received none of them | so a tester started before the ECU is powered does not deliver its early frames late; they are simply gone, the controller reports error-warning, and `wiretap` marks them missed — which is the truth. (The bare controllers in Kvaser and PCAN adapters retransmit indefinitely, error-passive and never bus-off; `silentcheck` phase 2 sees ~3300 retries of six frames.) **Measured**, 2026-08-27, one firmware (02.04.00) | nothing to enforce: the trace already says missed. Recorded so #222's "late ack vanishes" item is known not to arise |
| **A PHY PUT is refused with a bare HTTP 500 while any client holds the channel's WebSocket** — the same body is 200 with nothing on the channel | so listen-only follows the mark **only at open**, like Vector. The mid-run reconcile added in #204 had been PUTting into that 500 on every poll and returning in silence; `silentcheck` phases 2 and 5 showed it on the first bench run after #221. **Measured with curl**, outside the app, both ways | `reconcile_listen_only` records the refusal as a `SilenceFault` (Buses row: NOT SILENT); `cansub_phy_refusal` is pinned in `cansub_test.v` |

**slcan** — not implemented. CANable / CANtact / USBtin appear as a COM port speaking an
ASCII line protocol (`O` open, `S6` 500k, `t<id><len><data>`, `T…` for 29-bit); no DLL and no
SDK, and it would work identically on Linux and Windows.

## Setting up a Vector bench — the application-channel model

The thing that surprises everyone first: **you cannot address Vector hardware directly.** The XL
library only takes an *application channel*, so a channel has to be MAPPED to a physical one
before `vector:1` opens anything. On a fresh bench that mapping does not exist yet.

**Why the indirection is there** — it is Vector's design, not ours, and it earns its keep. Every
XL program registers a name and gets its own 1..64 numbering:

```
"blobly_net"  channel 1 ─┐
"CANoe"       channel 1 ─┼─→  all three may point at VN1630A Channel 1
"CANalyzer"   channel 1 ─┘
```

Three tools share one device without arguing about channel numbers, and each keeps its own map.
The alternative — addressing hardware directly — means reproducing `XLdriverConfig`, a large
packed struct whose exact size decides where the channel array starts; an error there reads out
of bounds rather than failing.

The backend does both, and which one applies depends on the question:

- **Opening a bus never touches that struct.** `vector:<n>` is an application channel, resolved
  through `xlGetChannelMask`, so the path that carries traffic does not depend on the layout.
- **Discovering hardware does.** Listing what is physically plugged in has no other source, so
  `ct_vector_channel_info` calls `xlGetDriverConfig` and the shim reproduces the struct, with the
  `_Static_assert`s the ABI note above describes (`XLdriverConfig` is 14576 bytes) checked by the
  mingw CI job on every push.

Be clear about what those assertions are worth, because it is easy to read them as more than they
are. `vxlapi.h` is deliberately not included at build time, so each one compares the transcribed
struct against a **hardcoded constant transcribed from the same reading of the header**. They catch
a field added, reordered or mis-sized locally — real drift, and the reason they exist. They cannot
catch a value transcribed wrongly in the first place, and they cannot notice that an installed
`vxlapi64.dll` has a different ABI from 25.20.14: both sides of the comparison are ours. A genuine
mismatch there still reads the wrong fields, or past the end of the channel array, at runtime.

So the risk is real, confined to discovery, and only *partly* covered. Local drift introduced later
fails the build; a wrong transcription or a mismatched installed DLL does not, and shows up as bad
data or an out-of-bounds read at runtime. It is not avoided altogether, and an earlier version of
this page claimed it was.

The mapping is stored **by the driver**, per application, and survives reboots. That is why a
tool that borrows a channel has to put it back, and why `vectorcheck --pair` restores on Ctrl-C.

### Reading the dialog

In Vector Hardware Config (or Hardware Manager) an application shows a fixed list:

```
CAN 1    VN1630A 1 (545980)  Channel 1
CAN 40   Not assigned
CAN 61   VN1630A 1 (545980)  Channel 3
CAN 62   Not assigned
```

**`CAN <n>` is the application channel NUMBER, not a name** — it is not editable, and it is not
a description of the bus. It is the `n` in `vector:<n>`. Rows reading *Not assigned* are channels
this application has registered and not mapped. They are harmless, and they are left behind by
whatever assigned them — `--assign` followed by `--release`, or a `--pair` run on channels 61 and
62, both of which clear the mapping without removing the row.

**Opening a channel does not create one.** It is worth being exact, because the two look similar:
opening a channel the application already has but has not mapped rewrites the zeroes already there,
which is how the application first becomes visible in the Hardware Manager. Opening a channel the
application does *not* have fails instead — *"vector:N is not registered in application
blobly_net — map it in Discover → Assign"* (`-1013`, the driver's status 255) — and registers
nothing. So rows appear by being
**assigned**, never by being opened, and the section below is the only way to add one.

That registration **extends an application that already exists** — *opening* a channel does not
create one. Delete `blobly_net` in the Hardware Manager and no amount of opening brings it back;
the driver has nothing to add the channel to, and every `vector:<n>` fails with that same
not-registered message.

**Assigning is the other half, and it does create.** `xlSetApplConfig` — what the Discover dialog's
Assign button and `vectorcheck --assign` both call — writes the application into existence if it is
not there, so a deleted or never-created `blobly_net` is recovered from inside the app: tick
**create unregistered channel**, type a number, press Assign. The Hardware Manager is not needed for
this, and the dialog says so when nothing could be read for the application.

The two failures are worth separating because they look identical from the wire — nothing arrives
either way — and the dialog names which one it is rather than leaving you to guess.

So the two columns answer different questions: the left is **our** numbering, the right is **the
driver's** hardware. `--list` prints both, with the driver's `hwType:hwIndex:hwChannel` triple.

### Doing it without the Hardware Manager

Two ways, and both make the same `xlSetApplConfig` call the Hardware Manager does.

**From the app:** the Discover dialog (File → Configure… → Discover) grows a **Vector hardware**
section listing every physical channel with its transceiver, its rate and its `can-fd` verdict.
Mapped rows show the address they already answer to (`vector:2`); unmapped ones get an **Assign**
button. Type the application channel number you want in the field at the top, then press Assign on
the row.

Nothing proposes a number for you — the choice is yours, and the dialog reports what the driver
confirmed rather than guessing. Two kinds of number are free, and they are not offered on the same
terms:

- **channels the application already has, pointing at nothing.** The driver says so positively, so
  these are listed individually and Assign just works.
- **channels it does not have at all** — most of the range on any real bench, and *every* channel on
  one where `blobly_net` has never run. Assigning one **creates** it, the same extension the
  Hardware Manager performs. These are counted rather than listed (there are usually about 57), and
  they need the **create unregistered channel** box ticked first.

That box exists because of a limitation worth knowing about. The driver reports "no such channel"
using its *generic* error code, which is also what a momentary failed read of an **occupied** channel
looks like — the two are indistinguishable, and no amount of re-asking separates them. Assigning
blind would therefore risk retargeting a mapping that survives reboots, and refusing outright would
make a fresh bench impossible to set up. So the app does not guess: it refuses by default and lets
you say when you mean to create. The box clears itself after each use, because it authorises one
write rather than switching on a mode.

Both ends are re-checked under a cross-process lock at the moment you press Assign, because the
list is a snapshot and `vectorcheck` or a second copy of the app may have written since: an
application channel already pointing at hardware is refused, and so is a physical channel another
number already claims. If the driver will not describe *every* application channel, a row whose
ownership cannot be established shows `(owner unknown)` and gets no button — one of the channels
that stayed silent may be the one already pointing at it, and assigning a second is how you end up
with two addresses for one wire. A channel carrying no CAN — a VN1630A's D/A IO channel, say — is
listed but gets no button either, since the mapping could only fail to open.

**Best effort, not a guarantee**, and for the reason the checkbox exists. The owner of a physical
row is worked out from what each application channel reports, so a channel that answers the generic
error *twice* is classified as unregistered and counted as a known non-owner — if it was in fact
occupied and pointing at that row, the row still looks unclaimed. The same ambiguity that makes
creating a channel your decision limits this check, and no re-reading closes it. What does catch it
afterwards is `destination_conflicts()`, which refuses a project carrying two application channels
on one physical channel ([#167](https://github.com/MartenH/blobly_net/issues/167)).

Writes go under the application name `blobly_net` only; another application's assignments (CANoe,
CANalyzer) are never touched, and the mapping is stored by the driver and survives a reboot.

**From a script**, with only the bundle or the `blobly` wheel installed: Lua's `vector.assign` /
`vector.release` and Python's `blobly.vector.assign` / `blobly.vector.release` (and the C ABI's
`bb_vector_assign` / `bb_vector_release`) make the same checks as the Discover dialog. A release
clears the mapping and keeps the row registered (*Not assigned*), refusing a channel the driver
would not describe or does not have, and nothing changes while a run is started
([scripting_python.md](scripting_python.md#vector-channel-assignment)).

**From the CLI**, when there is no GUI or you want it scripted. `cmd/vectorcheck` is a **source-tree
tool and is not in the release bundle** — that ships the app, its C library and canbridge, none of
the bench tools — so build it from a checkout first
([command-line tools](building.md#command-line-tools-source-checkout-only)), or use the Discover dialog above, which does the same job and checks
more before it writes:

```sh
v -enable-globals -o vectorcheck.exe cmd/vectorcheck
```

```sh
vectorcheck --list                               # which application channels are already mapped
vectorcheck --probe                              # find the row number of the hardware you want
vectorcheck --channel 5 --assign 2 --seconds 1   # map application channel 5 -> probe row 2
vectorcheck --release 5                          # clear channel 5 again
```

> **`--assign` overwrites, and `--release` does not undo it.** Unlike the GUI, this path performs no
> check: it does not look at what the channel currently points at, and it keeps no copy. `--release`
> **clears** the channel rather than restoring its previous target, so assigning over a mapped
> channel and then releasing it leaves that channel pointing at *nothing* — and the original mapping
> is gone for good, from persistent state that survives reboots.
>
> **Absence from `--list` is not proof that a channel is free.** That list skips any channel the
> driver would not describe, and an unreadable channel is indistinguishable from an unassigned one
> for the same reason the Discover dialog asks before creating — so a channel hidden by one failed
> read looks exactly like a spare. For a bench that matters, confirm positively in the **Discover
> dialog** (which reports `taken`, free, and "could not read" as three different things) or in
> Vector Hardware Manager, rather than inferring from what `--list` did not print. The example uses
> channel 5 rather than 1 or 2 because the low numbers are the ones a bench is most likely to be
> using already.

`--assign` takes a **`--probe` row**, not a channel number. Deliberately: the driver lists its
channels device-first while a hwType sweep walks them in another order, and an earlier version
took one for the other — the caller named one thing and got another, with silence on a wire that
was fine as the only symptom. It also *listens* after assigning rather than exiting, so give it
`--seconds 1` when all you want is the mapping.

`--pair` is the one path with **save-and-restore** behaviour: it borrows application channels 61 and
62, runs, and puts back whatever they pointed at, including on Ctrl-C. That makes it the least
disruptive way to test a bench whose mappings you did not make.

**And a restore that fails, fails the command.** The restore runs from a deferred cleanup, so if
the driver resets or disconnects mid-run and `xlSetApplConfig` is rejected, `give_back` prints a
`FAIL:` line naming the channel and the hardware triple it should point back at, and the command
ends with a summary and **exit status 3** — distinct from 1 (the test failed) and 2 (usage), and
whether or not the test itself passed, since a driver reset fails both. A `--pair` that ends that
way has left 61 or 62 pointing at the test hardware, persistently: `--probe` shows what each
points at now, `--channel <n> --assign <row> --seconds 1` puts back one that had a mapping, and
`--release <n>` clears one that had none. Ctrl-C follows the same rule: a clean interrupt exits
130, one whose restore failed exits 3 ([#197](https://github.com/MartenH/blobly_net/issues/197)).

It does need those two channels to be *registered*, though — 61 and 62 are hardcoded, and the borrow
refuses to touch a channel it cannot first read, which is exactly the protection that stops it
"restoring" a mapping by clearing one. On a bench where `blobly_net` has never run they are not
registered, so `--pair` exits before assigning anything — unless you pass `--create-channels`,
which creates them for the borrow and clears them again afterwards
([#195](https://github.com/MartenH/blobly_net/issues/195)). Off by default, because an
unregistered channel is indistinguishable from one dropped read of an occupied one.

### "It only shows one speed" — where the CAN-FD data rate lives

The dialog shows a single **Default CAN baud rate** per channel. That is not a statement about
CAN-FD, and not a limit either:

- it is the rate a channel keeps for applications that never configure one;
- this backend overrides it at open — `xlCanSetChannelBitrate` for a classic port,
  `xlCanFdSetConfiguration` for an FD one, which is where the *second* rate comes from;
- so there is one field because the data phase is an **application-time** setting, not a hardware
  one. `vector:1@500000/2000000` is where you say it.

**Whether a channel can do CAN-FD at all** is a property of its transceiver, and you do not have
to identify the part to find out — the driver answers it
(`XL_CHANNEL_FLAG_CANFD_ISO_SUPPORT` / `..._BOSCH_SUPPORT` in `channelCapabilities`), and
`vectorcheck --probe` prints it in a **`can-fd`** column:

| `can-fd` | means |
|---|---|
| `iso` | ISO CAN-FD — the variant this backend configures. Usable. |
| `iso+bosch` | both variants; this backend uses ISO. Usable. |
| `bosch-only` | FD hardware, but the non-ISO variant only — this backend cannot drive it. |
| `-` | classic CAN only. A data phase will be refused. |

Asking beforehand is the point: the alternative is a late, indirect failure — configure a data
phase, Start, and get a refusal from `xlCanFdSetConfiguration` for a channel that was never
FD-capable. The part name is a weaker clue than the flag but agrees with it; the `CANpiggy
1057Gcap` and the on-board `1051cap` on the bench this was written against both report `iso`.

## Checking a bench

`cmd/vectorcheck` is the Vector one: `--list` shows application channels with hardware
assigned, `--probe` shows what the driver reports as present, `--selftest` proves the backend
on Vector's own virtual channels with no hardware, `--modecheck` proves that an open port pins
its channel and that `wire_pin_clash` predicts it, and `--pair A,B` transmits on one channel
and verifies every frame arrives on another. All but `--pair` are silent — they will not
acknowledge on a bus until you ask them to, so they are safe to point at a live one.

Add **`--fd`** to `--pair` or `--channel` for CAN-FD, with `--dbitrate` for the data phase
(default 2 Mbit/s) and `--length` for the payload size (default 64 with `--fd`). `--dbitrate`
on its own implies `--fd`, because a data rate that was silently ignored would be worse than a
refusal. The payload is checked byte for byte against what was sent, not merely counted: an
under-terminated FD bus corrupts the data phase, and a marker-only check would pass over it.

**Termination matters much more for FD.** A CAN bus wants 120 Ω at *both* ends, and it is the first
thing to suspect when an FD data phase at 2 Mbit/s or above starts producing malformed frames, since
the reflections a missing one leaves scale with the bit rate. Fix the termination before reading a
malformed-frame count as a backend bug.

One resistor was survivable *here*, and the FD table below records both conditions side by side: a
single terminator and the correct two, measured the same day. They agree exactly, which on a 30 cm
link is what to expect — the classic table above explains why. Under-terminating a real harness is a
different proposition, and nothing here tests it.

**With NO resistor fitted, classic CAN goes too.** Measured on this same bench, Channel 1 to
Channel 3, after the one terminator was removed:

| bitrate | result |
|---|---|
| 125 000 | 100% arrived |
| 200 000 | nothing arrived · 17,899 error frames |
| 250 000 | nothing arrived · 22,332 error frames |
| 500 000 | nothing arrived · 42,894 error frames |

**The shape of that table is the diagnostic.** Error frames rising roughly in proportion to the bit
rate is a constant error rate *per bit*, which is what reflections look like — they settle inside a
125 k bit time and do not inside a 250 k one. So a link that passes at a low bitrate and fails at a
higher one is a physical-layer problem, not a software one. Two checks isolate it in a minute:

- **`vectorcheck --selftest`** proves the backend end to end on the driver's *virtual* channels —
  assign, open, set the bitrate, go on the bus, transmit, receive. It picks them by hardware type
  (`XL_HWTYPE_VIRTUAL`), so it touches no real bus on any machine. Use this rather than naming
  `--probe` rows: row numbers are per-bench, and `--pair` transmits in **normal** mode, so a
  hardcoded pair of rows that happen to be virtual here can be two live buses somewhere else.
  Like `--pair`, it borrows fixed application channels — 63 and 64 — and on a bench where
  `blobly_net` has never run they are unregistered: pass `--create-channels`, as for `--pair`
  ([#195](https://github.com/MartenH/blobly_net/issues/195)).
- **Drop the bitrate until it passes.** If the backend is fine and 125 k works while 500 k does not,
  what is left is the wire.

Refitting the resistor recovered the rows it was re-measured on, and fitting a second one changed
nothing further. Only the termination differs across these three columns, so the comparison is
controlled — but note the gaps: 200 kbit/s was re-measured only with two resistors, and 1 Mbit/s was
never run with none, so neither row is a before-and-after on its own.

| bitrate | no terminator | one | two (correct) |
|---|---|---|---|
| 125 000 | 100% arrived | 100% arrived | 100% arrived |
| 200 000 | 17,899 error frames | — | 100% arrived |
| 250 000 | 22,332 error frames | 100% arrived | 100% arrived |
| 500 000 | 42,894 error frames | 100% arrived | 100% arrived |
| 1 000 000 | — | 100% arrived | 100% arrived |

**The cliff is between none and one, not between one and two.** With both fitted the frame counts
came back identical to the single-resistor run — 3,132 at 125 k, 5,298 at 250 k, 9,573 at 500 k.

**The link is 30 cm**, and that number is what makes the rest interpretable. Over a stub that short
a reflection returns in a couple of nanoseconds, far inside even an 8 Mbit/s bit time, so the second
resistor has nothing left to fix and one is indistinguishable from two. Removing the *last* one is a
different matter: an entirely unterminated bus has no defined idle state for the differential pair
to settle to, which is why the left-hand column fails at 200 k on a cable where reflections are
otherwise irrelevant.

So read this table as "none is broken, one is enough **at 30 cm**" — not as evidence about
termination in general. On a metres-long harness the one-resistor column is where failures would
appear first, and the correct answer stays 120 Ω at both ends.

`--modecheck` is the bench half of a test whose other half runs everywhere: on Linux
`blobly/transport/pinned_test.v` checks the bookkeeping over `inproc:` buses, and only a VN
device can answer whether the driver actually refuses what that bookkeeping predicts. It holds
one listen-only port, asks for a second bitrate, opens a matching sibling, and checks the
refusals against the predictions — then that all of it is released when the ports close.

The **normal-mode** probe needs `--transmit`, and the reason is worth stating: asking the driver
for a normal port is the sharpest check in the set, and it is silent only *while the driver
refuses it*. If the driver ever allowed it — a regression, a different XL version, a channel
whose initialisation access had been released — the port would activate, and a normal port on a
live bus acknowledges (or, at the wrong bitrate, floods error frames) for as long as it takes to
close. A test that is safe only while it passes is not safe, so that one probe is opt-in and its
absence is printed rather than silently skipped.

Run on a VN1630A, application channel 1 at 500k and 250k, `--transmit`, 2026-08-23:

```
modecheck: application channel 1 at 500000, listen-only
  held  vector:1@500000,silent
  predicted, normal open : is normal and ports are still open on vector:1 in listen-only mode
  predicted, other rate  : asks 250000 and ports are still open on vector:1 at 500000
  predicted, same again  : (no clash)
  driver refused normal  : Vector channel 1 is already open in listen-only mode by this project
                           and cannot also be normal …
  driver refused rate    : Vector channel 1 is already open at a different bitrate by this project …
  predicted, as CAN-FD   : is CAN-FD and ports are still open on vector:1 as classic CAN
  driver refused CAN-FD  : Vector channel 1 is already open as classic CAN by this project …
  driver allowed sibling : vector:1@500000,silent
  released, channel free
  held  vector:1@500000/2000000,silent
  predicted, other dphase: asks a 4000000 bit/s data phase and ports are still open … at 2000000
  driver refused dphase  : Vector channel 1 is already open with a different CAN-FD data bitrate …
  driver refused classic : Vector channel 1 is already open as CAN-FD by this project …
  released, FD channel free
modecheck: OK — the driver pins what wire_pin_clash predicts, and releases it
```

The FD half was added with the CAN-FD backend and covers all four directions: a classic-held
channel refusing an FD port, an FD-held channel refusing a classic one, and an FD-held channel
refusing a second data phase. It needs no `--transmit`, because both addresses are silent and
only the protocol changes.

**CAN-FD link test**, same adapter, Channel 1 to Channel 3 — 64-byte payloads with BRS, arbitration
at 500 kbit/s, every byte verified against what was sent. Every phase passed under **both**
termination conditions, measured the same day over the same two-second window, with identical
frame counts:

| data phase | arrived | malformed | frames (2×120 Ω) | frames (1×120 Ω) |
|---|---|---|---|---|
| 2 Mbit/s | 100% | 0 | 6,196 | 6,196 |
| 4 Mbit/s | 100% | 0 | 10,267 | 10,267 |
| 5 Mbit/s | 100% | 0 | 11,877 | 11,877 |
| 8 Mbit/s | 100% | 0 | 15,603 | 15,603 |

(The 2026-08-24 run reported different totals — 14,913 to 23,216 — because it ran longer, not
because it behaved differently; these two columns are the same two-second window.)

`vectorcheck --pair 0,2 --fd --dbitrate <rate> --length 64`. The count **rising with the data phase**
is the part that carries the meaning: it is what shows BRS is switching rather than the payload
quietly going out at the arbitration rate.

**The rate `--pair` prints is delivered frames over the time they took to arrive** (since
[#196](https://github.com/MartenH/blobly_net/issues/196)). It used to divide frames the driver
*accepted* by the run length while the queue kept draining after the window closed, which is how
this page once printed 4,786/s for eight-byte frames at 500 kbit/s — above the ~4,504/s that 111
bits per frame allows, and a wire cannot beat its own bit time. The counts and arrival percentages
were always exact.

**Termination, as measured rather than assumed:** none failed classic CAN from 200 kbit/s up; one
carried FD to 8 Mbit/s; two behaved identically to one. All of that is on a 30 cm link, which is
why one and two are indistinguishable, and it says nothing about a harness of any real length. The
correct answer remains 120 Ω at both ends — this bench now has that.

It was worth running for a second reason: the `-1004` message used to name the mode backwards.
The shim's check is bidirectional and says so, but the V-side text assumed the channel was open
in *normal* mode — and `--modecheck` holds one *silent*, which is how the mismatch showed. The
message now derives the direction instead of assuming it.

CROSS-COMPILED FROM WSL, which is how it is run here — `v -os windows -enable-globals -o
vectorcheck.exe cmd/vectorcheck/main.v`, then the `.exe` from a
Windows-visible directory. WSL's interop launches it as an ordinary Windows process, so it
reaches `vxlapi64.dll` and the adapter. A Linux build of this tool warns at startup that the
backend is Windows-only and then runs anyway — on Linux `vector:1` is an ordinary SocketCAN
name, so what it reports is a missing interface rather than a missing driver.

For PCAN and Kvaser, `cmd/can_smoke` opens a channel and does a TX/RX round trip. Kvaser's
virtual channels make that possible with nothing plugged in.

`cmd/kvasercheck` is the Kvaser equivalent of `vectorcheck`: `--list` prints canlib's channel
numbers next to the connector numbers silk-screened on the case (they differ by one, and canlib
numbers the SOFTWARE virtual channels in the same sequence, which is why `--list` marks them),
`--from`/`--to` loop a frame between two channels, `--ladder` walks classic and then FD at
500k/1M/2M/4M/8M.

`cmd/silentcheck` proves listen-only, and it is the one bench tool that is **vendor-agnostic**:
it takes two interface strings rather than channel numbers, so the same run covers Kvaser against
Kvaser, PCAN against PCAN, or one vendor against the other. Cross-vendor is the convincing pairing,
because neither driver is then scoring its own homework.

```sh
silentcheck --listener kvaser:0@500000       --talker kvaser:1@500000
silentcheck --listener pcan:PCAN_USBBUS1@500000 --talker kvaser:2@500000
```

**It measures the node that is NOT under test**, which is the only way an absent acknowledgement
can be observed: an ACK is generated by the receiving controller in hardware, so the evidence that
one stopped is the *talker* losing its and climbing its error ladder. Five phases:

| phase | what it establishes |
|---|---|
| 1 · baseline, unmarked | frames arrive and the talker stays `ok` — without this, "talker unhealthy, listener silent" is indistinguishable from a bus that never worked |
| 2 · marked **mid-run** | the talker degrades while the listener still HEARS it. A listener that hears nothing is not listen-only, it is off the bus, and that is reported as its own failure |
| 3 · unmarked **mid-run** | the silence lifts without reopening anything |
| 4 · closed while marked, reopened unmarked | a channel the previous run left silent does not come back silent |
| 5 · a NEW handle joins a wire this process already holds, after the mark changed | the joining open reconciles the controller itself rather than assuming the mark was obeyed |

`--handles` defaults to **3**, not 1, and that default is the whole reason this tool caught what it
did. A GUI Start opens each wire several times — a monitor plus named and anonymous transmit taps —
and on Kvaser **the channel's output mode can only be changed through the handle holding
initialisation access**, which is canlib's FIRST opener. Asked through any later handle the driver
returns success and does nothing. Measured both ways on the USBcan Pro 5xHS, with every handle
bus-off in both cases, so it is about WHICH handle and not about bus state — the same "the ports
already fixed it" shape Vector documents for XL (`pinned.v`), and there is no canlib call that
reports which handle holds it. So the mode is set through every handle on the wire: exactly one is
obeyed and the rest are ignored, and only all of them failing is a failure.

A one-handle bench passes this happily while the configuration the app actually uses goes on
acknowledging — which is precisely what happened before `--handles` existed. Run it at 1 to compare.

Phase 4 is the one worth knowing about. The driver mode belongs to the CHANNEL and can outlive the
handle: **Kvaser's `canClose` does not reset it**, so a run that ended while a wire was marked
leaves the next opener silent while the mark itself died with the process. PCAN's
`CAN_Uninitialize` does reset it — but both backends behave the same way regardless, because "this
driver happens to forget" is not a property to build a safety promise on.

What they share is a record of what each WIRE's controller was last told (`silence.v`), which is
**empty at process start** while the controller is not. So the first claim on any wire always
writes, whatever the answer, and later ones are free. Keyed by wire rather than held on each bus
for the reason the mode itself is a property of the controller: several handles are open on one
channel per Start, and one operator tick should cost one reconfiguration, not one per handle.

**It transmits**, deliberately and repeatedly, and phase 2 exists to drive the talker into its
fault ladder. Do not point it at a bus you are not willing to disturb.

Measured on a **PCAN-USB Pro FD** CAN1 and a **Kvaser USBcan Pro 5xHS** (CH1↔CH2, and CH3↔the
PCAN), terminated. All four pairings pass every phase (four when this was measured; phase 5
arrived with #221 and the CANsub run of 2026-08-27 covers it), including at 500k/2M CAN-FD:

| listener (silenced) | talker | phase 2 result |
|---|---|---|
| `kvaser:0` | `kvaser:1` | talker ERROR-PASSIVE, listener heard 3308 |
| `pcan:PCAN_USBBUS1` | `kvaser:2` | talker ERROR-PASSIVE, listener heard 3289 |
| `kvaser:2` | `pcan:PCAN_USBBUS1` | talker error-warning |
| `pcan:…@500000/2000000` | `kvaser:2@500000/2000000` | talker ERROR-PASSIVE, listener heard 3293 |

The four-figure receive counts are the point rather than an oddity: an unacknowledged frame is
retransmitted, so a silenced listener hears each of the six frames a few hundred times over while
the talker never gets one through. That is precisely the state a listening tester must be in.

One measurement trap the tool exists to have caught: a health reading taken immediately after a
send burst reports `ok` on a bus that never acknowledges, because `canWrite` and `CAN_Write` only
QUEUE the frame — nothing has been attempted yet. The ladder is sampled across the whole window and
the worst reading is what counts.

What good looks like: `transport.open(...)` returns without error (DLL found, channel opens,
bus on); frames Blobly Net sends appear byte-identical in a second tool on the same bus —
`python-can` with the matching backend is the established oracle, as `sut/` does for decoding —
and a bitrate mismatch or missing termination shows up as no RX or bus-off, which is expected
rather than a bug in the backend.

## Pending

- **slcan** — vendor-neutral, cross-platform, no DLL; the cheapest path to real frames on a
  bench with no vendor adapter at all.

## Bus health (fault ladder)

Every backend now reports the controller's fault ladder (warning / error-passive / **BUS-OFF**)
through one decode in `blobly/transport/health.v`: PCAN via `CAN_GetStatus`, Kvaser via
`canReadStatus`, Vector from its chip state, CANsub from the device's controller status,
SocketCAN from the kernel's error frames. The Buses panel colors the row (`BOFF` red) and the
Log narrates transitions. The decoders are pinned to the vendors' header constants by unit
tests, and the warning / error-passive rungs have been read live on the bench (`silentcheck`
phase 2, above); **BUS-OFF itself has not been provoked on hardware** — shorting CANH/CANL, or
a lone node transmitting, and confirming the row turns red and the Log speaks is the check
still owed.
