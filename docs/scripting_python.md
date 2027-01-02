# Scripting Blobly Net from Python

`blobly` puts the Blobly Net engine inside your own Python process. It is a ctypes package over
**libblobly**, the engine built as a shared library with a C ABI (`cmd/libblobly`, `bb.h`).
Loading a project brings up its simulated ECUs, UDS servers, generators, DoIP entities and LIN
buses in that process, exactly as the headless Lua runner does. Your script then sends and receives on the
project's buses directly.

**Python is the primary scripting interface** ([#507](https://github.com/MartenH/blobly_net/issues/507)).
Each capability is written once in the engine and exposed through the C ABI to Python first. Lua
([scripting.md](scripting.md)) stays for the GUI's Script panel, quick bench work and the
existing suites. [What is not there yet](#19-what-is-not-there-yet) lists what Python does not
have yet, with #507's phases.

An AI agent driving Blobly Net should start at [agents.md](agents.md). Complete, runnable
scripts are in [python/examples](../python/examples/README.md). VS Code is the console for all of
it ([vscode.md](vscode.md)): completion from the package's type annotations (it ships
`py.typed`), breakpoints, the Debug Console against a live project, the Testing panel and
`# %%` cells.

1. [Setting up](#1-setting-up)
2. [Running](#2-running)
3. [Projects](#3-projects)
4. [Channels and adapters](#4-channels-and-adapters)
5. [Raw frames](#5-raw-frames)
6. [DBC messages and signals](#6-dbc-messages-and-signals)
7. [The event loop](#7-the-event-loop)
8. [Health](#8-health)
9. [Fault injection and E2E](#9-fault-injection-and-e2e)
10. [UDS diagnostics](#10-uds-diagnostics)
11. [DoIP](#11-doip)
12. [SOME/IP](#12-someip)
13. [Flashing](#13-flashing)
14. [Replay and recording](#14-replay-and-recording)
15. [Testing with pytest](#15-testing-with-pytest)
16. [Threads](#16-threads)
17. [Errors](#17-errors)
18. [Reference](#18-reference)
19. [What is not there yet](#19-what-is-not-there-yet)

Every Python block in this guide runs as written from the root of a repository checkout:
`python/tests/test_docs.py` runs each one against sim-demo, in CI.

---

## 1. Setting up

### From PyPI

```sh
pip install blobly
```

The wheel carries the engine for its platform inside the package (`blobly/_native/`). It needs no
other package, no V toolchain and, for the software buses, no driver.

| platform | wheel |
|---|---|
| Linux x86_64 | a manylinux wheel. Its tag is the oldest glibc it runs on, taken from the newest glibc symbol the library uses (`manylinux_2_34` for 2026.10.1). |
| Windows x64 | `win_amd64`, with the MinGW runtime DLLs the engine loads and their licences. |
| macOS, Linux on ARM, 32-bit | No wheel. Build the library from a source checkout (below). Nothing here tests those platforms. |

**Python versions.** CPython **3.11 or newer** (`requires-python = ">=3.11"`). CI runs the
package's tests, every example and the pytest example under the runners' own Python (3.12 on
both today) on Linux and on Windows, from the source tree and from the installed wheel, and
under 3.11 on Linux from the source tree, which holds the floor. Newer versions are not run in
CI. Those tests (`python/tests`) are a pytest suite, so CI installs pytest (pinned) beside the
package; `blobly` itself still depends on nothing. The wheel is tagged
`py3-none-<platform>`: it holds no compiled Python code, so one wheel serves every version.
Other implementations are refused when the library loads (PyPy included). The package detaches a
thread from the engine as CPython ends the thread, and only CPython promises to do that on the
ending thread itself.

**Version.** `blobly.__version__` is the package's version, which is the release's (`v.mod`'s, in
PEP 440's spelling: `2026.10.01` installs as `2026.10.1`). `blobly.version()` is the version of
the engine it loaded. The notices of what is compiled into the engine (V's standard library, the
Boehm GC, arxmodel and flatxml) are in `blobly/_native/licenses/`.

### From a source checkout

```sh
./scripts/setup_env.sh                    # once: the pinned V toolchain and the native dependencies
./scripts/build_libblobly.sh build        # build/libblobly.so (Linux) or build/blobly.dll (Windows)
export PYTHONPATH=$PWD/python             # or put python/ on sys.path
```

The package looks for the engine in this order: `BLOBLY_LIB` if it is set, else the copy an
installed wheel carries, else beside the package, else the repository's `build/`. The examples
find the checkout's `python/blobly` on their own when no `blobly` is installed.

A wheel built from a checkout (`python3 scripts/build_wheel.py --native build/libblobly.so`)
carries v.mod's version plus a local label naming the commit (`2026.10.1+git.8027a81`), which
PyPI refuses. Only a release build (`--release`, from the tagged commit) carries the plain
version.

### Loading the engine

**Call `blobly.init()` on the main thread first.** Importing does not load the engine, and the
first call that needs it loads it. bb.h requires that load to happen on the process's main thread,
and the package refuses it anywhere else. Any later call may come from any thread (see
[Threads](#16-threads)).

---

## 2. Running

The smallest useful script sends sim-demo's request and waits, at most a second, for the answer:

```python
import blobly

blobly.init()                                                  # load the engine, on the main thread
with blobly.Project("projects/sim-demo.blobnet") as net:       # loaded and started; stopped at the end
    net.wait_ready(5000)                                       # until the simulated nodes listen
    can1 = net.channels.CAN1
    can1.send(0x101, b"\x05")                                  # sim-demo's SUT answers with 0x102
    answer = can1.expect(0x102, timeout_ms=1000)               # every wait is bounded: blobly.Timeout after a second
    print("answer:", answer)                                   # Frame(0x102 [06])
```

The other blocks in this guide leave `blobly.init()` out: a first call made on the main thread
loads the engine too.

**The examples** in [python/examples](../python/examples/README.md) are complete scripts. Each
defaults to `projects/sim-demo.blobnet`, takes another project's path as its argument, bounds
every wait, and exits 1 with a `FAIL:` line when a check fails:

```sh
python3 python/examples/raw_can.py
python3 python/examples/event_loop.py --ms 3000
pytest python/examples/test_sim_demo.py
```

| example | what it shows |
|---|---|
| [raw_can.py](../python/examples/raw_can.py) | Channels with their kind and interface, receiving, a send and its answer. |
| [dbc_messages.py](../python/examples/dbc_messages.py) | Messages and signals with units, ranges and labels; encode, decode, send by signal name. |
| [event_loop.py](../python/examples/event_loop.py) | `on_message` by id and by message, `on_timer`, `on_health`, `run()`. |
| [signal_monitor.py](../python/examples/signal_monitor.py) | Decoded values of chosen messages over N seconds. |
| [bus_metrics.py](../python/examples/bus_metrics.py) | A channel's bus load and diagnostics counts over N seconds. |
| [test_sim_demo.py](../python/examples/test_sim_demo.py) | pytest on blobly's plugin: the `project` fixture and one per channel, `expect`, `expect_signal`. |

**What the engine prints.** The engine writes its progress and warnings (`project: ...`,
`channel CAN1 (inproc:CAN1): simulating 2 node(s) ...`) to the process's stdout and stderr, as
the headless runner does. When stdout is a pipe, Python buffers its own output and the engine's
lines come out first. `sys.stdout.reconfigure(line_buffering=True)`, or `python -u`, keeps them
in order.

**Exit status** is Python's own. An uncaught exception, `blobly.BloblyError` included, exits 1
with its traceback.

**Ctrl-C.** A call into the engine is not interrupted: the `KeyboardInterrupt` is raised when the
call returns. So the package asks for a wait in slices of at most 100 ms: `recv` (`None`
included), `expect`, `expect_signal`, `run()`, `blobly.wait_released`, a DoIP `discover` and
`blobly.doip_listen` (one exchange each, on a thread of its own that finishes it) all end within
about 100 ms of Ctrl-C. A UDS request made on the main thread runs on a thread of its own: Ctrl-C
cancels it (the engine's waits end within 20 ms) and raises `KeyboardInterrupt` at once, even on an
ECU that answers responsePending (0x78) for ever. The request may have gone out; on DoIP the
connection is let go, and the client's next call opens another. The hop costs about 0.15 ms a
request; on any other thread, where Python raises no interrupt, a request is made in place.
Opening a client's connection (`ch.uds()`, or the first call after a start, up to 7 s on DoIP) is
one call still, and Ctrl-C lands when it returns. A `with` block stops the project on the way out, an
interrupt included.

---

## 3. Projects

A project is a `.blobnet` file ([project_editing.md](project_editing.md)): its channels, each
with an interface, its databases and the ECUs simulated on it.

- `blobly.Project(path)` names the file. `load()` reads it, `start()` brings it up, and `stop()`
  ends the run. `with blobly.Project(path) as net:` loads and starts it, and stops it when the
  block ends.
- **A row attached elsewhere than the file says**: `blobly.Project(path, interfaces={"BusA":
  "inproc:BusA", "BusB": "pcan:PCAN_USBBUS2"})`, by row name, an interface string without its rate
  or mode (`pcan:PCAN_USBBUS2`, where `ch.iface` reads `pcan:PCAN_USBBUS2@500000`). One suite then runs on in-process buses and on benches whose adapters or channel
  numbers differ, from one file. Applied at every load, before anything is checked or opened, so
  the simulated ECUs, the generators and the listen-only policy follow the row. The row keeps its
  bitrate, CAN-FD framing and `listen_only`, so an interface carrying a rate (`@500000`, or a LIN
  serial address's `@19200`) or a mode (`,silent`) is refused; so is a name no row has (the error names the rows: a typo must not leave
  a row on its bench adapter), a name two rows share, and an interface of another kind than the
  row's (a CAN row onto `doip:`). A generator follows the rows it transmitted to: one whose
  `bus:` named the row by its old interface, or named a wire every row on it left (an interface
  alias rows share, or a spelling with a rate), is rewritten to name where they went, and refused
  when they went two ways; a `bus:` naming a wire no row is on stays where the file says.
- **What the load did not use** is `net.notes`, a list of lines: a key the file carries that no
  section lists (`unknown key `cycle_msec` in channel "CAN1" / generator "G" (known: ...)`), a word a
  key does not take (`unknown value `cylic` of `trigger` in ...`), a reference that resolves only
  from the working directory, and per DBC the records the reader does not take, counted by kind (`u.dbc: not read: SIG_VALTYPE_ × 3, attribute "GenSigTimeoutTime" × 40`).
  A misspelt key is otherwise dropped and its default applies, so the protection or generator it
  configured does not exist. `blobly.Project(path, strict=True)` makes those lines a refusal:
  `load()` raises `Refused` listing every one, before anything opens. In a file of a newer schema
  than this build's, unknown keys are noted and not refused (the newer build knows them).
- **What `start()` brings up**, for every enabled row: the simulated ECUs (`simulation:`) and
  their UDS servers, the cyclic generators (`senders:` with `trigger: cyclic`; every generator is
  then the script's to drive, [Generators](#generators)), and a DoIP
  entity for a DoIP row that simulates nodes. An entity on a loopback address is moved off the
  project's port onto a free one in 30000..31999, as the headless runner moves it, and `ch.iface`
  says where. A LIN row's bus is started with its simulated nodes and its schedule
  ([LIN](#lin)). A SOME/IP row gets nothing.
- **`start()` returns before the CAN loops have opened their buses.** `net.wait_ready(5000)`
  waits for them: each row's simulated nodes, each UDS node, the default UDS server and each
  cyclic generator (up once the bus took its first frame). It raises `BloblyError` naming every
  one that failed (an interface that cannot open, a frame the wire refuses), and `Timeout` naming
  those still opening when the time is up. A generator that opens at its first fire is not
  waited for. On hardware, call it before the first request: a row that only carries the rest bus
  has no other way to say its open failed.
- **One run per process.** A second `start()` while a run is going raises `BloblyError` with code
  -3, whichever project it is for.
- **`stop()` answers whether the process is free** for the next start: `False` when a loop
  outlived the stop's bound (a driver call that does not return). `blobly.wait_released()` waits
  for it, and a start refuses until then. The `with` block warns (`RuntimeWarning`) in that case.
- **The engine holds one loaded project.** Loading another makes the first one's channels refuse
  rather than reach whatever row now has their position. `start()` reloads its own project if
  another was loaded since. A reload keeps each `Channel` whose row is still at its position
  under its name, so a variable, a timer's closure and a handler go on working. The handlers of
  rows that went are dropped, and the reload names them in a `RuntimeWarning` (from `start()`
  too, which goes on to start).

```python
import blobly

net = blobly.Project("projects/sim-demo.blobnet").load()     # read; nothing runs yet
print(*net.notes, sep="\n")                                   # what this load did not use (nothing here)
for ch in net.channels:
    print(ch.name, ch.kind, ch.iface)                         # the interfaces as the project says
net.start()                                                   # the simulated ECUs come up
net.wait_ready(5000)                                          # and have opened their buses
try:
    print("DoIP1 is served at", net.channels.DoIP1.iface)     # where this run hosts the entity
finally:
    print("free for the next start:", net.stop())
```

### Generators

A started project's generators (its `senders:`, [simulation.md](simulation.md#interactive-senders)) are
`net.generators`, as Lua's `gen.*` has them: every CAN channel's, in project order, a disabled
channel's included (its generator may send on an enabled one). What a script can do with one is
what the Generators panel lets a person do.

- `net.generators["Heartbeat pulse"]` is one by name, or by `"channel/name"` (a name two
  generators answer to raises `KeyError` naming the forms that tell them apart);
  `net.generators[0]` by position, which reaches any of them.
- `g.fire(timeout_ms=5000)` sends its current frame once and returns once the bus took it. The
  run sends every generator on a wire through one handle, opened as the run starts where a cyclic
  generator sends, else at the first fire or start there, which a first `fire` waits for; `Timeout` when the bus did not take it within `timeout_ms` (at most
  5000, from the call), saying whether the frame went out — one the generator had not taken up
  by then is never sent. A stop that overtakes it raises `BloblyError` (code -3). Ctrl-C ends
  the wait within 100 ms, and the fire then ends on its own, within its deadline.
- `g.start(cycle_ms=None)` sends it on its cycle from now (its own for `None`; refused when it
  has none), `g.stop()` ends that, and `g.cycle_ms = 50` changes the cycle from its next frame.
- `g.set(signal, value)` sends a signal at a static value from the next frame, and
  `g.source(signal, kind, **params)` on a value source: `"const"`, `"sine"`, `"sawtooth"`,
  `"counter"` or `"stepmod"`, with the parameters a project writes for it. `signal` is a `Signal`
  or its name; one the generator did not list is added.
- `g.signals()` reads them back as the next frame takes them: `{"Gear": 4.0, "EngineSpeed":
  ("counter", {"start": 10.0, "step": 5.0, "modulo": 100.0})}` — a static signal's value, a
  sourced one's kind and exactly the parameters it reads, so `g.source(name, kind, **params)`
  puts it back. `g.unset(signal)` takes a signal off the list (what `set` added), so the message's
  template holds it again. Together they make a full restore.
- `g.data` is a raw generator's payload (`b""` for a message's); `g.data = b"\x02\x00"` sends that
  from the next frame, up to what a frame on its wire carries (8 bytes, 64 where its row or wire
  is CAN-FD); past 8 bytes only a length a CAN-FD DLC expresses (12, 16, 20, 24, 32, 48, 64).
- `g.applied` is true once the bus took a frame built after the last edit of what it sends
  (`set`, `source`, `unset`, `data`; a cycle change is not one), and `g.wait_applied(timeout_ms=1000)`
  waits for it — `Timeout` when it did not happen in time, as for a generator nobody fires. `sent`
  alone cannot say this: a frame built just before an edit can be counted just after it.
- `g.skipped` counts the slots of its cycle it left out: a frame sent late (its loop held up, its
  last send slow, or a fire it was sending) is followed by the next slot after it, never by the
  slots it covered sent back to back. On a cycle, `sent + skipped` follows the slots that passed,
  so a missing frame on the bus is told apart from a value the script set; a fire adds to `sent`
  alone, and a slot whose send failed is in neither (`g.note` says why).
- **What could not take effect is refused** with `blobly.GeneratorRefused`: a cycle outside 1 ..
  3600000 ms, a signal its message does not have or its payload does not hold (or any signal of a
  raw frame), a signal to unset it does not list, a payload for a message's generator or one
  longer than its wire carries, a value that is
  not finite, a source that cannot be evaluated (a zero period or count), a generator with
  nothing to send on (its `note` says why), and a send its bus refused (a listen-only row).
- Edits last for the run: a new start brings the generators up as the project writes them. A
  `Generator` goes on working across a stop and start while the run has one of its name and
  channel at its position.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    hb = net.generators["Heartbeat pulse"]                 # manual: sends only when fired
    hb.set("Counter", 42)
    hb.fire()
    wake = net.generators["CAN1/Cyclic wake (0x123)"]      # cyclic, every 500 ms
    wake.cycle_ms = 100
    wake.stop()
    hb.source("Counter", "counter", start=0, modulo=16)
    hb.start(20)                                           # a manual one runs on a cycle too
    net.run(200)
    print(hb.sent, wake.running)                           # about 11, False

    rev = net.generators["Rev to 6000 rpm"]
    before = rev.signals()                                 # {"EngineSpeed": 6000.0, "Gear": 4.0}
    rev.set("Gear", 2)
    rev.fire()
    rev.wait_applied(timeout_ms=500)                       # the bus took a frame built after the edit
    for name in rev.signals().keys() - before.keys():      # the restore: what set() added goes...
        rev.unset(name)
    for name, v in before.items():                         # ...and the rest is put back
        if isinstance(v, tuple):
            rev.source(name, v[0], **v[1])
        else:
            rev.set(name, v)
    wake.data = b"\x02\x00"                                # a raw payload, from the next frame
```

---

## 4. Channels and adapters

`net.channels` is the project's **enabled** rows, in project order:
`net.channels.CAN1`, `net.channels["CAN-1"]` for a name that is not an identifier,
`net.channels[0]` by position, iteration, `len()`, `keys()`, `"CAN1" in net.channels`, and
`dir()` for completion in a REPL. Two rows may share a name: that name is refused as ambiguous,
and the rows are reached by position. A row named like a member of the collection (`keys`) is
reached by `net.channels["keys"]`. `on_message` and `on_health` also take a channel's name as a string.

- `ch.kind` is `"can"` (a CAN-FD row too), `"doip"`, `"someip"` or `"lin"`. Only a CAN row carries
  frames (a LIN row's are `net.lin`'s, [LIN](#lin)). Sending, receiving or registering a handler on
  another kind raises `BloblyError`, by name.
- `ch.iface` is the interface the row opens, as the project composes it: with the bitrate for a
  vendor adapter (`pcan:PCAN_USBBUS1@500000`), and with the moved port for a hosted DoIP row
  while the project runs.
- **The channel's bus handle** is opened at its first use after `start()`: a send, a receive, a
  health check, or a handler registered on it. Frames that arrive before then are not kept for
  it. The handle is the one that `send`, `recv`, `health` and `run()` all use, so the script
  never hears its own sends. `close()` lets it go, and the next use opens another.

### Adapters

A channel reaches whatever its row's interface names: Python has no backend of its own and opens
exactly what the GUI and the headless runner open.

| interface (`ch.iface`) | what it is | Linux | Windows |
|---|---|---|---|
| `inproc:<name>` | A software bus inside this process. Only the project's simulated ECUs and this script are on it. | yes | yes |
| `udp` or `udp:<group>:<port>` | A software bus over UDP multicast (default `239.63.42.1:20000`), shared with other processes. It joins the group on the default interface, so other hosts on the local network segment share it too. | yes | yes |
| `vcan0`, `can0`, ... | SocketCAN: a virtual `vcan` or an adapter's kernel driver. CAN-FD needs the interface at MTU 72 (`scripts/setup_vcan.sh` brings `vcan0` and `vcan1` up that way). | yes | no: there is no SocketCAN on Windows |
| `pcan:<channel>@<rate>[/<data rate>]` | PEAK PCAN, through `PCANBasic.dll`. | no | yes |
| `kvaser:<n>@<rate>[/<data rate>]` | Kvaser, through `canlib32.dll`. | no | yes |
| `vector:<n>@<rate>[/<data rate>][,silent]` | Vector XL, through `vxlapi64.dll`. The application channel must already be assigned. | no | yes |
| `cansub:<device id>/<channel>[@<rate>[/<data rate>]]` | A CSS Electronics CANsub, over its USB network interface. | yes | yes |
| `bridge:<name>/<interface>` | Another host's CAN interface, through `canbridge` ([wsl_bridge.md](wsl_bridge.md)): a WSL distribution's on Windows, or one on the LAN that dials a listener `BLOBLY_BRIDGE_LISTEN` fixes. | the LAN only | yes |
| `doip:<host>:<port>`, `someip:<host>:<port>` | Ethernet rows (`kind` `"doip"` or `"someip"`). They are listed but carry no frames. | | |
| `lin:<address>` | A LIN row (`kind` `"lin"`, `adapter: lin`): listed, its frames read through `net.lin` ([LIN](#lin)). | | |

A data rate in the address (`@500000/2000000`) is what opens a vendor adapter as CAN-FD. The
hardware is described in [can_hardware.md](can_hardware.md) and
[windows_can_hardware.md](windows_can_hardware.md). What is particular to Python:

- **PCAN, Kvaser and Vector are Windows only.** On Linux such an interface is taken for a
  SocketCAN name, and the open fails.
- **Vector: assign the channel first.** The XL library opens *application* channels, so a
  physical channel must be mapped to one first: `blobly.vector.assign`
  ([Vector channel assignment](#vector-channel-assignment)), the GUI's Discover dialog or
  `cmd/vectorcheck` ([source checkout only](building.md#command-line-tools-source-checkout-only)). Then name the application channel in the project, or open it by address.
- **The vendor DLLs are the drivers' own.** The engine loads `PCANBasic.dll`, `canlib32.dll` and
  `vxlapi64.dll` by name when a channel first opens, and the wheel ships none of them. Under
  Python the "application directory" in Windows' DLL search is `python.exe`'s, not
  `blobly_net.exe`'s. Loading them from a CPython host is untested.
- **The WSL bridge starts by itself.** Opening a `bridge:` channel starts `canbridge` in the
  distribution and waits for it, up to 20 s ([The WSL bridge](#the-wsl-bridge)).
- **CANsub: name the device.** The row must carry the device id, which `blobly.discover_cansub()`
  finds ([Interfaces](#interfaces-by-address-and-discovery)).
- **Listen-only rows** (`listen_only: true` on a CAN row) refuse every send on their wire with
  `BloblyError`, and PCAN, Kvaser, Vector and CANsub also silence the controller, so the adapter
  does not acknowledge frames either. On SocketCAN the controller still acknowledges unless the
  interface itself is listen-only; while the project runs and a handle on the wire is open, that is
  said on stderr with the command that sets it. The flag does nothing for a DoIP or SOME/IP row.
- **What CI exercises from Python is `inproc:` and `vcan0`.** Every other backend is the same code the
  app runs and is verified on hardware there ([windows_can_hardware.md](windows_can_hardware.md)),
  but not from a Python host.

### The WSL bridge

On Windows, `canbridge` run inside a WSL distribution carries that distribution's CAN interfaces
(`vcan0`, `vcan1`, a real `can0` behind USB/IP) to this process as `bridge:<distribution>/<interface>`
channels ([wsl_bridge.md](wsl_bridge.md)). A project row naming one starts its bridge when it
opens. `blobly.bridge` does it explicitly, as the GUI's Discover dialog does:

```python
from blobly import bridge

for distro in bridge.distributions():  # the installed WSL distributions; [] on Linux
    print(distro, bridge.state(distro))  # ('idle', ''), ('connected', ''), ('failed', why) ...
```

```python
import sys
from blobly import bridge

if sys.platform == "win32" and "Ubuntu-24.04" in bridge.distributions():
    print(bridge.start("Ubuntu-24.04"))  # ['bridge:Ubuntu-24.04/vcan0', 'bridge:Ubuntu-24.04/vcan1']
    bridge.stop("Ubuntu-24.04")
```

- **A bridge on the LAN** (a board, or `canbridge` on another Linux machine) dials a listener
  that `BLOBLY_BRIDGE_LISTEN` and `BLOBLY_BRIDGE_TOKEN` fix. With them set in the environment, the
  library starts listening as it loads (`blobly.init()`, or the first call into the engine), and
  a setting it cannot use makes that call raise `BloblyError` with the reason ([wsl_bridge.md](wsl_bridge.md#a-bridge-on-the-lan)). Its
  channels are then `bridge:<its name>/<interface>`, opened like any other address.
- **`start` waits** until the bridge has dialled in and returns its channels, or raises
  `BloblyError` with the bridge's own reason (no vcan module, WSL not in mirrored networking, a
  bridge that did not dial in within 20 s). `start(distro, wait=False)` returns once it is
  launched, and `state(distro)` follows it.
- **The wheel carries `canbridge`** (Windows), in `blobly/_native/` beside the engine, which is
  where a start looks first, then beside the executable (`blobly_net.exe`'s bundle), then on the
  distribution's PATH. `bridge.program()` says which file a start runs. It is a Linux program built
  on Ubuntu 24.04, so the distribution must be at least that new, and WSL needs
  `networkingMode=mirrored` ([wsl_bridge.md](wsl_bridge.md#requirements)).
- **`stop` ends a connected bridge** and every channel open on it. It is refused while a project
  is started, as the GUI offers Disconnect only while stopped, and for a bridge still starting.
  A bridge also exits when this process does.
- **On Linux** there are no distributions, `program()` is `None`, and `start` is refused, saying
  so: use the CAN interface directly.
- **Not verified by CI**: no runner has WSL. A start, its channels and a stop are checked by hand
  on a Windows machine with WSL ([wsl_bridge.md](wsl_bridge.md#from-python)).

### Interfaces by address and discovery

A script can open a bus by its address, with no project row and with no project at all, and ask
which interfaces are present — the GUI's Discover dialog's answer, as data. This is how an agent
finds out what hardware is attached ([agents.md](agents.md)).

```python
import blobly

for i in blobly.interfaces():  # SocketCAN links, vendor channels, software buses, a bridge's
    print(i.address, i.kind, i.fd, i.description)

with blobly.open("inproc:CHECK") as a, blobly.open("inproc:CHECK") as b:
    a.send(0x123, b"\x01\x02")
    print(b.expect(0x123, 1000))  # two handles on one wire: one hears the other
```

- **`blobly.open(address)`** takes any interface a project row could name (the table above):
  `"vcan0"`, `"pcan:PCAN_USBBUS1@500000"`, `"vector:1@500000/2000000"`, `"cansub:<id>/<ch>"`. It
  returns a `Bus`, the type a `Channel` is too: `send`, `recv`, `look`, `expect`, `health`,
  `load`, `diagnostics`, and `close` or a `with` block. It opens at once, so an address that will
  not open raises `BloblyError` there; a DoIP or SOME/IP endpoint is refused by name.
- **The loaded project's policy holds**: every send is checked against the wire policy of the
  project loaded now, so an address on a `listen_only` wire refuses sends as its row does (and is
  silenced on the vendor adapters), and an FD wire frames as declared. With no project loaded
  nothing is silenced. The load is priced at the rates of the project's first enabled row on that
  wire, else the address's own (`@<arb>[/<data>]`), else 500 kbit/s.
- **`blobly.interfaces()`** is every interface known without a network wait: SocketCAN links
  (down ones too, described from `/sys`), what the installed vendor drivers report (PCAN, Kvaser,
  Vector application channels with hardware assigned: Windows), the software buses, and the
  channels of a connected WSL bridge. Each is an `Interface`: `address` to open, `kind`
  (`"socketcan"`, `"vcan"`, `"pcan"`, `"kvaser"`, `"vector"`, `"cansub"`, `"bridge"`, `"udp"`,
  `"inproc"`), `description`, `fd` (`True`, `False`, or `None` where nothing asked could say: a
  SocketCAN link says by its MTU, a Vector channel by its hardware), `bitrate` where the system
  says, `virtual`, and a Vector application channel's `state`.
- **`blobly.discover_cansub(window_ms=700)`** browses mDNS for attached CANsub devices, a row per
  channel. It waits its whole window (1 to 10000 ms), so it is a call of its own; `Refused` means
  no browse was possible, which is not "nothing attached", and a `RuntimeWarning` names the
  network interfaces it could not ask.
- **Not verified by CI**: the vendor rows and a CANsub browse need hardware no runner has.

### Vector channel assignment

`blobly.vector` reads the Vector driver's channels and maps an application channel to a physical
one, as the Discover dialog's Assign does, with its refusals, and clears a mapping with
`release()`. Windows only: on Linux `driver()` says why, `assignments()` is `[]`, and `slot()`,
`assign()` and `release()` raise `Refused` by name.

```python
from blobly import vector

if vector.driver() is None:  # None: the XL driver can be used here
    for hw in vector.assignments():
        print(hw.name, hw.transceiver, f"vector:{hw.app}" if hw.app else "unassigned")
    free = next((hw for hw in vector.assignments() if hw.can and hw.app == 0 and hw.owner_known), None)
    if free is not None and vector.slot(8) == "empty":
        vector.assign(8, free)  # vector:8 now reaches it
else:
    print(vector.driver())  # on Linux: the Vector XL backend is Windows-only
```

- **`assign(app, hw, *, create=False)`** refuses, writing nothing, when the driver cannot be used,
  `hw` is not a CAN channel or already has an application channel (or may have: one would not
  answer), or `app` is `"taken"` or `"unreadable"`. An `"absent"` application channel — not
  registered, which writing creates — is refused unless `create=True`: the driver reports "not
  registered" with the same generic error a momentary read failure on an occupied channel gives,
  so creating is never assumed. The mapping persists across reboots. While a project is started it
  raises `BloblyError` with code `-3` (the wrong state), whatever the arguments: the mapping is the
  driver's, persistent, under ports the run may hold open — stop the project first.
- **`release(app)`** clears `vector:<app>` so it points at no hardware, and answers `True`, or
  `False` when it pointed at nothing already (nothing written). The channel stays registered:
  Vector Hardware Manager shows it as *Not assigned*, and `slot(app)` is then `"empty"`, ready
  for `assign`. It refuses, writing nothing, when the driver cannot be used or `app` is
  `"unreadable"` or `"absent"` (clearing an unregistered channel would register it), and while a
  project is started it raises `BloblyError` with code `-3`, as `assign` does. A script that
  assigns channels for a run can put the machine back afterwards:

  ```python
  from blobly import vector

  if vector.driver() is None:
      before = {hw.app: hw for hw in vector.assignments() if hw.app}
      if 8 in before:
          vector.release(8)          # vector:8 points at nothing; vector.slot(8) == "empty"
          vector.assign(8, before[8])  # and back: assign reads the hardware afresh
  ```
- **Not verified by CI**: no runner has a Vector adapter. The rules are V tests
  (`blobly/transport/vector_names_test.v`); assigning and releasing on hardware are checked by
  hand on a VN1630A.

### LIN

A LIN bus is a row of the project with `adapter: lin` ([lin.md](lin.md)); in `net.channels` it is a
`Channel` of kind `"lin"`, which carries no CAN frames, and `net.lin` is the run's LIN buses, a `LinBuses` of `LinBus`, re-read each run and keeping each bus still at its
position under its name. `blobly.lin.open(address, role="monitor", *, ldf=None, baud=0)` is a LIN
bus of the script's own on an address (`inproc:<name>`; on Linux `tty:<path>[@baud]` and
`pty:<path>[@baud][,plain]`, [lin.md](lin.md)), with or without a project, stopped by `close()` or the end of a `with`; a
second master on one bus is refused. A `LinBus` reads every frame the bus carries from its first
read, its own included (`origin`), each a `LinFrame` decoded through the bus's LDF, and controls
the bus as its role allows: a monitor sends nothing, a slave no header and no go-to-sleep
(`Refused`, nothing sent).

```python
import blobly

with blobly.Project("projects/lin-demo.blobnet") as net:
    body = net.lin.BODY                        # master, simulating CEM, LSM and RSM
    f = body.expect("CEM_Frm2", 500)           # by the LDF's name, or an id 0..63
    print(f.origin, f.signals)                 # TX-S {'CabinTemp': 20.0, 'VehicleSpeed': 15.625}
    body.set("IntTest", "passed")              # what LSM publishes, from its next response
    body.schedule("FastTable")                 # switched at the slot boundary
    print(body.expect("RSM_Frm3", 500).signals["RSM_Serial"].hex())
    body.stop_schedule()
    body.sleep()                               # the go-to-sleep command
    print(body.status().state)                 # sleep
    body.wakeup()
```

- **`recv(timeout_ms=1000)`** is the next frame (`None` waits for ever), `None` when none came;
  **`expect(frame, timeout_ms=1000)`** the first error-free frame of `frame` (an id, or the LDF's
  frame name; a go-to-sleep is a MasterReq, 0x3C) within one deadline, `blobly.Timeout` otherwise,
  saying what came instead (`BODY: no 0x30 within 100 ms; came instead: 0x01 CEM_Frm1 x2, ...`).
  Every frame read is consumed. Ctrl-C ends either within 100 ms, and `close()` from another
  thread ends a wait there within 20 ms.
- A **`LinFrame`** has `id`, `pid`, `data`, `checksum` and `model`; `errs`, a frozenset of names
  (`"no_response"`, `"checksum"`, `"short"`, `"bit"`, ...); `event` (`"frame"`, `"wakeup"`,
  `"sleep"`); `origin` (`"TX-S"`, `"TX"`, `"RX"`); and through the LDF `name`, `signals` (the
  physical value, else a logical value's or an ascii / bcd array's text, else a byte array's
  bytes, else the raw value) and `raw` (the scalars' raw values), both empty for a frame with an
  error flag; `t_ms` on `blobly.now_ms()`'s clock is outside its value.
- **`set(signal, value, *, raw=False)`**: a number is physical where the signal's encoding has a
  physical range, else raw (`raw=True` always raw); a string a logical value, or an ascii / bcd
  array's text; bytes a byte array. **`header(id)`**, **`schedule(name)`**,
  **`stop_schedule()`** (`False` when the scheduler outlived its bound), **`wakeup()`** and
  **`sleep()`** are the bus's controls.
- **`status()`** is a `LinStatus`: role, `state` (`"active"`, `"sleep"`, `"short"`), the
  schedule and its counts, `load`, `dropped`, `frames` (per id a `LinIdStatus`: name, count,
  errors, cadence) and `notes`. **`diagnostics()`** is a `BusDiagnostics`.
- A project's bus belongs to the run: after a stop it raises `BloblyError` (code -3) until the next
  start, then reads that run's bus. One thread at a time uses a `LinBus`.

[lin_monitor.py](../python/examples/lin_monitor.py) is a complete script.

---

## 5. Raw frames

- `ch.send(id, data=b"", ext=False, fd=False, brs=False, *, format=None)` puts one frame on the wire. `data` is
  any bytes-like value or iterable of byte values, at most 64 bytes. `ext` asks for a 29-bit id.
  `fd` and `brs` left `False` let the wire decide: a row the project declares CAN-FD frames it
  as FD. The transport refuses what no controller could send (`brs` without `fd`, an id past its
  width, such as 0x800 as an 11-bit id) and remote frames, as it refuses them for every sender in
  the app. `format` STATES the frame's format, as the Lua `bus.send`'s `format =` does:
  `"classic"` sends a classic frame on a CAN-FD wire (at most 8 bytes — a longer one is refused
  with `blobly.Refused`), `"fd"` and `"fd_brs"` CAN-FD without and with the bit-rate switch,
  whatever the wire declares. A flag the statement contradicts (`fd` or `brs` with `"classic"`,
  `brs` with `"fd"`) is refused; `None` states nothing.
- `ch.recv(timeout_ms=1000)` returns the next frame another node sent, or `None` when nothing
  came within `timeout_ms`. The timeout is rounded down to whole milliseconds; `0` only looks at
  what is queued; `None` waits for ever (Ctrl-C ends it: see above).
- `ch.look()` is one look at what is already queued: `(frame or None, spent)`. `spent` says the
  look stopped at its bound with records still queued behind it, so a poller looks again at once
  rather than sleeping.
- A received **`Frame`** has `id`, `data`, `length`, `ext`, `fd`, `brs`, `rtr` and `esi`. For a
  remote frame `data` is empty and `length` is the length it asks for. Two frames are equal when
  every one of those fields is.
- It also has **`t_ms`**, when it was received: milliseconds on the host's monotonic clock, the
  clock `blobly.now_ms()` reads, with an unspecified zero, so it is compared with other frame
  times and with `now_ms()`, never read as a date. Where the backend stamps a frame (SocketCAN's
  kernel stamp at device receive; a device clock mapped onto the host's) it is that stamp, which
  our reader's delay does not move, so frames read off two wires order as the wires saw them, and
  it is the time the GUI's trace and a Lua script give the same frame. Elsewhere (`inproc:`,
  `udp:`, and the vendor adapters until they read their stamps) it is the receipt: when this
  channel's `recv` read it, so a frame left queued while the script slept carries the time it was
  read, not the time it arrived. It is not part of a frame's value: a received frame equals the
  `Frame` built from its content. `None` on a frame not received.
- And **`e2e`**, its E2E verdict where its message has E2E on the channel (`"ok"`, `"bad_crc"`,
  ...: [E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends)). Not part
  of its value either; `None` on a frame not received.
- `ch.expect(id, timeout_ms=1000, *, ext=None, e2e=False)` waits for the first frame another node sends
  with this id **and** kind, and returns it. When none came it raises `blobly.Timeout`, whose
  message says what came instead. `id` is an int with `ext` its kind (`None`, the default, for
  either kind, as `on_message` and Lua's `expect` take it; `False` for 11-bit, refusing an id past
  0x7FF and naming `ext=True`; `True` for 29-bit), or a `Message` of the channel, which carries its
  own. `timeout_ms` is one deadline for the whole wait, however many
  other frames arrive: a finite number of milliseconds (`None` is refused), and nothing is read
  once it has passed but the first look, so a wait of `0` reads at most one queued frame. A stop or
  a start of the project during the wait raises `BloblyError` (code -3). With `e2e=True` the frame
  must pass its E2E check, or `blobly.E2eError` is raised.
- **A frame read is consumed.** `recv` takes it off the channel's handle, and so does `expect`:
  a wait for one id drops every other frame it reads on the way.
- `ch.latest(id, *, ext=None)` is the newest frame on the wire with this id **and** kind since
  the channel's handle opened, or `None` before the first. A reader in the engine keeps it, on a
  handle of its own read by a thread of its own, so the answer is current at the call even when
  nothing read the channel meanwhile, and asking reads nothing off the channel: a later `recv`
  still gets what was queued. What the channel itself sends is not kept, as its handle never
  hears it. `id` and `ext` are `expect`'s (`None`: the newer of either kind); on a channel `id`
  may be a `Message`. The frame's `t_ms` says how old it is; its `e2e` is `None`. A remote frame
  (`rtr`) is not kept, since it carries no data. The frames are forgotten when the handle closes
  (`close()`, a stop). Should the engine's reader not have taken what the wire held queued within
  a second (a starved machine, a wire faster than the reader), `latest` raises `blobly.Timeout`
  rather than answer with an older frame or `None`. See [The value now](#the-value-now).

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                       # until the simulated nodes listen
    can1 = net.channels.CAN1
    can1.send(0x101, [0x05])
    answer = can1.expect(0x102, timeout_ms=1000)               # an 11-bit 0x102, or blobly.Timeout
    print(answer, answer.data.hex(), answer.length, answer.ext, answer.fd)
    can1.send(0x18DAF110, b"\x02\x10\x01", ext=True)          # a 29-bit id
    can1.send(0x123, bytes(range(12)), fd=True, brs=True)      # a CAN-FD frame, 12 bytes
    can1.send(0x124, b"\x01", format="classic")                # classic, on a CAN-FD wire too
    frame, spent = can1.look()                                 # what is queued now, no wait
    try:
        can1.expect(0x102, timeout_ms=200)                     # nobody asked again: nothing comes
    except blobly.Timeout as e:
        print(e)  # CAN1: expected a frame 0x102 within 200 ms; 19 other frames came: 9 of 0x300, ...
```

---

## 6. DBC messages and signals

`ch.messages` is the messages of the row's databases (`databases:` in the project, DBC or an
ARXML cluster), merged as the run loaded them: the same database the simulated ECUs encode by.
It exists while the project is started, and raises `BloblyError` (code -3) otherwise. It reads
like the channels: `ch.messages.Powertrain`, `["X"]`, by position, iteration, `keys()`, `dir()`.

- A **`Message`** has `name`, `id`, `ext`, `dlc`, `j1939` (whether the database declares it
  J1939), `channel` and `signals`, and what the database says about when a node sends it:
  `cycle_ms` (`GenMsgCycleTime`, else its `BA_DEF_DEF_`), `send_type` (`GenMsgSendType` read as
  `"cyclic"`, `"event"`, `"mixed"`, `"none"` or `"other"`; `None` where the file states none),
  `cycle_fast_ms`, `repetitions`, `delay_ms` and `start_delay_ms` (0 where the file states none),
  so `msg.send_cyclic(msg.cycle_ms)` repeats the file's period. It belongs to the run that listed it. After a stop and a start
  it goes on working while the database still has it at its position under its name and id;
  otherwise it raises `BloblyError`.
- A **`Signal`** has `name`, `start_bit` (as the DBC numbers it), `length`, `byte_order`
  (`"little"` for Intel, `"big"` for Motorola), `signed`, `factor`, `offset`, `minimum` and
  `maximum` (both 0 where the DBC states no range), `unit`, `multiplexor`, `multiplexed` and
  `mux_value`. Its value table comes twice: `labels` as `{physical value: text}`, keyed like the
  values `decode()` returns, and `raw_labels` as `{raw key: text}`, keyed as the database keys
  it (two's complement for a signed signal). `raw_labels` has every entry; in `labels`, two keys
  a double cannot tell apart (past 2^53) are one entry. `start_raw` and `start` are its start
  value (`GenSigStartValue`, else its `BA_DEF_DEF_`) as the raw bits and physical, `None` where the
  database states none: what a simulated node or a generator sends for a signal nothing sets. `kind` is what it reads as: `"number"`
  (1 .. 64 bits), `"bytes"` or `"none"` — see byte signals below. `send_type` is its
  `GenSigSendType` (`"cyclic"`, `"on_write"`, `"on_change"`, `"if_active"`, `"none"`, `"other"`,
  or `None` where unstated), `send_repeats` whether the send a change of it starts is repeated,
  and `sends_message` whether a change of it sends its message in the simulation
  ([simulation.md](simulation.md#the-whole-rest-of-the-bus-quickly)).
- `msg.encode(**signals)` returns the `Frame` the message sends with the named signals at these
  physical values and every other at raw 0, not at its start value, the bits no signal covers at
  the row's `fill:` ([simulation.md](simulation.md#the-bits-no-signal-covers-fill); so do `send`
  and `send_cyclic`); to send the start values,
  name them: `msg.encode(**{s.name: s.start for s in msg.signals if s.start is not None})`. A name the message does not have raises
  `BloblyError`, and so does a number for a signal wider than 64 bits (a byte array in a CAN FD
  frame), which carries none (`Refused`: `Key is 128 bits wide: a value is encoded into 1 .. 64`;
  so do `send` and `send_cyclic`); a value that is neither a number nor bytes raises `TypeError`.
  A **byte signal** — wider than 64 bits, starting on a byte boundary (Intel: its start bit on a
  byte's bit 0; Motorola: on a byte's bit 7) and whole bytes long, `sig.kind == "bytes"` — takes
  `bytes` (or a `bytearray`), exactly `length / 8` of them in payload order:
  `msg.encode(Mode=2, Key=bytes(range(16)))`; bytes for any other signal raise `Refused`, and
  `send_cyclic` takes numbers only (a byte signal goes out as zeros there). The DBC's range is not
  applied, only the signal's width (a value past it is clamped to the nearer end), so a test can
  send an out-of-range value on purpose. `fd`/`brs` are left unset. Its E2E is not stamped.
- `msg.send(**signals)` encodes, stamps the E2E the message's database declares (its counter and
  CRC: [E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends)), sends on
  the message's channel, and returns the `Frame` sent. It goes out in the format its database
  states (`msg.format`: `VFrameFormat` / `CANFD_BRS`), else the channel's; `msg.send(format="classic",
  **signals)` states its format as `ch.send`'s `format` does (a signal named `format` cannot be set
  this way).
  A J1939 message (`msg.j1939`) longer than 8 bytes whose frame goes out classic is sent as the
  transport protocol's broadcast — one TP.CM BAM and its TP.DT packets from the message's source
  address, 50 ms apart, the last padded with 0xFF ([j1939.md](j1939.md#sending-a-message-longer-than-8-bytes))
  — and the call returns once the last packet is out, 50 ms a packet (Ctrl-C ends it between
  packets, the rest unsent); `format="classic"` sends it so
  on an FD row too. One to a single node — a PDU1 group whose destination is not 0xFF, such as
  `PropA_Cfg` from 0x21 to 0x00 — is an RTS/CTS connection
  ([j1939.md](j1939.md#a-connection-to-one-node-rtscts)): the RTS, the packets each CTS clears, and
  the call returns once the node has acknowledged the message. `msg.send(timeout_ms=3000, ...)`
  waits that long for each of the node's answers (a CTS, the acknowledgement; J1939-21's T3,
  1250 ms, by default) and raises `blobly.Timeout` when one does not come, the connection aborted;
  an abort from the node raises `Refused` with its reason. `msg.encode()` gives such a message
  whole, up to 1785 bytes; `msg.send_cyclic` sends one BAM, or opens one connection, a period.
- `ch.expect_signal(message, signal, want, timeout_ms=1000, *, e2e=False)` waits for a frame of `message`
  whose decoded `signal` matches `want`, and returns `(frame, value)`. When none came it raises
  `blobly.Timeout`, whose message says what the signal was instead. `message` is a `Message` of
  the channel or its name, and its frames are those of its id and kind (a J1939 message's frames
  from another source address are not its id). `signal` is one of that message's `Signal`s, or
  its name (a name two signals share is refused: pass the `Signal`); an unknown message or signal
  is refused before the wait. `want` is a predicate on the physical value, or a
  value compared with `==` — `bytes` for a byte signal, which decodes to bytes. Decoded values
  are floats with the rounding of raw × factor + offset:
  on a signal of 0.1 steps, raw 3 decodes as 0.30000000000000004, so want `pytest.approx(0.3)` or
  a predicate there. The deadline and the consumed frames are `expect`'s. With `e2e=True` every frame
  of `message` read while waiting must pass its E2E check: the first that does not raises
  `blobly.E2eError`, rather than the wait going on past it.
- `ch.decode(frame)` returns `{signal: physical value}` for what the frame says in the row's
  databases: the message of its id and kind (else, for an extended frame, one with its J1939
  PGN), and each signal the frame carries. A multiplexed signal its multiplexor does not select is
  left out, and so is a signal whose bits a frame shorter than the message does not all hold (or
  whose multiplexor's it does not), as Lua's `decode` leaves them out. A byte signal's value is
  its `bytes` in payload order (`can1.decode(frame)["Key"] == b"\x00\x01..."`), and a signal
  wider than 64 bits that is not one (`kind == "none"`) is left out. It returns `None` for a
  frame of no message, and for a remote frame. Which message a frame decoded as is not returned.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                        # until the simulated nodes listen
    can1 = net.channels.CAN1
    pt = can1.messages.Powertrain
    print(pt.name, hex(pt.id), pt.dlc, pt.signals.keys())
    gear = pt.signals.Gear
    print(gear.start_bit, gear.length, gear.byte_order, gear.unit, gear.labels[3])   # 43 4 little  Third
    frame = pt.encode(EngineSpeed=1500, Gear=3)                 # Frame(0x100 [70 17 00 00 00 18 00 00])
    print(can1.decode(frame))                                   # {'EngineSpeed': 1500.0, ..., 'Gear': 3.0, ...}
    sent = can1.messages.Request.send(ReqCode=5)                # the SUT answers with Response, RespCode 6
    frame, code = can1.expect_signal("Response", "RespCode", 6, timeout_ms=1000)
    print("sent", sent, "answered", frame, code)                # ... answered Frame(0x102 [06 ...]) 6.0
    _, engaged = can1.expect_signal(pt, gear, lambda g: g >= 1, timeout_ms=1000)  # a Signal, or its name
    print("in gear", engaged)                                   # 1.0 to 6.0: sim-demo steps it each second
```

### The value now

A check of a state — is the lamp on after the request, what was the speed before the stimulus —
asks for the newest frame, not the next one:

- `ch.value(message, signal)` is `signal`'s decoded value in the newest frame of `message`
  (`ch.latest(message)`, current at the call), or `None` before the first frame of it,
  or where that frame does not carry the signal (a multiplexed signal its switch does not select).
  `message` and `signal` are `expect_signal`'s.
- `net.wait(duration_ms)` lets that much time pass while every open channel is read: the
  replacement for `time.sleep` in a test where the queue matters. A channel's queue does not fill
  with frames from before, so the next `expect` waits for what comes after. It is `run()` reading every channel whose handle is open
  besides the handlers' ones, so handlers and timers run during it as in `run()`. A channel's
  handle opens at its first use, so use it once (a `latest`, a `look`) to have `wait` read it;
  the pytest plugin opens every CAN channel's handle before each test.
- The newest frames stay current while the script is inside a UDS exchange, a flash, a
  `time.sleep` or its own code: the engine's reader keeps them whatever the channel's own queue
  does meanwhile (bounded: 4096 records on a shared wire, where a loaded bus loses the oldest).
  `latest` first waits for that reader to take what its handle holds queued — at most 2 ms on a
  quiet wire, a 15.6 ms timer tick on Windows — so a frame that arrived before the call is in the
  answer — asked again while the reader is behind, and `blobly.Timeout` when it has not caught up
  within a second, so an answer is never older than the call without saying so. The reader opens
  with the channel's handle and ends with it; where the engine cannot open it, a `RuntimeWarning`
  says so and `latest` answers from what the channel reads, reading what is queued first.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    pt = can1.messages.Powertrain
    print(can1.latest(pt))                                      # None: its handle opens here
    net.wait(300)                                               # or time.sleep(0.3): latest stays current
    frame = can1.latest(pt)                                     # Powertrain comes every 100 ms
    print(frame, round(blobly.now_ms() - frame.t_ms), "ms old")
    print("in gear", can1.value(pt, "Gear"))                    # 1.0 to 6.0
```

### Sending in the background

A frame a script must keep sending — a heartbeat, a request the SUT polices the cadence of —
goes to a **background sender**, which sends it on a period from a thread of the engine's while
the script does something else: waits in an `expect`, blocks in a UDS request, sleeps.

- `ch.send_cyclic(id, data=b"", period_ms=100, *, ext=False, fd=False, brs=False, format=None)` sends a raw
  frame every `period_ms` (1 .. 3600000), the first at once, and returns a **`CyclicSender`**.
  `fd`/`brs` and `format` are read as `send` reads them.
- `msg.send_cyclic(period_ms, /, *, e2e=True, format=None, **signals)` sends a DBC message encoded
  from the named signals (`encode`'s rule: the rest at raw 0), with the E2E its database declares
  stamped on every frame — the counter the sender's own, from 0 — unless `e2e=False`; in `format`
  where given, else the format its database states (`msg.format`), else the channel's.
- `sender.update(data)` replaces a raw sender's payload; `sender.update(**signals)` sets a message
  sender's signals, the others keeping theirs. `sender.period_ms = 50` changes the period. Each
  applies from the next frame.
- `sender.status()` is a **`CyclicStatus`**: `sent` (frames the bus took), `failed` (sends it
  refused — a listen-only row refuses every one — and `error`, the last refusal's words),
  `period_ms` and `running`.
- `sender.stop()` stops it, and `with ch.send_cyclic(...) as s:` stops it at the end of the block.
  Otherwise it runs until the **project stops**, which ends it within the stop's bound as it ends
  the generators; the pytest plugin stops a test's senders after the test.

A sender is sent by the run's **sending loop for its wire**, on a handle that only sends — one loop
and one handle per wire, whatever the count of senders and generators on it — so the channel's own
handle is never used from a second thread ([Threads](#16-threads)). The channel's handle therefore
hears the sender's frames as it hears another node's, and `ch.load()` counts them only as frames it
received. A frame grid that a stall puts a whole period behind starts again from now, rather than
bursting the frames it missed. A frame computed afresh each period (a counter the script steps
itself) is the event loop's: `on_timer` and `send` ([The event loop](#7-the-event-loop)).

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    with can1.messages.Request.send_cyclic(50, ReqCode=5) as req:   # a Request every 50 ms
        frame, code = can1.expect_signal("Response", "RespCode", 6, timeout_ms=1000)
        req.update(ReqCode=9)                                       # from its next frame
        frame, code = can1.expect_signal("Response", "RespCode", 10, timeout_ms=1000)
        print(req.status())         # CyclicStatus(sent=..., failed=0, error='', period_ms=50, running=True)
    with can1.send_cyclic(0x321, b"\x01\x02", period_ms=20) as raw:
        print(can1.expect(0x321, timeout_ms=200).data)               # b'\x01\x02'
```

### J1939

`ch.j1939()` is the channel's J1939 reading, a `J1939Listener` (`blobly/j1939`, the reading the
GUI's trace has): multi-packet messages rejoined from the transport protocol (BAM, and RTS/CTS
followed as a listener), decoded through the row's databases by PGN, the transfers that did not
complete, and the address directory. It reads the frames the channel's own handle reads — by
`recv`, `expect`, the event loop or its own waits — so a frame is still consumed once, and what the
channel sends is never in it. Nothing decides a bus is J1939, so a row reads it from its first
frame where its wire says so — a row of the project on it (a disabled one too) ticked `j1939:`, or with a database declaring J1939
(`VFrameFormat` `J1939PG`, [j1939.md](j1939.md)): the GUI's per-wire reading — and any other CAN
row from the call on. It claims no address. **`ch.j1939(address=0x00)`** (or
`listener.answer(0x00)`) makes it answer RTS/CTS connections aimed at that address as the node
holding it — a CTS per window, the end-of-message acknowledgement once the last packet is in, an
abort when the packets stop — while the channel is read, the message arriving as any other;
`listener.answer(None)` stops, and `listener.answering` is the address (`None` for none). A long
message of the row's database needs no hand-built frames: `msg.send` sends it as a BAM or a
connection (above), as the frames below are built by hand.

```python
import blobly

with blobly.Project("projects/j1939-script.blobnet") as net:
    j, peer = net.channels.J1939, net.channels.Peer
    listener = j.j1939()
    j.look()                                        # open the handle before the frames are sent
    body = bytes([7]) + (123456).to_bytes(4, "little") + bytes([65, 1]) + bytes(13)
    peer.send(0x1CECFF21, bytes([32, 20, 0, 3, 0xFF, 0x10, 0xFF, 0x00]), ext=True)  # BAM, PGN 0xFF10
    for seq in range(1, 4):                         # three TP.DT packets, the last padded
        part = body[(seq - 1) * 7:seq * 7]
        peer.send(0x1CEBFF21, bytes([seq]) + part + b"\xff" * (7 - len(part)), ext=True)
    m = listener.expect_pgn(0xFF10, timeout_ms=1000)
    print(m.message.name, m.packets, m.signals["Odometer"])   # BodyStatus 3 12345.6
    peer.send(0x18EEFF80, (1 << 63 | 26 << 40 | 500).to_bytes(8, "little"), ext=True)  # address claim
    print(listener.addresses(200))                  # [J1939Address(sa=128, name=J1939Name(... 'Body Controller' ...
    print(listener.faults())                        # []
```

- **`listener.expect_pgn(pgn, timeout_ms=1000, *, sa=None)`** returns the first completed
  `J1939Message` of parameter group `pgn` (from source address `sa`, when given) within one
  deadline, as `expect`'s, and raises `blobly.Timeout` otherwise, its message naming the groups
  that came instead and the last transfer fault. Messages of other groups taken while waiting are
  consumed; those after it stay queued.
- **`listener.messages(timeout_ms=0)`** returns every completed message waiting, oldest first;
  when none waits, the channel is read until one completes or the time is up (`[]`).
- A **`J1939Message`** has `pgn`, `sa`, `da` (0xFF for a BAM), `priority`, `bam`, `data` (the
  announced size), `packets`, `t_ms` (when its last packet was read, on `blobly.now_ms()`'s
  clock) and `t_start_ms` (its announcement).
  `message` and `signals` are its decode: the message the databases define at exactly that PGN and
  source address, else by PGN alone, and `{signal: physical value}`; `None` and `{}` where nothing
  defines the group, or where definitions disagree about its layout, and then `note` says why.
- **`listener.faults()`** returns the transfers that went wrong since the last call, each a
  `J1939Fault`: `kind` (`"sequence"` for a dropped or repeated packet, `"aborted"`, `"timeout"`
  — T1 750 ms for a BAM, T3 1250 ms for a connection, found once a read finds nothing queued —
  `"malformed"`, `"orphan"`, …), `sa`, `da`, `pgn` (`None` where nothing was announced) and
  `detail`; `text` (and `str(fault)`) is the line the GUI's Log writes.
- **`listener.addresses(window_ms=0)`** returns who holds which source address, by address, each a
  `J1939Address` (`sa`, `name`, `t_ms`), after reading the channel for `window_ms` (0 reads
  nothing): contention settled by J1939-81 (the lower NAME keeps the address, and has left its
  old one), a Cannot Claim releasing it. A `J1939Name` is the 64-bit NAME taken apart: `raw`,
  `identity`, `manufacturer`, `ecu_instance`, `function_instance`, `function`, `function_name` (the
  32 global functions, `None` for any other), `vehicle_system`, `vehicle_system_instance`,
  `industry_group`, `arbitrary_address_capable`. Nodes claim at power-up, and nothing here sends
  a Request for Address Claimed.
- **`listener.answer(address)`** answers the RTS/CTS connections aimed at `address` (0x00..0xFD)
  as the channel is read: from a thread reading it, while another sends.

```python
import threading
import blobly

with blobly.Project("projects/j1939-script.blobnet") as net:
    j, other = net.channels.J1939, net.channels.Other
    listener = other.j1939(address=0x00)            # Other is the node at 0x00
    other.look()
    got = []
    reader = threading.Thread(target=lambda: got.append(listener.expect_pgn(0xEF00, 3000)))
    reader.start()
    j.messages.PropA_Cfg.send(Mode=2, Setpoint=100.0, timeout_ms=3000)   # 0x21 to 0x00: RTS/CTS
    reader.join()
    print(got[0].bam, got[0].da, len(got[0].data))  # False 0 16
    listener.answer(None)
```

- A listener keeps 1024 messages and 1024 faults untaken; past that the oldest go, and
  `listener.dropped` counts them. A stop and a start of the project, or `ch.close()`, begin a new
  reading.

[j1939_listen.py](../python/examples/j1939_listen.py) is a complete script.

### Network management

`ch.nm()` is the channel's NM reading, an `NmListener` (`blobly/nm`, the reading the GUI's
Network Management panel has, [nm.md](nm.md)): who reports in on the channel's NM cluster, who
keeps the network awake, who woke it, and the declared nodes that never report. It reads the
frames the channel's own handle reads — by `recv`, `expect`, the event loop or its own waits — so a
frame is still consumed once, and what the channel sends is never in it. With no arguments it is
configured as the panel is, per wire: the system model's bus named like a row on the wire (its
range, timeout and node names), else the wire's ARXML NM-PDU frames, else the NM messages its DBC
marks (`NmAsrMessage`), else a row's own `nm:`; a wire with none raises `blobly.Refused`, since nothing guesses a frame is NM. `ch.nm(lo, hi, *,
ext=False, timeout_ms=300)` reads the range the script states instead (29-bit where `hi` is past
0x7FF, or with `ext`), naming no node, as a new reading. The reading sends nothing.

```python
import blobly

with blobly.Project("projects/nm-demo/nm-demo.blobnet") as net:
    body = net.channels.body
    nm = body.nm()
    with net.replay(body, speed=4, loop=False):    # the demo's recording, at 4x
        r = nm.expect_state("awake", 3000, kept_awake_by=["sysnode", "domain"])
        assert r.kept_awake_by == ["sysnode", "domain"] and r.woken_by == "sysnode"
        print(r.missing, r.node("sysnode").bits)   # ['zone_a'] NmBits(raw=17, repeat_request=True, ...
        nm.expect_state("releasing", 8000)
        nm.expect_asleep(4000)
```

- A reading is **as of the handle's latest read**, never the wall clock's now: a channel nobody has
  read for a while reads as it was then, not as asleep, since what the bus carried meanwhile is
  still queued. `NmReading.t_ms` says when that was. The waits read; the properties do not.
- **`nm.expect_state(state, timeout_ms=1000, *, kept_awake_by=None)`** reads the channel until the
  reading is in `state` (`"awake"`, `"releasing"` or `"asleep"`) — and, given `kept_awake_by`,
  kept awake by exactly those nodes, in any order — within one deadline, as `expect`'s, asked
  after every read, so a state reached by silence is seen; `blobly.Timeout` otherwise, its message
  saying what the reading was. **`nm.expect_asleep(timeout_ms=1000)`** is
  `expect_state("asleep", timeout_ms)`, and **`nm.expect(predicate, timeout_ms=1000, *,
  what=...)`** waits for any condition on the reading.
- **`nm.release()`** and **`nm.request()`** act on the simulation, not the reading: the nodes the
  row simulates that announce NM ([nm.md](nm.md#simulated-nodes-announce)) stop announcing — an
  AUTOSAR CanNm node releases the network by falling silent — or announce again at once. Each
  answers how many; `blobly.Refused` where none announces. A start requests the network for every
  node again.

  ```python
  with blobly.Project("projects/nm-demo/nm-sim.blobnet") as net:
      nm = net.channels.body.nm()
      nm.expect_state("awake", 2000, kept_awake_by=["sysnode", "domain"])
      nm.release()               # the simulated nodes stop announcing
      nm.expect_asleep(2000)
      nm.request()               # they announce again
  ```

- **`nm.reading(window_ms=0)`** is the `NmReading`, after reading the channel for `window_ms` (0
  reads nothing). `nm.state`, `nm.kept_awake_by`, `nm.woken_by`, `nm.nodes`, `nm.missing` and
  `nm.unknown` are its fields, each a reading of its own.
- An **`NmReading`** has `state`; `kept_awake_by` (the nodes heard within the timeout asking for
  the network, the declared ones in declaration order, then the others as first heard);
  `woken_by`, `woken_active` and `woken_ms` (the frame that ended the last silence; the first
  frame heard counts only if it says active wake-up); `repeat_requested_by`; `nodes`; `missing`
  and `unknown` (names); `heard` and `last_heard_ms`; `frames`, `malformed`, `last_error` and
  `dropped`; `timeout_ms` and `timeout_default`; `source` (`"system.toml"`, `"ARXML"`, `"DBC"`,
  `"project"` or `"script"`), `origin` and `cluster` (its frames in words); `t_ms`; and
  `node(name)`.
- An **`NmNode`** has `name` (its declaration's, else `"NID 0x13"`), `nid`, `can_id`, `ext`,
  `missing`, `unknown`, `live` (heard within the timeout), `keeps_awake`, `count`,
  `last_heard_ms`, `cadence_ms` (the mean interval within the timeout), `last_interval_ms`, `bits`
  and `pn` (the partial-network mask its latest frame requests, else `None`). **`NmBits`** names
  the control bit vector: `raw`, `repeat_request`, `ready_to_sleep`, `active_wakeup`, `pn_info`,
  and `wants_network`. A missing node has no `bits`, `nid` or `last_heard_ms` it did not state,
  and a node whose latest frame was its node id alone (a 1-byte PDU, no control bit vector) has no
  `bits`.
- Times are when the frames were received, on `blobly.now_ms()`'s clock. A stop and a start of the
  project, or `ch.close()`, begin a new reading.

[nm_monitor.py](../python/examples/nm_monitor.py) is a complete script.

---

## 7. The event loop

Register handlers on the project, then run the loop for a while:

- `net.on_message(ch, id, fn)` calls `fn(frame)` for each frame on `ch` received during `run()`
  whose id is `id`. An int matches that id of either kind (11- or 29-bit), or of the one kind
  `ext=False` or `ext=True` names. A `Message` matches its
  id **and** kind, as they were when the handler was registered. `None` matches every frame. A
  J1939 message's frames from another source address do not carry its id; `decode()` reads those.
- `net.on_timer(period_ms, fn)` calls `fn()` every `period_ms` during `run()`, on its own grid: a
  late call does not delay the next one, and periods missed while a callback ran long are
  skipped, not made up in a burst. The period is at least 1 ms.
- `net.on_health(ch, fn)` calls `fn(state)` when the controller's fault ladder moves, and at its
  first sample with the state then (see [Health](#8-health)).
- `net.run(duration_ms=1000)` runs the loop for that many milliseconds.

It follows the Lua `run()`'s rules ([scripting.md](scripting.md)), on one thread, with no
background readers:

- **It reads every channel a handler names**, from the channel's own handle. A frame it reads is
  consumed whether or not a handler matched it, and the script's own sends are never heard.
- **A frame reaches every handler it matches**, in registration order, before the loop takes up
  the next frame. A frame read off the bus cannot be read again.
- **The deadline is per event** (a frame, a timer, one health handler): none is taken up once
  the deadline has passed. A callback that runs past it ends `run()` when it returns, and what
  arrived meanwhile stays queued for the next reader.
- **Waiting.** With one channel it blocks in the driver, at most 100 ms at a time. With several
  it looks at each in turn every 0.1 ms (1 ms on Windows).
- **Nesting.** A handler may call `send`, `recv` or `run()` itself. An inner `run()` first gives
  the frame being handled to the handlers after the current one. A timer is never called again
  inside its own callback.
- **An exception in a handler** ends that frame's dispatch and propagates out of `run()`.
- **A channel's error** is a wait with nothing in it, so a bus that fails and comes back is read
  again. One that will not clear while `run()` goes on is raised: the project stopped or
  reloaded (`BloblyError`, code -3), or an error that is not the engine's.
- **Handlers cannot be removed.** They last as long as their `Project`. A frame that must go on
  being sent outside `run()` is a background sender ([Sending in the background](#sending-in-the-background))
  or a generator in the project (`senders:`); one computed afresh each period is `on_timer` plus
  `send`, inside `run()`.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    msgs = can1.messages
    answers = []
    net.on_message(can1, 0x102, lambda f: print("by id:", f))
    net.on_message("CAN1", msgs.Response, lambda f: answers.append(can1.decode(f)["RespCode"]))
    net.on_timer(100, lambda: msgs.Request.send(ReqCode=5))   # a request every 100 ms
    net.on_health(can1, lambda state: print("CAN1 is", state))  # a software bus never calls it
    net.run(1000)
    print(len(answers), "answers, each", set(answers))         # about 9 answers, each {6.0}
```

---

## 8. Health

`ch.health()` is the controller's fault ladder now: `"ok"`, `"error warning"`,
`"ERROR-PASSIVE"` or `"BUS-OFF"`, or `""` where the backend cannot say. Where the ladder comes
from depends on the backend:

| backend | the ladder | `on_health` reads the channel |
|---|---|---|
| `inproc:`, `udp:` | none: there is no controller, `health()` is always `""` | no, and it never fires |
| PCAN, Kvaser, CANsub, the CAN bridge | the driver is asked: current without a reader | no: the channel's frames are left for `recv` |
| SocketCAN, Vector | moves only while the channel is read | yes, and `run()` consumes its frames as for `on_message` |

On SocketCAN and Vector a channel that only sends keeps its last state, so `health()` outside
`run()` can be stale. `on_health` samples every 100 ms, so a state held for less than that can be
missed, and it never reports `""`.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    print(repr(net.channels.CAN1.health()))   # '': inproc: is a software bus, with no controller
```

`ch.error_counters()` is the controller's transmit and receive error counters as it last reported
them, an `ErrorCounters` (`tx`, `rx`), or `None` where the backend cannot say. They are what the
ladder moves on, so a test can watch a counter climb and come back while `health()` still reads
`"ok"`, and see which side is counting: unacknowledged sends raise `tx`, a wrong bit timing `rx`.

| backend | the counters |
|---|---|
| `inproc:`, `udp:`, PCAN, the CAN bridge | `None` |
| Kvaser, CANsub | the driver is asked: current without a reader (a CANsub starts a channel at `tx` 129, and a channel that never sends never lowers it) |
| SocketCAN | the last error frame that carried them (`CAN_ERR_CNT`), so `None` until the driver sent one (vcan never does); moves only while the channel is read |
| Vector | the last chip state the channel's reads carried; moves only while the channel is read |

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    print(net.channels.CAN1.error_counters())   # None: inproc: has no controller
```

### Bus metrics

`ch.load()` is a `BusLoad`: the load of the frames this channel's handle carried since it opened,
priced at the wire's rates (those of the first enabled row on it; unset is 500 kbit/s).
`percent` is the last whole second, `average` the whole time since the handle opened (both `None`
until one second has passed), `frames` and `bits` the counts behind them. It is the GUI's bus
load, computed by the same code, with two things to know:

- **Decoded frames only.** An error frame, a retransmission and a frame lost in an overrun
  occupied the wire and are not in it, so in an error storm it under-reads; `health()` and
  `diagnostics()` are what say so. A frame costs its bit-times with worst-case stuffing.
- **Both directions, through this handle.** What the channel sends counts once the driver took
  it (the GUI counts our own frames as wire load too), and what it receives counts when it is
  READ (`recv`, `expect`, `run()`): a channel nobody reads sees only its own sends, and a frame
  left queued lands in the second it is read.

`ch.diagnostics()` is a `BusDiagnostics`: what the backend counted since the handle opened that no
frame carried. `dropped` is frames lost before delivery (this handle's queue full, a driver
overrun, a shared ring overwritten; on Vector the times the port's receive queue overflowed,
since the driver marks that frames were lost and not how many), `bus_errors` controller error
records, `decode_errors` records the backend could not decode. Counts only grow while the handle is open, and
`ch.close()` starts the load again at zero. The diagnostics count from the handle's open too,
except on a wire shared through one driver handle (PCAN, CANsub, the CAN bridge): there they are
the wire's, its other handles' ring gaps included, and start again only once the last handle on
the wire closes.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can2 = net.channels.CAN2
    for _ in range(100):
        can2.send(0x555, bytes(8))
    print(can2.load().frames)       # 100: this handle's own sends (135 bit-times each)
    print(can2.diagnostics())       # BusDiagnostics(dropped=0, bus_errors=0, decode_errors=0)
```

---

## 9. Fault injection and E2E

**Faults** make a running project's simulated ECUs misbehave on purpose, which is how a test
checks that the ECU under test notices: a message that stops arriving, a checksum that does not
match, a counter that stops, a signal past its declared range. They are Lua's `sim.fault`, judged
by the same rule in the engine. [simulation.md](simulation.md#fault-injection) has what each one
does on the wire and why.

- `net.fault(channel, node, message, kind, ms=None, signal=None, *, group=None)` arms `kind` on the simulated
  `node`'s `message` on `channel`, for `ms` milliseconds (rounded up) or, with `None`, until it is
  cleared. `channel` is a `Channel` or its name, `message` a `Message` or its name, `node` the
  simulated node's name as the project gives it. A fault is keyed by the message's **name**: by
  name it reaches every message of that name the node sends, and a `Message` whose name another
  message of its channel shares raises `ValueError` rather than reach more than the one given. `kind` is a `blobly.FaultKind` or its string:

  | `kind` | on the wire |
  |---|---|
  | `FaultKind.DROP`, `"drop"` | the message is not sent |
  | `FaultKind.BAD_CRC`, `"bad_crc"` | sent with its E2E checksum inverted |
  | `FaultKind.FREEZE_COUNTER`, `"freeze_counter"` | sent, its E2E alive counter stopped |
  | `FaultKind.OUT_OF_RANGE`, `"out_of_range"` | sent with `signal` (a `Signal` or its name) past its declared range; with `None` the engine picks a signal that can carry it |

  A message protected in several E2E windows (signal groups) has `bad_crc` and `freeze_counter`
  act on every window, or on the one `group=` names (`net.fault(ch, "Ecu", "EngineData",
  "bad_crc", group="TorqueGroup")`, the name `Frame.e2e_groups` gives it): the others go on
  passing.

- `net.clear_fault(channel, node, message)` lifts that message's fault; `net.clear_faults()` lifts
  every one. A start clears them too, and a fault armed with `ms` ends by itself.
- **A fault that could not take effect is refused**, with `blobly.FaultRefused` saying why: a DoIP
  or SOME/IP channel, an unknown kind, a node not simulated on that channel (a sender the DBC
  names is not enough), a message the node does not send,
  `bad_crc` where the node stamps no checksum, `freeze_counter` where it stamps no E2E counter
  (its `protect:` entry or the DBC's E2E declaration), a `group` the message has no window of, `out_of_range` where no signal has a value
  outside its range, any kind but `drop` on a CAN TP Flow Control frame (`drop` has the node
  answer no First Frame). Armed, such a fault would change nothing, and a test of it would pass for
  the wrong reason. sim-demo protects no message, so there `bad_crc` and `freeze_counter` are
  refused. A fault needs the project started (`BloblyError`, code -3, otherwise).

```python
import time

import blobly
from blobly import FaultKind


def count(ch, frame_id, seconds):
    """How many frames of `frame_id` arrive on `ch` in the next `seconds`."""
    end, n = time.monotonic() + seconds, 0
    while (left := end - time.monotonic()) > 0:
        f = ch.recv(left * 1000)
        n += f is not None and f.id == frame_id
    return n


with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    net.fault(can1, "SUT", "Powertrain", FaultKind.DROP, ms=500)   # 500 ms, then it ends by itself
    print([count(can1, 0x100, 0.25) for _ in range(4)])           # about [0, 0, 2, 3]
    brake = can1.messages.BrakeStatus
    net.fault(can1, "ChassisECU", brake, "out_of_range", signal=brake.signals.BrakePedal)
    try:
        net.fault(can1, "SUT", "Powertrain", FaultKind.BAD_CRC)
    except blobly.FaultRefused as e:
        print(e)            # "Powertrain" on "SUT" has no configured checksum — bad_crc would change nothing
    net.clear_faults()
```

### A signal of a simulated message

A bench usually wants the rest bus as the database describes it with one signal changed: a pedal
pressed, a door opened. `net.set_signal` holds that one signal at a value, and every other signal,
the cycle and the alive counter go on as the project makes them. It is Lua's `sim.set`, judged by
the same rule in the engine. [rest_bus.md](rest_bus.md) is the guided path to a rest bus, and
`python/examples/rest_bus.py` its script.

- `net.set_signal(channel, node, message, signal, value)` holds `signal` (a `Signal` or its name)
  of the simulated `node`'s `message` at the physical `value` from its next frame, until it is
  changed or cleared. It goes over the node's own source for that signal and under its E2E
  protection, so the checksum covers it. Keyed by the message's name, as a fault is. On an event
  or mixed message, a set or clear that changes the raw value it carries sends it as a change
  (`1 + GenMsgNrOfRepetition` times, no closer than `GenMsgDelayTime`).
- `net.clear_signal(channel, node, message, signal=None)` lets go of it (`None`: every signal of
  the message), which goes out from the project's source again; `net.clear_signals()` lets go of
  every one. A start clears them too; `clear_faults()` leaves them.
- **A value that could not reach the wire is refused**, with `blobly.SignalRefused` saying why: a
  DoIP or SOME/IP channel, a node not simulated on that channel, a message the node does not send
  or announces NM in the place of, a CAN TP Flow Control frame, a signal the message does not have, the E2E counter or checksum (protection overwrites it), a
  signal past the payload, a value past what the signal's width holds. A value past the signal's
  declared range is not refused: a test sends one on purpose. A value that is not a number is a
  `TypeError`; the project must be started (`BloblyError`, code -3, otherwise).

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    net.set_signal(can1, "SUT", "Powertrain", "Gear", 4)   # from the next frame
    f = can1.expect(0x100, 1000)
    f = can1.expect(0x100, 1000)                           # one sent after the set
    print(can1.decode(f)["Gear"])                          # 4.0
    try:
        net.set_signal(can1, "SUT", "Powertrain", "Gear", 16)
    except blobly.SignalRefused as e:
        print(e)            # Gear on "Powertrain": 16.0 is past what the 4-bit unsigned "Gear" holds (0.0 .. 15.0)
    net.clear_signal(can1, "SUT", "Powertrain", "Gear")    # back to its stepmod source
```

### E2E on what a script reads and sends

Every frame a channel reads (`recv`, `expect`, a handler) carries **`f.e2e`**, its E2E verdict, a
`blobly.E2eStatus` (equal to its string), wherever its message has E2E on the channel: the row's
`verify:` entry for it, else what its DBC declares (`E2ECounterSignal`, `E2ECrcSignal`,
`E2EProfile`, `E2EDataId`, `E2ETimeout`: [dbc_attributes.md](dbc_attributes.md)). The check is
the engine's, the one the trace's `verify:` runs, and Lua's `frame.e2e` is the same.

| `f.e2e` | the frame |
|---|---|
| `E2eStatus.OK`, `"ok"` | its CRC matches its bytes, and its counter is the next one |
| `E2eStatus.BAD_CRC`, `"bad_crc"` | its CRC does not match its bytes |
| `E2eStatus.REPEATED`, `"repeated"` | its counter repeated the previous frame's: no new data |
| `E2eStatus.SKIPPED`, `"skipped"` | its counter jumped (frames lost, or the sender restarted), or holds a value the profile never sends (Profile 1's 15) |
| `E2eStatus.TRUNCATED`, `"truncated"` | it is shorter than its message, so its E2E fields are not all there |
| `E2eStatus.TIMEOUT`, `"timeout"` | it came later than its message's `E2ETimeout` after the last valid frame (its CRC right, its counter new: not a repeat, nor a value the profile never sends) |
| `None` | its message has no E2E on the channel, or it is a remote frame |

**A frame protected in several windows** — signal groups, each its own CRC, counter and Data ID
over its bytes (a DBC's `E2E*` attributes at `SG_` scope, or `verify:` entries naming
`offset:`/`length:`: [simulation.md](simulation.md#several-protected-signal-groups-in-one-frame-windows))
— is judged in each, and `f.e2e` is the worst of their verdicts (truncated, then bad_crc,
timeout, skipped, repeated). **`f.e2e_groups`** is each window's, by its name: the signal group
holding its CRC signal, else that signal's name, else the message's for the whole payload:
`f.e2e_groups == {"SpeedGroup": "ok", "TorqueGroup": "bad_crc"}` reads `f.e2e == "bad_crc"`.

- **Both are contracts a receiver holds a sender to**: the `verify:` entry is the row's own word for
  what the ECU under test must send, the declaration the network's. A simulated node's `protect:`
  entry is not: it is that sender's own word. A message only a `protect:` entry protects is not
  judged (add a `verify:` entry to judge it), and one that deviates from the declaration on
  purpose (a wrong Data ID to test a receiver's rejection path) reads as a receiver would read it:
  `bad_crc`.
- The counter is judged against the frame of that id the channel read before it, on the same
  handle: the first frame after the handle opens (and under the pytest plugin, which keeps the
  handle from test to test, the first in each test) is judged on its CRC alone. A frame lost before the channel read it makes the next one a skip, as it would
  for any receiver, and so does the first good frame after a run of `bad_crc` ones.
- `timeout` is measured between the stamps the bus gave the frames (SocketCAN's kernel stamp, the
  CAN bridge's clock). A frame with no stamp, whose time is when it was read (`inproc:`, `udp:`,
  and the vendor adapters until they read their stamps), is never late, because a script that
  paused would read as a sender that stopped; and a valid one ends the gap being measured.
- `ch.expect(..., e2e=True)` and `ch.expect_signal(..., e2e=True)` raise **`blobly.E2eError`**
  (code -12) for a frame of the expected message that fails: `e.status` is its verdict and
  `e.frame` the frame. A frame whose message has no E2E raises it too, with `e.status` `None`.
- **`msg.send(**signals)` stamps the E2E the message's DBC declares**: the counter the next of
  the run's sends of that message by name on the channel (0 after each start), then the CRC, over
  whatever `signals` gave those two, as a simulated sender stamps them. The declaration alone: a
  `verify:` or `protect:` entry is not the script's to send by. A declaration that cannot be
  applied (an unknown profile, a CRC signal that is not one byte) raises `Refused` rather than go
  out unprotected. A send that fails after its stamp has used its counter, as a frame lost on the
  wire does. To send the message unstamped on purpose, encode it and send the frame:
  `f = msg.encode(...)`, then `ch.send(f.id, f.data, ext=f.ext)`. `net.fault` breaks a simulated
  sender's protection instead.

`projects/e2e-demo.blobnet` declares two protected messages: BrakeStatus, which its simulated
Chassis sends, and BrakeCommand, which nothing simulated sends. Its rows E2E and E2E_TAP are one
wire, so what one sends the other hears.

```python
import blobly
from blobly import E2eStatus

with blobly.Project("projects/e2e-demo.blobnet") as net:
    can, tap = net.channels.E2E, net.channels.E2E_TAP
    assert can.expect(0x301, timeout_ms=500, e2e=True).e2e == "ok"   # BrakeStatus, from Chassis
    net.fault(can, "Chassis", "BrakeStatus", "bad_crc")
    try:
        for _ in range(100):                       # the frames sent before the fault still pass
            can.expect(0x301, timeout_ms=500, e2e=True)
    except blobly.E2eError as e:
        print(e.status, e.frame)                   # bad_crc Frame(0x301 [...])
    net.clear_faults()
    tap.recv(0)                                    # opened: it hears what is sent from here on
    can.messages.BrakeCommand.send(Demand=300)     # the declared counter and CRC stamped
    assert tap.expect(0x302, timeout_ms=500).e2e is E2eStatus.OK
    raw = can.messages.BrakeCommand.encode(Demand=300)
    can.send(raw.id, raw.data, ext=raw.ext)        # as encoded: CRC and counter 0
    assert tap.expect(0x302, timeout_ms=500).e2e == "bad_crc"
```

### E2E Profile 1 for frames you build

`blobly.e2e` is Lua's `e2e.p01_crc` and `e2e.p01_protect`, for a frame no database describes.
The CRC is the engine's own Profile 1, the one the simulation stamps with, pinned to an
independent implementation: CRC-8 over poly 0x1D with start 0 and no final XOR, over the Data ID
bytes `mode` names and then every byte of the frame but the CRC's own.

- `e2e.p01_crc(data, data_id, crc_pos, counter_pos, mode="both")` is the CRC byte for `data` as it
  stands, the counter read from the low nibble of `counter_pos`. Compare it with the frame's CRC
  byte to check a frame `f.e2e` does not judge; the counter is yours to check then (15 is never a
  Profile 1 counter).
- `e2e.p01_protect(data, data_id, crc_pos, counter_pos, counter, mode="both")` returns `data` with
  `counter` (0..14) in the low nibble of `counter_pos` and the CRC stamped at `crc_pos`.
- Positions are 0-based bytes, as blobly_emb's `[[frame]].e2e` writes them. `mode` is the Data ID
  mode: `"both"` (low byte, then high), `"low"`, or `"alt"` (low for an even counter, high for an
  odd one). `data` is `bytes`, a `bytearray` or a list of byte values.
- A value Profile 1 cannot have raises `ValueError` with the engine's reason: a counter outside
  0..14, a `data_id` past 16 bits, an unknown mode, positions that are not two distinct bytes of
  the frame.

```python
from blobly import e2e

frame = e2e.p01_protect(bytes.fromhex("E8035A000000"), 0x1244, 4, 5, counter=3)
print(frame.hex(" ").upper())                            # E8 03 5A 00 CF 03
print(e2e.p01_crc(frame, 0x1244, 4, 5) == frame[4])      # True
```

### E2E Profile 5 for frames you build

`e2e.p05_crc` and `e2e.p05_protect` are Lua's of the same names: AUTOSAR E2E Profile 5, the one
CAN-FD payloads usually carry, as the simulation stamps it. Its header is 3 bytes at `offset`
(0-based): the CRC low byte, its high byte, then an 8-bit counter. The CRC is CRC-16/CCITT-FALSE
(poly 0x1021, start 0xFFFF, no final XOR) over every byte but its own two, then the Data ID low
byte and high byte; the Data ID is not transmitted.

- `e2e.p05_crc(data, data_id, offset=0)` is the CRC for `data` as it stands, 0..0xFFFF.
- `e2e.p05_protect(data, data_id, counter, offset=0)` returns `data` with `counter` (0..255) at
  `offset + 2` and the CRC stamped at `offset`, low byte first.
- A value Profile 5 cannot have raises `ValueError`: a counter outside 0..255, a `data_id` past
  16 bits, an offset whose header is not in the frame.

```python
from blobly import e2e

frame = e2e.p05_protect(bytes.fromhex("E8035A000000102030405060"), 0x0BEE, counter=1, offset=3)
print(frame[3:6].hex(" ").upper())                                    # A4 66 01
print(e2e.p05_crc(frame, 0x0BEE, 3) == frame[3] | frame[4] << 8)      # True
```

---

## 10. UDS diagnostics

`ch.uds()` opens a UDS (ISO 14229) client on a CAN row, over ISO-TP on the row's bus, or on a
DoIP row over its connection ([DoIP](#11-doip)). It is the Lua `uds.open`: the same rule opens
both (`blobly/udsconn`), and each call is one of the engine's helpers. Answers come back decoded and failures come back typed, so a script parses no UDS
payload of its own. `with` closes the client at the end of the block.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                     # until the simulated nodes listen
    with net.channels.CAN1.uds(tx=0x7E0, rx=0x7E8) as diag:  # sim-demo's SUT
        diag.session(0x01)                                    # b'\x01\x00\x32\x01\xf4'
        print(diag.read_did(0xF190))                          # b'BLOBLYNETV0SUT001', multi-frame
        print(diag.last.rtt_us, "us")                         # the timing of that exchange
        try:
            diag.read_did(0xABCD)
        except blobly.NegativeResponse as e:
            print(hex(e.nrc), e.nrc_name)                     # 0x31 requestOutOfRange
        diag.security_access(0x01)                            # seed, reference key, unlocked
        diag.write_did(0xF1AA, b"\xca\xfe")
        print(diag.raw(b"\x22\xf1\xaa"))                      # b'b\xf1\xaa\xca\xfe', SID included
```

[uds_diag.py](../python/examples/uds_diag.py) is a complete script.

**Opening a client.** `ch.uds(tx=None, rx=None, ext=None)` takes the CAN ids as the Lua `uds.open`
does. `None` is the default, 0x7E0 for `tx` and 0x7E8 for `rx`; 0 is an id like any other. Either
id past 0x7FF makes both 29-bit; `ext=True` makes them 29-bit whatever their numbers (an ECU on
29-bit 0x123, which is another frame than 11-bit 0x123), and `ext=False` states 11-bit, refusing an
id past 0x7FF. An id that is not a CAN identifier (a negative one, or one past 29 bits) is refused.
`diag.tx`, `diag.rx` and `diag.ext` are the ids it opened on.

- **CAN and DoIP rows.** On a DoIP row the addressing is the row's, so `tx`, `rx` and `ext` are
  refused there ([DoIP](#11-doip)). A SOME/IP row is not a diagnostics carrier, and is refused.
- **The project must be started.** A stop lets the client's connection go. The next call after a
  start opens another on the same ids, so a client kept in a variable goes on working. A client
  of a channel that another load did not keep refuses.
- **Threads.** Calls on one client are serialised, so threads may share one; `security_access`
  is one call, seed, key function and key together. `close()` from another thread ends a call in
  progress there within 20 ms of the wait it is in, with `BloblyError` (code -2); a frame already
  handed to the driver is written first. Ctrl-C ends a call made on the main thread the same way,
  as `KeyboardInterrupt` (see [Running](#2-running)). A client nobody closes lets its connection go once it is
  collected, at the next UDS call.

**Security access.** `security_access(level, key_fn=None)` requests the seed for `level` (odd),
computes the key with `key_fn(seed)` and sends it at `level + 1`. Without `key_fn` the key is
blobly_net's reference key, `blobly.reference_key(seed)` (each byte XOR 0xFF), which the simulated
ECUs accept ([security_access.md](security_access.md)). An all-zero seed is ISO 14229-1's "already
unlocked", and no key is sent for it. A wrong key raises `NegativeResponse` (NRC 0x35).

**Authentication.** `authenticate(level, key=None)` unlocks `level` on an ECU that unlocks with 0x29
instead of 0x27 (blobly_emb `[uds] access = "authentication"`, `node.authenticates`): a challenge
(0x29 05), the tester's Ed25519 signature over it — over the level's domain-separated application
message, never the bare challenge a bootloader's proof signs (`docs/security_access.md`) — (0x29 06),
which blobly_emb answers responsePending
while it verifies, a slice per pass, and the call waits through. `key` is the tester seed: `None` or
`"reference"` the dev tester key, 32 bytes, 64 hex characters, or a seed file's path. A wrong key
raises `NegativeResponse` (NRC 0x58; 0x36 the last allowed, then 0x37 for the lockout delay), a
level outside 1..8 or a malformed key `Refused` (or `ValueError`) before anything is sent
([security_access.md](security_access.md#authentication-0x29)).

**DTCs.** The fault memory reads as a model: no 0x19 payload is parsed in Python. Each `Dtc` has
its `code`, its display `name` (`P1234-56`), its `status` byte and `bits`, each ISO 14229-1 status
bit the ECU reports, by name (`testFailed`, `confirmedDTC`, ...). A bit outside the ECU's
availability mask is left out, since the ECU says nothing about it: `d.bits.get("pendingDTC")` is
`None` for a bit the ECU does not report. A DTC is given to `snapshot`
and `extended` by its code or its name. A snapshot DID's size, which the answer does not carry, is
learned by reading the DID once (0x22); `did_size` states one that cannot be read.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                        # until the simulated nodes listen
    with net.channels.CAN2.uds() as diag:       # CAN2's built-in server stores a snapshot
        for d in diag.supported_dtcs():         # 0x19 0A
            print(d.name, hex(d.status), d.bits["confirmedDTC"])   # P1234-56 0x9 True, ...
        print(diag.dtc_count(0x01))             # 0x19 01: 1 has testFailed
        for s in diag.snapshot_ids():           # 0x19 03: P1234-56, record 1
            print(diag.snapshot(s.code, s.record).records[0].dids)  # {0xF195: b'\x01\x00', ...}
        e = diag.extended("P1234-56")           # 0x19 06
        print(e.occurrence, e.aging, e.failed_cycles)   # 3 0 1
```

**Functional addressing.** `ch.uds_functional(functional_id, clients, request)` sends `request`
once, a Single Frame (7 bytes at most) on the functional id, padded and framed as the clients' own
requests are (`padding=`, `format=`; clients padding or framing differently are refused), and each client answers on its own
response id, a multi-frame answer included. It returns a `FunctionalReply` per client, in their
order: `outcome` is `"positive"`, `"negative"`, `"silent"` (nothing within the window, which is
normal for a functional request: ISO 14229-1 has a server not refuse one with 0x11, 0x12, 0x31,
0x7E or 0x7F), `"pending"` (responsePending, then nothing within its P2*) or `"failed"`.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                        # until the simulated nodes listen
    can1 = net.channels.CAN1
    with can1.uds(tx=0x7E0, rx=0x7E8) as sut, can1.uds(tx=0x7E1, rx=0x7E9) as chassis:
        for r in can1.uds_functional(0x7DF, [sut, chassis], b"\x22\xf1\x90"):
            print(r.outcome, r.answer[3:])      # positive b'BLOBLYNETV0SUT001', then the chassis's
```

**Waits.** Every call is bounded by the engine's timing (`blobly/uds`). The first answer is waited
for 1000 ms, which a 0x10 answer's P2 can lengthen and never shorten. Each responsePending (0x78)
is then waited for the ECU's P2* plus 1000 ms. One request never takes more than 120 s from its
send, however often the ECU says pending. An answer that names another request (a late or
repeated one, which a real bus can deliver) is skipped and the wait goes on. What is already
queued when a request goes out is drained first, so it cannot be taken for the answer.

**Timing.** Those waits are the client's attributes, in ms: `timeout_ms` (the first answer, 1000),
`p2_star_ms` (the ECU's P2*, 5000 until a 0x10 answer names its own), `margin_ms` (added to P2*,
1000) and `pending_budget_ms` (one request from its send, 120000). Read, each is the wait as it
stands, a 0x10 answer's adoption included; a read is a call like any other, so after a stop and
start it opens the connection. Set, it holds from the next request on. `ch.uds()`
takes them as keywords too. `timeout_ms` and `pending_budget_ms` are 1 to 3600000, `p2_star_ms` and
`margin_ms` 0 to 3600000; anything else is `Refused`, and nothing changes (a keyword to `ch.uds()`
is refused before anything opens). A 0x10 answer still
adopts its P2* over one you set, and lengthens `timeout_ms` where its P2 needs more, so set P2*
after the session change if the ECU announces the wrong one. What a script set holds on every
connection the client opens. A connection opened after a stop and start begins from it again,
without what a 0x10 answer adopted; one the library opens in place of a lost DoIP connection keeps
the waits as they stood (P2* only where it loosens the new one's). A flash runs a session of its
own, with its own waits.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                           # until the simulated nodes listen
    can1 = net.channels.CAN1
    with can1.uds(tx=0x6F0, rx=0x6F8, timeout_ms=100) as nobody:   # nothing answers there
        try:
            nobody.tester_present()
        except blobly.Timeout:
            print(nobody.last.rtt_us // 1000, "ms")    # about 100, not 1000
    with can1.uds() as diag:
        diag.session(0x01)                            # P2 50 ms and P2* 5000 ms, adopted
        print(diag.timeout_ms, diag.p2_star_ms)       # 1050 5000: P2 plus the margin
        diag.pending_budget_ms = 10_000               # no request past 10 s, however often 0x78 comes
```

**Keeping a session alive.** An ECU returns to its default session when nothing reaches it for
its S3 (5 s by default, ISO 14229-2). `diag.keep_alive(period_ms=2000)` sends TesterPresent with
the positive response suppressed (3E 80) every `period_ms` (250 .. 60000) from a thread of the
engine's, while a session a 0x10 answer established on this client is not the default one and
nothing else went to the ECU for that long — never inside one of the client's calls, which it waits
for. `ch.uds(..., keep_alive_ms=2000)` starts it with the client, and it holds on every connection
the client opens. `diag.keep_alive(None)` stops it.

- Each one listens 200 ms for a refusal, as the Diagnostics panel's does. A refusal says the
  session is no longer known: nothing more is sent until a session is answered again. A
  responsePending (0x78) with nothing after it inside that window, or a failed carrier, is a
  failure. Either is said once, at the client's next call, as a **`blobly.KeepAliveWarning`**.
- `diag.keep_alive_status` is a **`KeepAliveStatus`**: `period_ms`, how many it `sent` and how many
  `failures` on the current connection, and whether it is `running`.
- None of its TesterPresents is `diag.last`, which stays the script's own last exchange.
- A call made while one is in its 200 ms window waits for it, as a Diagnostics panel press does.

```python
import time

import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                         # until the simulated nodes listen
    with net.channels.CAN1.uds(keep_alive_ms=250) as diag:
        diag.session(0x03)                       # extended: kept from here
        time.sleep(0.6)                          # the script does something else
        print(diag.keep_alive_status)            # KeepAliveStatus(period_ms=250, sent=2, failures=0, running=True)
```

**What went wrong.** A failed call raises one of these, each a `BloblyError` with the engine's
message and its code:

| exception | when |
|---|---|
| `blobly.NegativeResponse` | The ECU answered with a negative response. `e.nrc` is its code, `e.nrc_name` ISO 14229-1's name for it, `e.exchange` the `Exchange` it ended. |
| `blobly.Timeout` | Nothing answered within the wait. |
| `blobly.PendingExpired` | The ECU said responsePending (0x78), then nothing more within its P2*. |
| `blobly.UndecodableAnswer` | An answer arrived that cannot be read as one (too short, a DTC list that is not whole records, a negative response that is not `7F <sid> <nrc>`, a snapshot DID whose size cannot be learned). The ECU answered, so the connection is not at fault. |
| `blobly.CarrierFailed` | The carrier failed under the request: the bus (a failed write), or the ISO-TP channel (a frame lost mid-transfer). On DoIP: a negative acknowledgement, or a connection that could not be opened; `blobly.ConnectionLost`, its subclass, is the connection gone ([DoIP](#11-doip)). |
| `blobly.RoutingDenied` | DoIP only, when the client opens: the entity denied the routing activation ([DoIP](#11-doip)). |
| `blobly.WriteGated` | A `NodeClient.write` (or `run_routine`) the DID's write gate (the routine's gate) does not allow yet: nothing was sent ([Nodes and their DIDs](#nodes-and-their-dids)). A `Refused`, code -13. |
| `blobly.Refused` | The request did not go out whole, so the ECU was not asked: an argument out of range (a byte, a DID, a 24-bit group, a routine control or I/O control parameter ISO does not define, an address or size its width cannot hold), a sub-function with the suppress bit (0x80) given to a call that waits for its answer (that is `raw_suppressed`), an even level to `security_access`, a request longer than ISO-TP carries (65535 bytes), a listen-only row. |

`diag.last` is the last exchange, whichever call made it and however it ended: the request as it
went out, the answer, the NRC, whether it went out whole, and its timing.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                        # until the simulated nodes listen
    with net.channels.CAN1.uds(tx=0x6F0, rx=0x6F8) as nobody:   # nothing answers there
        try:
            nobody.tester_present()
        except blobly.Timeout as e:
            print(e)                                            # UDS: no answer to 0x3E (timeout)
        print(nobody.last.sent, nobody.last.answer)             # True b''
```

### Nodes and their DIDs

A project that blobly_emb's `system.toml` describes names its **nodes**, and each node's
`ecu.toml` lays out its DIDs, its parameters and its faults. The system.toml is the one beside the
project, beside one of its databases, or in its folder's parent: what the Diagnostics panel and
the simulated servers read, and `net.system` says which (`None` without one). A script names the
node and the DID; the model supplies the channel and the ids, and the description the bytes.

```python
import blobly

with blobly.Project("projects/described-ecu-demo/described-ecu-demo.blobnet") as net:
    net.wait_ready(5000)                              # until the simulated nodes listen
    zone_a = net.nodes.zone_a                         # a Node; net.nodes.keys() == ["zone_a"]
    print(zone_a.dids.SteerLimit)                     # <Did 0x0110 'SteerLimit' param, 2 bytes, written in extended, level 1>
    with zone_a.uds() as diag:                        # a NodeClient: edge, 0x7C0 / 0x7C8
        print(diag.read("VIN"), diag.read("SteerLimit"))   # BLOBLY-ZONE_A-H723 360
        try:
            diag.write("SteerLimit", 300)
        except blobly.WriteGated as e:                # nothing sent: what the gate needs
            print(e.session, e.level)                 # 3 1
        diag.session(0x03)
        diag.security_access(0x01)                    # level 1, the reference key
        diag.write("SteerLimit", 300)                 # encoded: a u16 of 0..360
        print(diag.read("parameter status"))          # {'SteerLimit': 1}: coded
        print([(d.name, d.fault) for d in diag.dtcs()][0])  # ('U0401-00', 'SpeedImplausible')
        diag.write("SteerLimit", 360)
```

[described_node.py](../python/examples/described_node.py) is a complete script.

**Reaching a node.** `node.uds(channel=None)` is a `NodeClient` on the channel of the run that
reaches it: a CAN channel named after the bus its diagnostic server is on, at its `diag = { req,
rsp }` ids from system.toml (else its ecu.toml's `[isotp]`) — or the ids normal fixed addressing
derives (`addressing = "normal_fixed", sa, ta`: `0x18DA<sa><ta>` / `0x18DA<ta><sa>`), opened in the
width the node declares (29-bit where `ext = true` or by normal fixed addressing, whatever the ids'
numbers: `NodeTarget.ext`) — or a DoIP channel whose `ecu_address` is its entity's logical address.
A `diag` or `[isotp]` blobly_emb would refuse (an addressing other than `"normal"` /
`"normal_fixed"`, a normal fixed pair missing `sa` or `ta`, an `ext` that is not a boolean)
addresses nothing: the node is refused saying why, and a `diag` that cannot be read is not replaced
by the node's `[isotp]`. A node reached on several channels needs one named
(`channel=`, a `Channel` or its name). One reached on none is refused (`Refused`), saying how it is
reached, so the project can be given that row. `node.targets` lists where it is reached.

**DIDs by name.** `node.dids` lists a node's DIDs: those its ecu.toml declares, then the ISO
identification DIDs it does not (`kind` `"unknown"`, read as bytes). Each `Did` has its `id`,
`name`, `kind`, `size`, its `parts` with what each accepts (`hint`, `"u16 0..360"`), and its
`read_gate` and `write_gate` (`None` where none is declared: a DID with no write gate is not
writable). `diag.read(did)` and `diag.write(did, value)` take the name or the identifier:

- `read` is `0x22` decoded by the layout: an `int` or a `bool` for a value of one field, a `str`
  for a text, `bytes` for fixed bytes or a DID of no known layout, and `{label: value}` where
  `did.by_label` (several fields, or a parameter status, whose parts are its parameters). An
  answer that is not the size the description lays out is `UndecodableAnswer`.
- `write` takes a value as `read` returns it, or the parts as keywords (`write("X", a=1, b=2)`),
  encoded by the same layout. Nothing is sent, and `Refused` raised, for a value the layout does
  not hold (`deg: 400 is outside 0..360`) or a DID with no write gate; a value of the wrong type
  is a `TypeError`.

**Write gates.** A described write is planned on what this client's connection has established,
as its own exchanges say: a positive `0x10` sets the session and relocks, a granted `0x27` unlocks
its level, a `0x2E` refused with `0x7F` or `0x33` forgets them. When the gate's session or level is
missing, `write` raises `WriteGated` and sends nothing: `e.session` the session to switch to (0:
none) and `e.level` the security level, whose seed request is `security_access(2 * level - 1)`.
Nothing switches or unlocks on its own; `session()` and `security_access()` (its reference key, or
your `key_fn`) establish it. A real ECU that left its session on its own (an S3 timeout) answers
the write with `0x7F`, which is `NegativeResponse`, and the next write is gated again.

**DTC names.** A `NodeClient`'s DTCs carry `fault`, the name of the node's `[[fault]]` with that
DTC (`node.faults`), and a snapshot DID's size is the description's, so a `0x19 04` does not read
the DID to learn it.

**A node an ODX file describes.** For an ECU that was not built with blobly_emb, a CAN row's
`diagnostics:` entry names a node by its ODX description (a `.pdx`, an ODX file or a folder of
them, and the base or ECU variant to read) and the ids it is reached at
([odx.md](odx.md), [projects/odx-demo.blobnet](../projects/odx-demo.blobnet)). Such a node is in
`net.nodes` beside system.toml's, with or without one: its DIDs are the variant's 0x22 / 0x2E data
identifiers (`kind` `"fields"`, `"text"` or `"data"`), its faults the variant's DTCs, and `read`,
`write` and `fault` work as above. A value the ODX scales linearly (`LINEAR`, `SCALE-LINEAR`) is a
`"number"` part, read as a float in its unit and written as a number; one it maps by a `TEXTTABLE`
is a `"label"` part, read and written as its labels. Its read and write gates are its services'
state-chart preconditions — the sessions their 0x10 transitions name and the level a 0x27 sendKey
unlocks — so `write` raises `WriteGated` until `session()` and `security_access()` have
established them; a value or gate the ODX states in a way not read is said at start.

**Routines by name.** An ODX node's `0x31` RoutineControl services are its routine controls,
`node.routines` (a `Routines`, by name: `node.routines.Start_SelfTest`), and so are an ecu.toml's
`[[routine]]` tables, each as `Start_<name>` and, where it declares them, `Stop_<name>` and
`RequestResults_<name>` — the file gives their records' sizes alone, so the option is bytes, and
the answer an `info` label (`running`, `done`, `stopped`, `failed`) and a number `byte1`, `byte2` …
per byte of its record. Each is a `Routine` — its `name`, the routine `id`, the `control` (`"start"`, `"stop"`, `"results"`), the parts its
request carries past the identifier (`option`) and those its answer returns (`answer`), and its
`gate` (`None`: any session). `diag.run_routine(name, value)` encodes the option as `write` encodes
a value (one part's value, or the parts by label or as keywords; nothing for a request of no
record), refuses it as `write` does — `Refused` for a value the layout does not hold, `WriteGated`
until the connection has the gate's session and level — and returns the answer decoded as `read`
decodes a DID: `None` for a record of no parts, one part's value, or `{label: value}`.

```python
import blobly

with blobly.Project("projects/odx-demo.blobnet") as net:
    net.wait_ready(5000)                                     # until the simulated nodes listen
    with net.nodes.BodyController.uds() as diag:
        diag.session(0x03)                                   # its gate: the extended session
        print(diag.run_routine("Start_SelfTest", Level=3))   # Running
        print(diag.run_routine("RequestResults_SelfTest"))   # {'Status': 'Passed', 'Passes': 42}
```

### Raw ISO-TP

`ch.isotp(tx, rx)` opens a raw ISO-TP (ISO 15765-2) channel on a CAN row: whole messages sent on
CAN id `tx` and received on `rx`, segmented and reassembled by the ISO-TP a `UdsClient` rides, with
no UDS on top. It is for a protocol of your own over ISO-TP, or for a request the UDS helpers would
never build (a malformed one) and the bytes that come back. It is the Lua `isotp.open`, opened by
the same rule (`blobly/udsconn`).

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                                # until the simulated nodes listen
    with net.channels.CAN1.isotp(0x7E0, 0x7E8) as tp:   # sim-demo's SUT, with no UDS on top
        tp.send(b"\x22\xf1\x90")
        print(tp.recv())                    # b'b\xf1\x90BLOBLYNETV0SUT001', reassembled
        tp.send(b"\x22\xf1")                # a DID cut short
        print(tp.recv().hex(" "))           # 7f 22 13: incorrectMessageLengthOrInvalidFormat
        print(tp.recv(100))                 # None: nothing more within 100 ms
```

- **Ids.** Both are given: a raw channel has no default pair. Either past 0x7FF makes both 29-bit,
  as for `ch.uds()`. A DoIP or SOME/IP row is refused: ISO-TP is a CAN transport.
- **What it carries.** Messages of 1 to 65535 bytes (past 4095 the First Frame gives the 32-bit
  length of ISO 15765-2:2016, sent and received), sent in 8-byte frames padded with 0x00 (FD on a
  row the project declares CAN-FD) unless `tx_dl` says longer. It receives frames of any length the
  sender chose, with no keyword: a CAN-FD peer's Single Frame of up to 62 bytes behind the escape
  length, or its First Frame of up to 64 bytes and Consecutive Frames as long. As a sender it honours the receiver's Flow Control (block size,
  STmin, WAIT); as a receiver it asks for no pacing (block size 0, STmin 0) unless told otherwise.
- **Padding and Flow Control.** `ch.isotp(tx, rx, padding=0xAA)` pads every frame with that byte,
  `padding=None` sends each frame as long as its content (a short Single Frame, a 3-byte Flow
  Control). `block_size` (0 .. 255) and `stmin_ms` (a whole 0 .. 127, or 0.1 .. 0.9 for the
  100 .. 900 µs codes 0xF1 .. 0xF9) are the Flow Control it answers a First Frame with; above 0 it
  sends the next Flow Control after each block. `ch.uds()` takes the same three on a CAN row (a
  DoIP row refuses them). Out of range is refused (`ValueError`, `TypeError`, `Refused`) before the
  channel opens, and what was asked holds on every handle opened again after a stop and start.
- **CAN-FD frames and the frame format.** `ch.isotp(tx, rx, tx_dl=64)` sends in frames of up to
  that many bytes (8, 12, 16, 20, 24, 32, 48 or 64; ISO 15765-2's TX_DL): a Single Frame of up to
  `tx_dl - 2` bytes behind the escape length (up to 7 bytes still the classic form), Consecutive
  Frames of `tx_dl - 1`, and a frame longer than 8 bytes padded up to the next CAN-FD length (with
  the padding byte, 0x00 under `padding=None`). Above 8 it needs CAN-FD frames, so a row the project
  declares classic refuses it unless `format` states FD. `format="classic"`, `"fd"` or `"fd_brs"` is
  stated on every frame the channel sends, its Flow Controls included, whatever the row declares
  (None: the row's format); `"classic"` with a `tx_dl` above 8 is refused. `ch.uds()` takes both
  on a CAN row too: `ch.uds(tx_dl=64)` sends a flash download's 0x36 blocks 63 bytes a frame,
  `ch.uds(format="classic")` reaches an ECU that reads classic frames only on a CAN-FD bus.
- **`send(data)`** returns once the message is on the wire. A long one waits for the receiver's
  Flow Control, 1000 ms each (N_Bs) and 120 s for every 4095 bytes of the transfer, and raises `Timeout` when none came.
  It is one call, so Ctrl-C ends it only once it returns.
- **`recv(timeout_ms=1000)`** returns the next whole message, or `None` when none came in time
  (`0` only looks). A transfer begun is kept, and the next `recv` goes on with it, until 1000 ms
  pass with no Consecutive Frame (N_Cr), which raises `CarrierFailed`. Ctrl-C ends the wait within
  100 ms.
- **Errors.** `Refused` for a message it cannot carry (empty, past 65535 bytes) or a send on a
  listen-only row; `CarrierFailed` for the bus or the transfer failing (a frame lost, a frame that
  is not ISO-TP, the receiver reporting overflow).
- **Lifecycle and threads** are a `UdsClient`'s: `with` closes it, a stop and a start let its
  handle go and the next call opens another, calls are serialised (a `send` from another thread
  waits for a `recv` in progress), and `close()` from another thread ends a call in progress within
  20 ms.
- **One per id pair.** Two channels on one `rx`, a `UdsClient` on it included, each answer a First
  Frame with a Flow Control of their own.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    net.wait_ready(5000)                    # until the simulated nodes listen
    with net.channels.CAN1.uds(stmin_ms=5, block_size=8, padding=0xCC) as diag:
        print(diag.read_did(0xF190))        # its answer in blocks of 8 frames, 5 ms apart
```

---

## 11. DoIP

A DoIP row (ISO 13400) is diagnostics over Ethernet: no frames, but a TCP connection to an entity
at a logical address. `ch.uds()` on it opens the same `UdsClient` over that connection, routing
activation included, so every call of [UDS diagnostics](#10-uds-diagnostics) works unchanged,
with the same waits and errors. `ch.discover()` asks the entity who it is, and
`blobly.doip_listen()` hears the announcements entities send unasked. They are the Lua
`uds.open`, `doip.discover` and `doip.listen`, by the same rules (`blobly/udsconn`).

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    doip1 = net.channels.DoIP1                   # an entity this process hosts
    print(doip1.iface)                           # doip:127.0.0.1:30042, the run's own port
    print(doip1.discover())                      # DoipAnnouncement(vin='BLOBLYNETV0SUT001', ...)
    with doip1.uds() as diag:                    # TCP, then routing activation
        print(hex(diag.tester), hex(diag.ecu))   # 0xe80 0x1000, the row's addresses
        print(diag.read_did(0xF190))             # b'BLOBLYNETV0SUT001'
        print([d.name for d in diag.supported_dtcs()])   # ['P1234-56', 'B2BCD-EF']
        reply, = doip1.uds_functional(None, [diag], b"\x22\xf1\x90")   # to 0xE400
        print(reply.outcome, reply.answer[3:])   # positive b'BLOBLYNETV0SUT001'
```

[doip_diag.py](../python/examples/doip_diag.py) is a complete script.

**Opening a client.** The connection goes from the row's `tester_address` to its `ecu_address`,
`diag.tester` and `diag.ecu`; `tx` and `rx` are refused there, and `diag.tx` / `diag.rx` are
`None`. The open is bounded: the TCP connect and the routing activation within 7 s in all, the
activation answer within 2 s of the connect. A row's entity that this process hosts runs on a port of its own for the run, which
`ch.iface` shows after `start()`. Like any channel open, the open holds the project's state while
it runs, so on an entity that does not answer, other threads' calls wait for its bound. One client
at a time holds a row's connection: an entity takes
one tester address on one connection (ISO 13400-2), so a second `ch.uds()` is refused while the
first is open. Close it, or share it. Between calls the library answers the entity's alive checks
on the connection (ISO 13400-2), so an idle client keeps it. A connection that goes while idle is
the next call's `ConnectionLost`, its `exchange` `None` since that request never went out, and a
0x27 key is sent only on the connection that gave its level's seed: across a reconnect, or a
stop and start, it is refused.

**A node behind a gateway.** A DoIP entity may be a gateway to nodes behind it, a CAN node with no
network of its own (ISO 13400-2 routing). `diag.retarget(address)` moves the client's requests to
that node's logical address, and the answers it takes to the node's, on the same connection.
`diag.retarget()` goes back to the row's `ecu_address`, and `diag.ecu` follows either way. A
gateway may route only for a tester that unlocked it on that connection (blobly_emb's sysnode
does), so unlock the gateway first and retarget after. A new connection (a lost one reopened, a
stop and start) keeps the target, but not the gateway's unlock: a gateway that routes only an
unlocked tester then refuses the node's requests with a negative acknowledgement
(`CarrierFailed`) until it is unlocked again. On such a new connection a 0x27 key goes only to a
target that answered its seed there: the gateway's seed is not the node's. Another target is another
ECU, so the client's waits go back to what the script set (the rest to the engine's), without what
a 0x10 answer of the old target adopted, and the snapshot DID sizes it learned are forgotten (the
ones `did_size` stated are kept). `retarget` is refused inside a `security_access` key function,
whose key answers the old target's seed. On a CAN row a client's target is its ids, and `retarget`
is refused.

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    with net.channels.DoIP1.uds() as diag:
        diag.security_access(0x01)          # unlock the gateway, on this connection
        diag.retarget(0x2000)               # its node, on the same connection
        try:
            diag.read_did(0xF190)
        except blobly.CarrierFailed as e:   # sim-demo's entity has no node behind it
            print(e)                        # DoIP: diagnostic message negative ack (0x03)
        diag.retarget()                     # back to the entity, the row's ecu_address
        print(hex(diag.ecu), diag.read_did(0xF190))   # 0x1000 b'BLOBLYNETV0SUT001'
```

**What goes wrong on DoIP**, besides what any UDS call raises:

| exception | when |
|---|---|
| `blobly.RoutingDenied` | The entity denied the routing activation as the client opened (or opened again after a lost connection). `e.routing_code` is the response code, `e.routing_name` ISO 13400-2's meaning, `e.hint` what to do about it (`""` where there is nothing to add), `e.tester` the tester address it was asked for. Code -9. |
| `blobly.ConnectionLost` | The connection is gone: the entity closed it, it was reset, a message stalled halfway, or a write did not go out within 2 s. A `CarrierFailed`, code -10; `e.exchange` is the `Exchange` it ended (its `sent` says whether the request went out whole). The client's next call opens a new one, which a `close()` from another thread ends like a call: routing activation again, with the session and security state of the old one gone. |
| `blobly.CarrierFailed` | A connection that could not be opened (nothing listens, no routing activation answer), or a negative acknowledgement of a request (an unknown target address). |

**Functional addressing.** `ch.uds_functional(address, [diag], request)` sends `request` to the
functional logical address (`None` is 0xE400) on the client's connection, and the entity answers
from its own address. One connection reaches one entity, so it takes the row's one client and
returns one `FunctionalReply`. An address the entity does not answer is negatively acknowledged:
an outcome of `"failed"`, with the reason in `r.error`.

**Discovery.** `ch.discover(timeout_ms=1200)` sends a vehicle identification request to the row's
entity and returns its answer, a `DoipAnnouncement`: `vin` (`None` when it has none), its
`logical_address`, `eid` and `gid` (6 bytes each), and `source`, the `"host:port"` it came from.
What an entity announces need not be what it serves at DID 0xF190, so a test can read both.
`Timeout` when nothing answered.

`blobly.doip_listen(window_ms=1000, *, port=None, ip6=False, channel=None)` hears the
announcements entities send unasked, for `window_ms`, in the order heard. That is how a tester
finds ECUs it was never told about. Nothing is queued for a listener that is not there, and an
entity announces as it comes up (three times, 500 ms apart, by default): listen right after
`start()`. `channel` listens on the port a DoIP row's entity is on, over IPv6 when its address is
IPv6; a `port` that contradicts it is refused. Without `channel`, `port` defaults to 13400.

```python
import blobly

with blobly.Project("projects/doip-announce-demo.blobnet") as net:   # Talker announces for 4 s
    for a in blobly.doip_listen(1200, channel=net.channels.Talker):
        print(a.vin, hex(a.logical_address), a.source)   # ANNOUNCERVIN00001 0x1000 127.0.0.1:30001
```

`discover` and `doip_listen` with `channel` need the project started: a hosted entity's row names
its run's port only then. IPv4 is the verified path; [doip.md](doip.md) has the IPv6 caveat.

**In pytest**, the `diag` fixture is a DoIP client when a test names the row by parametrizing it,
`@pytest.mark.parametrize("diag", ["DoIP1"], indirect=True)`; with `["CAN1", "DoIP1"]` the test
runs over both carriers, as `test_the_sut_reports_its_vin` in
[test_sim_demo.py](../python/examples/test_sim_demo.py) does.

---

## 12. SOME/IP

`blobly.someip` is the Lua `someip.send`, `someip.call` and `someip.listen`, by the same rules
(`blobly/someip`): messages sent from a local port and what that port heard back, one request
answered, and what a port already carries. None of them needs a project, and none needs a
SOME/IP row: a destination is an IPv4 `"host:port"`. A message is a `SomeipMessage`, its header's
fields and the payload, raw bytes (the layout belongs to the deployment, not to the tester).

```python
from blobly import SomeipMessage, Timeout, someip

try:   # blobly_emb's examples/host_someip: the node on 30490, its peer port 30491
    answer = someip.call("127.0.0.1:30490", SomeipMessage(0x0100, 0x0001, b"\x01"), timeout_ms=300)
    print(answer.type, answer.return_code, answer.payload)   # response 0 b'...'
except Timeout:
    print("no node on 127.0.0.1:30490")                       # what this prints with none running
heard, malformed = someip.listen(300, port=30491)             # what the node publishes to its peer
print(len(heard), malformed)
```

[someip_node.py](../python/examples/someip_node.py) is a complete script.

**Sending.** A blobly_emb node accepts datagrams only from its configured peer endpoint and
answers that endpoint, so `send` and `call` go out FROM a local `port` (`None`: 30491) and hear
the answers on that same socket. Give `service`, `method` and `payload`; a field left `None` takes
its default: `type` a notification for an event id (bit 15 of `method`) and a request otherwise,
`iface` 1, `client` 0x1234 for a request (the node refuses client 0) and 0 for a notification,
`session` the run's next for a request. A request's session goes out once per run, given or not,
so a late reply to one request can never complete another; a session already sent is refused.
Only requests and notifications are sent.

**`someip.call(to, request, *, port=None, timeout_ms=1000)`** returns the RESPONSE or ERROR
mirroring the request's Request ID as soon as it arrives from `to` (`timeout_ms` at least 1), a
`SomeipMessage`: an ERROR is
an answer, with `type` `"error"` and its `return_code`. Events, other senders and stale replies to
an earlier session are skipped. `Timeout` when nothing answered; `Refused` for an event id, client
0 or another type.

**`someip.send(to, msgs, *, port=None, window_ms=1000)`** sends one message or a list of them,
then returns what the port heard for `window_ms`, a `SomeipHeard`: `messages` in the order heard
(a datagram packing several gives each) and how many datagrams were `malformed`, not SOME/IP to
their end. It unpacks as `messages, malformed`.

**`someip.listen(window_ms=1000, *, port=None, group=None, group_iface=None, channel=None)`**
hears what the network already carries on `port` (`None`: 30490): a node's events to its peer
(listen on the peer port), a service's events on a multicast `group`, SD offers (join the SD
group). Nothing is sent and nothing is subscribed to, so an event a service sends only to
subscribers is not heard ([ethernet_architecture.md](ethernet_architecture.md)). `group_iface`
is the interface the group is joined on, by name (`"eth1"`, `"Ethernet 2"`) or by an address it
holds (`None`: the default interface); one this host does not have is refused, naming the ones it
has. `channel`, a SOME/IP row of the started project, listens on its bind host, port, group and
group interface; a `port`, `group` or `group_iface` contradicting it is refused.

A port another listener of this process holds is refused, whichever call holds it: two sockets
on one UDP port split its stream rather than share it. Every wait is its window or timeout, and
Ctrl-C ends it within 100 ms (the exchange then finishes on its own).

---

## 13. Flashing

`blobly.flash.program` is the Lua `flash.program`: the download session against a blobly_emb
bootloader (0x10 02, 0x29 authentication, erase, 0x34 / 0x36 / 0x37, the check routine, 0x11),
the session `cmd/flash` and the GUI's Flash panel run (`blobly/flash`). `flash.BootSim` is a
simulated bootloader, to rehearse a flash with no board.

```python
import blobly
from blobly import flash

with blobly.Project("projects/sim-demo.blobnet") as net:
    can1 = net.channels.CAN1
    with flash.BootSim(can1) as boot:        # stands in for the board; drop it for a real one
        report = flash.program(can1, bytes(4096), progress=lambda done, total: None, quiet=True)
    print(report)                 # FlashReport(bytes=4160, blocks=65, ..., auth='authenticated', ...)
    print(boot.report.verified)   # True: the CRC the image header states matched
```

[flash_ecu.py](../python/examples/flash_ecu.py) is a complete script.

**`flash.program(target, image, *, base=None, sw_version=None, auth=True, seed=None,
seed_file=None, progress=None, quiet=False, tx=None, rx=None)`** returns a `FlashReport`.
`target` is a `Channel` of the started project, opened on `tx` / `rx` (`None`: 0x7B0 / 0x7B8, as
`cmd/flash`) and closed after, or a `UdsClient` — its ids, and the connection a handoff to the
bootloader was made on (`tx` and `rx` are refused then). `image` is `bytes`, or the path of a raw
`.bin`, which gets its header here, or of a BLBT `.img`, sent as it is. `base` is where it goes
(0x08020000, the app slot), `sw_version` a raw image's header version (1).

With `auth` the session signs the bootloader's 0x29 challenge with the tester seed: `seed` (64
hex characters), else the file `seed_file` names, else `$BLOBLY_FLASH_SEED`, else the dev tester
seed. Both, a malformed seed, or a seed with `auth=False`, are refused before anything is sent.
`progress(done, total)`, in blocks, is called at each whole percent and the last block, on the
calling thread, while the flash holds the engine: it may print or record, and a call into blobly
from it is refused (`BloblyError`, code -3). Without it a `flash: transfer ...` line is printed per tenth. Each milestone
prints a `flash: ...` line; `quiet` prints none.

**What goes wrong.** A step the bootloader refused raises `NegativeResponse` with its NRC (a wrong
key is 0x35 at `send proof`, and nothing is erased); one it did not answer `Timeout`.
`blobly.FlashFailed` (code -11) is the session's own verdict: an erase or check routine that
failed (the image is not marked valid), a malformed download answer. A `progress` that raises
stops the transfer before the check, so the image is never marked valid, and its exception is
raised; Ctrl-C does the same within 100 ms once the session runs (opening a `Channel`'s connection
first is bounded as `ch.uds()`'s open is). The client is usable again after either.

**`flash.BootSim(channel, tx=None, rx=None)`** serves a CAN row of the started project as a
blobly_emb bootloader, hearing requests on `tx` and answering on `rx` (the tester's ids, 0x7B0 /
0x7B8 by default), by the rules of blobly_emb's `boot/prog.v`: 0x29, erase and download only in
the programming session, a session change or a reset relocking it, the 0x29 proof verified
against the dev tester key, a download only after an erase and its blocks in sequence, and the
check routine passing only for a valid BLBT header and the body CRC it states. `boot.stop()` (or the end of its `with` block) stops it and
returns a `BootReport`, kept as `boot.report`. Stop it before the project.

---

## 14. Replay and recording

`net.replay` plays a recording onto channels of the started project, and `net.record` writes what
channels carry to a file, as the Lua `replay.start` and `record.start` do (`blobly/replay`). A
replay is the engine's player, the one the GUI's Replay panel drives: one clock over every channel
it plays onto, and the ECU under test subtracted by DBC sender, as each row's `replay:` block says.

```python
import os, tempfile
import blobly

with blobly.Project("projects/replay-demo.blobnet") as net:
    ch = net.channels.REPLAY1
    path = os.path.join(tempfile.mkdtemp(), "capture.log")
    with net.record(path, ch) as rec:
        with net.replay(ch, paused=True, loop=False) as r:
            print(r.notes)          # ['REPLAY1: 60 frames, 0 withheld']
            r.seek(1.5)             # seconds into the recording
            r.set_speed(4)
            r.resume()
            assert r.wait_done(5000)
            print(r.status())       # ReplayStatus(state='finished', ..., sent=30, ...)
    print(rec.stop())               # RecordCounts(frames=30, ours=30, theirs=0, missed=0, dropped=0)
    print(open(path).readline())    # (113709.238217) REPLAY1 100#512FE77397100000 T
```

[replay_record.py](../python/examples/replay_record.py) is a complete script.

**`net.replay(channels, source=None, *, speed=None, loop=None, paused=False, exclude=None,
bus=None)`** returns a `Replay`. `channels` is a `Channel` or its name, or a list of them on one
clock. What is left `None` the rows' `replay:` blocks say: `source` (a candump `.log` or an `.mf4`),
`speed`, `loop`, and `exclude`, the nodes subtracted by DBC sender; `bus` names the recorded bus,
for one channel, where the recording holds several. `paused` starts it paused at its beginning.
It is refused (`Refused`) where it would play something other than asked: no source, a recorded
bus that does not resolve, an exclusion no channel's database declares, two channels on one wire,
nothing left to play after the subtraction, or rows disagreeing about what was left `None`.

`pause()`, `resume()`, `seek(position_s)`, `set_speed(speed)` and `set_loop(on)` are applied before
they return, so `status()` then says so; a finished replay resumes from the start, and a seek
leaves it paused where it was moved. They may come from any thread. `wait_done(timeout_ms=10000)`
waits for a non-looping replay to run out, or for it to be stopped: `True` when it did, `False`
when the time ran out (`None` waits for ever; Ctrl-C ends it within 100 ms). `stop()`, or the end
of its `with` block, stops it and lets its buses go; a stop of the project stops every replay and
recording too (a recording that failed is then a `RuntimeWarning`). `status()` still answers after a stop, `ended` true. A replay sends through handles of its own, not
the channel's: its frames reach the channel's handle as any other node's do, so `ch.load()` counts
them as they are read.

**`net.record(path, channels)`** writes what `channels` (one per wire, and no two of one name)
carry to the candump `.log` at `path`, created or truncated once their buses are open, until
`stop()` or the end of its `with` block. A line per frame as
it is read: `(t) <channel> <id>#<data> T`, `t` the host's monotonic clock in seconds
(`blobly.now_ms() / 1000`). The last token is the origin, as `candump -x` and python-can write a
direction: `T` for a frame this process sent — the tester, a simulated ECU or a replay alike, which
the format cannot tell apart — and `R` for the rest. The file replays as it is, and the GUI's
Record writes the same lines.

---

## 15. Testing with pytest

Tests run on [pytest](https://docs.pytest.org/): plain `assert`, fixtures and pytest's own
reports. `blobly` brings a pytest plugin, `blobly.pytest_plugin`, whose fixtures start the
project, and the channels' `expect` and `expect_signal` do the waiting. There is no copy of the
Lua prelude's `test` and `check.*`. pytest is not a dependency of `blobly`: install it yourself
(`pip install pytest`, 7.0 or newer).

**A suite asks for the plugin** in its root `conftest.py`:

```python
pytest_plugins = ["blobly.pytest_plugin"]
```

and names its project in its ini file (`pytest.ini`, or `[tool.pytest.ini_options]` in
`pyproject.toml`), relative to that file:

```ini
[pytest]
blobly_project = projects/sim-demo.blobnet
```

`pytest -p blobly.pytest_plugin`, or `addopts = -p blobly.pytest_plugin` in the ini file, loads
it too. The plugin is never loaded on its own (it registers no pytest entry point): an installed
`blobly` adds nothing to a suite that has not asked for it, and a source checkout, which has no
entry points, loads it the same way an installed package does.

`--blobly-project=PATH` on the command line, relative to the working directory, overrides the ini
value. Write it with `=`: pytest reads a separate `PATH` as a test path before the plugin has
added the option.

Rows attached elsewhere than the project says (`blobly.Project`'s `interfaces`, [Projects](#3-projects))
are the ini value `blobly_interfaces`, one `NAME=IFACE` a line, or `--blobly-interface=NAME=IFACE`
on the command line, repeatable, which replaces the ini's for that row. pytest's header names them.

```ini
[pytest]
blobly_project = projects/bench.blobnet
blobly_interfaces =
    BusA=inproc:BusA
    BusB=inproc:BusB
```

| fixture | what |
|---|---|
| `project` | The started `blobly.Project`. Its run is the test module's: started at the module's first test that asks for it and stopped after the module's last test, so a module may also bring up a project of its own; with `blobly_run = session` it is the session's (below). Each test's setup reads away what the CAN channels' handles hold queued, opening a handle that is not open, and lets go of the channels' UDS clients: the test hears every frame that arrives from then on, one that comes before its first `expect` included, and nothing an earlier test left queued (nor its newest frames: `latest` and `value` answer from what arrives during the test; where the engine's newest-frame reader stays behind, the handle is replaced as one that will not read is), while the channel stays on the bus. After each test, the handlers it registered are dropped and the faults it armed cleared. A test that stopped the run finds it started again in the next one. After each start the fixture waits until the run's loops have opened their buses (`wait_ready`), so a test's first request does not go out before a simulated node listens; a loop that failed is left to the test that uses its row, as a row that does not open is (`blobly_channels`). |
| `can1`, `can2`, ... | One per enabled channel of the project, named after it: the started project's `Channel` of that name. |
| `diag` | A `UdsClient`, closed after the test: on the project's first enabled CAN channel at the default ids (0x7E0 out, 0x7E8 back), else its first DoIP one, or on the channel a test names with `@pytest.mark.parametrize("diag", ["DoIP1"], indirect=True)` ([DoIP](#11-doip)). A name no channel has is a node of the system model, and the fixture a `NodeClient` on it (`["zone_a"]`, [Nodes and their DIDs](#nodes-and-their-dids)). Other ids are `can2.uds(tx, rx)` in the test. |

**The channel fixtures' names** are the channels' names lowercased, every character that cannot be
in a Python name made `_`, and `_` put before a leading digit: `CAN1` is `can1`, `CAN-1` is `can_1`,
`2nd bus` is `_2nd_bus`. They are read from the project, loaded but not started, as pytest
configures. A name two channels come to, a Python keyword, or another fixture's (the plugin's,
pytest's own such as `tmp_path`, another plugin's) gets no fixture, and pytest warns at its start which channels those are; a test reaches them as
`project.channels[...]`. A fixture of the same name in a suite's conftest.py is the suite's.

**One run per module, or per session.** Between two modules the run stops: the simulated nodes'
and generators' frames pause, a vendor adapter's channel leaves the bus, and the next module starts
everything from its initial state. A device under test that supervises those frames sees a timeout
at every module boundary. `blobly_run = session` in the ini file keeps one run for the whole
session, and `--blobly-run=session` (or `--blobly-run=module`) on the command line overrides it:

```ini
[pytest]
blobly_project = projects/sim-demo.blobnet
blobly_run = session
```

Under `session` a module cannot bring up a project of its own, since a process holds one run, and
what a test changed in a simulated node or a generator (a session, a DTC, a generator's value or
cycle) reaches the next module. The per-test rules stay: handlers dropped, background senders
stopped, faults cleared, a run a test stopped started again.

**A channel stays on the bus from test to test.** Its handle is opened at the first test of the run
and kept until the run stops, since closing it takes a vendor adapter's channel off the bus (where
the adapter is the only other node, the device's frames go unacknowledged while it is away). Each
setup reads the handle's queue away, for at most 200 ms, so a busy bus cannot hold the setup. So
what a handle counts runs from that first test, not from each test: `load()` and `diagnostics()`,
the NM reading (`ch.nm()`), the J1939 address directory and the transfers in progress
(`ch.j1939()`). The J1939 messages and faults completed from the frames a setup reads away are let
go as those frames are, and the E2E counter check begins again at each test (its first frame of a
message judged on its CRC alone), so a sender's counter an earlier test moved on (a `drop` fault,
since cleared) is not judged in a later one; a LIN bus is tapped afresh for each test, which
holds no device.

**A row that does not open** at a test's start (an adapter unplugged, a Vector channel with no
hardware assigned) is said, by the ini value `blobly_channels`:

| `blobly_channels` | what |
|---|---|
| `lazy` (default) | The tests run; one `PytestWarning` per row and run names the row, its interface and the adapter's message (`blobly: CAN2 (vector:2@500000) did not open: ...`), and the test that uses the row meets the error. For a suite that runs on purpose with a row's hardware absent. |
| `required` | Every enabled row must open, LIN buses included: otherwise each test's setup is an error with that one line as its message, no traceback. |

What a test changes in the simulated ECUs (a UDS session, cleared DTCs) lasts until its run ends:
the module's, or the session's. A test file:

```python
def test_the_sut_answers(can1):
    can1.send(0x101, b"\x05")
    assert can1.expect(0x102, timeout_ms=500).data[0] == 6


def test_the_answer_decodes(can1):
    can1.messages.Request.send(ReqCode=5)
    can1.expect_signal("Response", "RespCode", 6, timeout_ms=500)


def test_the_vin(diag):
    assert diag.read_did(0xF190) == b"BLOBLYNETV0SUT001"
```

On a message with E2E, `e2e=True` adds its check to the wait, so a frame that a receiver would
reject fails the test ([E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends)):

```python
def test_brake_status_is_protected(e2e):     # e2e-demo's channel E2E
    assert e2e.expect(0x301, timeout_ms=500, e2e=True).e2e == "ok"
```

**A failed expectation** is a test failure. Its message says what was expected and what came
instead, and the traceback ends at the test's own line:

```text
    def test_late(can1):
        can1.send(0x101, b"\x05")
>       can1.expect(0x555, timeout_ms=300)
E       blobly._lib.Timeout: CAN1: expected a frame 0x555 within 300 ms; 29 other frames came: 16 of 0x300, 6 of 0x301, 3 of 0x100, 3 of 0x700, 1 of 0x102
```

**Reports** are pytest's own. `--junitxml=report.xml` writes the JUnit XML a CI server reads,
each failure with the same message; `-x`, `-k`, `-q` and the rest work as usual. The exit
status is pytest's: 0 when every test passed, 1 when one failed.

The complete suite is [test_sim_demo.py](../python/examples/test_sim_demo.py), with its
[conftest.py](../python/examples/conftest.py) and [pytest.ini](../python/examples/pytest.ini).
VS Code's Testing panel runs and debugs it ([vscode.md](vscode.md#the-testing-panel)). The
plugin makes the fixtures at run time, so annotate a test's parameters (`can1: Channel`,
`diag: UdsClient`) for an editor to complete them.

---

## 16. Threads

- **Load the engine on the main thread** (`blobly.init()`). After that any thread may call in. A
  thread is attached to the engine on its first call and detached when it ends, without you
  doing anything.
- **Loading, starting and stopping, and opening or closing a channel, are serialised** by the
  package, so threads may share a project.
- **Use a channel from one thread at a time.** Some drivers forbid two threads on one handle
  (Kvaser's canlib), and others keep state that a receive updates and a send or a health check
  reads (SocketCAN). Give each thread its own channel. A Python `Channel` is one handle.
- **`run()` runs on the thread that calls it**, and its handlers run there too.
- **A background sender and a keep-alive run on threads of the engine's**. The senders
  and generators on a wire share one sending thread and one handle that only sends ([Sending in
  the background](#sending-in-the-background)); a
  keep-alive waits for the client's call in progress and sends between calls.

```python
import threading
import time

import blobly


def frames_in(ch, seconds):
    """How many frames `ch` received in `seconds`."""
    end, n = time.monotonic() + seconds, 0
    while time.monotonic() < end:
        n += ch.recv(100) is not None
    return n


with blobly.Project("projects/sim-demo.blobnet") as net:
    counts = {}
    worker = threading.Thread(target=lambda: counts.update(CAN2=frames_in(net.channels.CAN2, 1.0)))
    worker.start()                                 # CAN2 is the worker's; CAN1 stays the main thread's
    counts["CAN1"] = frames_in(net.channels.CAN1, 1.0)
    worker.join()
    print(counts)                                  # about {'CAN1': 92, 'CAN2': 7}
```

---

## 17. Errors

| exception | when |
|---|---|
| `blobly.BloblyError` | The engine refused, or a call failed (its subclasses say how: `Refused`, `FaultRefused`, and the ways a UDS call fails): a project that does not load, a channel that will not open, a send the transport refuses, a listen-only row, a channel of an earlier load, an ambiguous name, an unknown signal in `encode`. Also: no engine found, a first load off the main thread, a Python that is not CPython. `str(e)` is the engine's message; `e.code` says which kind. |
| `blobly.FaultRefused` | A `Refused` (code -1): the engine refused a fault that could not take effect, and armed nothing (see [Fault injection and E2E](#9-fault-injection-and-e2e)). |
| `blobly.SignalRefused` | A `Refused` (code -1): the engine refused a signal value that could not reach the wire, and set nothing (see [A signal of a simulated message](#a-signal-of-a-simulated-message)). |
| `blobly.GeneratorRefused` | A `Refused` (code -1): the engine refused a generator call that could not take effect (see [Generators](#generators)). |
| `blobly.Timeout` | Nothing came within the wait: an `expect` or `expect_signal` saw no match (the message says what was expected and what came instead), a UDS request or a SOME/IP call nothing answered, a raw ISO-TP send whose receiver sent no Flow Control, a `latest` or `value` whose engine reader had not taken what was queued within a second. A `BloblyError`, code -5. |
| `blobly.FlashFailed` | A flash's own verdict: the bootloader's answers say the flash did not happen (see [Flashing](#13-flashing)). A `BloblyError`, code -11. |
| `blobly.E2eError` | An `expect` or `expect_signal` with `e2e=True` read a frame of its message that failed its E2E check, or whose message has no E2E (`e.status` `None`): see [E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends). A `BloblyError`, code -12. |
| `ValueError` | An argument no CAN frame or wait can have: an id that is not an integer of at most 29 bits, more than 64 bytes of data, a NUL in a path or signal name, a timeout past 2^31 - 1 ms, a timer period that is not a number of at least 1 ms, a `run()` duration that is not a finite number, zero or more. A fault's `ms` that is not more than 0 (or past 2^31 - 1), a fault's `Message` of another channel or of a name its channel shares. An `on_message` id past the width its `ext` names (29 bits when `None`). What Profile 1 or Profile 5 cannot be, in `blobly.e2e`, with the engine's reason. A SOME/IP header field past its width, a nonzero `return_code` or a payload past one datagram on a message sent, a call's timeout under 1 ms. A flash's `base` past 32 bits, a NUL in its `seed_file`, an image past 2 GiB. |
| `TypeError` | A timeout that is not a finite number (or `None`, which `expect` refuses too), a signal value that is not a number, an `on_message` id that is not an int, `None` or a `Message`, or an `ext` that is not a bool or is given beside a `Message` or `None`. A fault's or an `e2e` call's argument of the wrong type. |
| `AttributeError` | An unknown name as an attribute: `net.channels.NOPE`, `msgs.NOPE`, `signals.NOPE`. The message lists the names there are; `hasattr` and `getattr(c, name, default)` read it as absent. |
| `KeyError`, `IndexError` | An unknown name by `["NOPE"]`, a position past the end. |
| `RuntimeWarning` (a warning) | A `with` block's stop found a loop that outlived the stop's bound. A reload (`load()`, or `start()` reloading) dropped the handlers of rows that went, named in it. |

`BloblyError.code` is bb.h's:

| code | meaning |
|---|---|
| -1 | refused, with the reason in the message |
| -2 | no such bus handle, or a closed one |
| -3 | the wrong state: nothing loaded, not started, already started, a previous run still releasing, a channel or message of an earlier load or run |
| -5 | `blobly.Timeout`: nothing came within the wait |

A UDS call's failures are subclasses, each with a code of its own: see
[UDS diagnostics](#10-uds-diagnostics).

| code | exception | meaning |
|---|---|---|
| -1 | `blobly.Refused` | refused (every `BloblyError` with code -1 is one) |
| -4 | `blobly.NegativeResponse` | the ECU answered with a negative response |
| -5 | `blobly.Timeout` | nothing came within the wait: no UDS answer, no match for an expectation, or a `latest` the engine could not answer as of the call |
| -6 | `blobly.PendingExpired` | responsePending (0x78), then nothing within the ECU's P2* |
| -7 | `blobly.UndecodableAnswer` | an answer arrived that cannot be read as one |
| -8 | `blobly.CarrierFailed` | the carrier failed under the request |
| -9 | `blobly.RoutingDenied` | a DoIP entity denied the routing activation |
| -10 | `blobly.ConnectionLost` | the DoIP connection is gone (a `CarrierFailed`) |
| -11 | `blobly.FlashFailed` | a flash ran, and the bootloader's answers say it did not happen |
| -12 | `blobly.E2eError` | a frame an expectation required to pass its E2E check did not |
| -13 | `blobly.WriteGated` | a described write not sent: the connection lacks the session or level its gate needs (a `Refused`) |

```python
import blobly

with blobly.Project("projects/sim-demo.blobnet") as net:
    try:
        net.channels.CAN1.send(0x800, b"")     # 0x800 does not fit an 11-bit id
    except blobly.BloblyError as e:
        print("refused:", e, "code", e.code)   # ... does not fit a 11-bit identifier, code -1
    try:
        blobly.Project("projects/sim-demo.blobnet").start()
    except blobly.BloblyError as e:
        print("one run per process, code", e.code)   # -3
```

---

## 18. Reference

Import everything from `blobly`, and the E2E helpers, SOME/IP, flashing, the WSL bridge, Vector
assignment and a LIN bus by address from `blobly.e2e`, `blobly.someip`, `blobly.flash`, `blobly.bridge`, `blobly.vector` and `blobly.lin`. The submodules
`blobly.project`, `blobly.events` and `blobly.faults` are the implementation, and their other
names are not part of the interface.
`python/tests/test_docs.py` checks that every public class, method, property and attribute of
the package is named in this section.

### Module `blobly`

| name | what |
|---|---|
| `blobly.init()` | Loads the engine. Call it on the main thread before any other thread calls in. |
| `blobly.version()` | The engine's version, v.mod's spelling (`"2026.10.01"`). |
| `blobly.now_ms()` | The host's monotonic clock in ms (a float): the clock of a received frame's `t_ms`, so `f.t_ms - sent_at` is a latency (on a wire that stamps frames, or one read while the answer arrives). |
| `blobly.wait_released(timeout_ms=None)` | Waits until the process is free for a start: `True`, or `False` once `timeout_ms` passed (`None` waits for ever). Ctrl-C ends the wait within 100 ms. |
| `blobly.reference_key(seed)` | blobly_net's reference key for a 0x27 seed (each byte XOR 0xFF), the key the simulated ECUs accept. |
| `blobly.doip_listen(window_ms=1000, *, port=None, ip6=False, channel=None)` | The DoIP announcements heard for `window_ms`, each a `DoipAnnouncement`: on `port` (13400), or on the port of DoIP `channel`'s entity. |
| `blobly.__version__` | The package's version (`"2026.10.1"`); `"0+source"` in a source checkout. |
| `blobly.e2e` | The E2E Profile 1 and Profile 5 helpers: see Module `blobly.e2e`. |
| `blobly.someip` | SOME/IP send, call and listen: see Module `blobly.someip`. |
| `blobly.flash` | Flashing a blobly_emb bootloader: see Module `blobly.flash`. |
| `blobly.bridge` | The CAN bridge into WSL: see Module `blobly.bridge`. |
| `blobly.restbus` | A rest-bus project written from its databases: see Module `blobly.restbus`. |
| `blobly.open(address)` | A `Bus` on `address`, any interface a row could name, with or without a project loaded ([Interfaces](#interfaces-by-address-and-discovery)). |
| `blobly.interfaces()` | The interfaces present now, each an `Interface`, without a network wait. |
| `blobly.discover_cansub(window_ms=700)` | The CANsub channels an mDNS browse of `window_ms` (1 to 10000) finds, each an `Interface`; `Refused` when no browse was possible. |
| `blobly.vector` | Vector application-channel assignment: see Module `blobly.vector`. |
| `blobly.lin` | A LIN bus by its address: see Module `blobly.lin`. |

### Module `blobly.e2e`

| name | what |
|---|---|
| `blobly.e2e.p01_crc(data, data_id, crc_pos, counter_pos, mode="both")` | The Profile 1 CRC byte for `data` as it stands, an `int`. |
| `blobly.e2e.p01_protect(data, data_id, crc_pos, counter_pos, counter, mode="both")` | `data` with `counter` (0..14) written and the CRC stamped, as `bytes`; the input is not changed. |
| `blobly.e2e.p05_crc(data, data_id, offset=0)` | The Profile 5 CRC (0..0xFFFF) for `data` as it stands, its header at `offset`, an `int`. |
| `blobly.e2e.p05_protect(data, data_id, counter, offset=0)` | `data` with `counter` (0..255) at `offset + 2` and the CRC stamped at `offset`, low byte first, as `bytes`; the input is not changed. |

### Module `blobly.someip`

| name | what |
|---|---|
| `blobly.someip.call(to, request, *, port=None, timeout_ms=1000)` | One request from local `port` (30491) to `to`, an IPv4 `"host:port"`: the RESPONSE or ERROR mirroring it, a `SomeipMessage`. `Timeout` when none came. |
| `blobly.someip.send(to, msgs, *, port=None, window_ms=1000)` | One `SomeipMessage` or a list sent from local `port` (30491); what the port heard for `window_ms` after, a `SomeipHeard`. |
| `blobly.someip.listen(window_ms=1000, *, port=None, group=None, group_iface=None, channel=None)` | What `port` (30490) heard for `window_ms`, joining `group` on the interface `group_iface` names (the default one), or on SOME/IP `channel`'s endpoint: a `SomeipHeard`. |

### Module `blobly.flash`

| name | what |
|---|---|
| `blobly.flash.program(target, image, *, base=None, sw_version=None, auth=True, seed=None, seed_file=None, progress=None, quiet=False, tx=None, rx=None)` | Flashes `image` into a blobly_emb bootloader on `target`, a `Channel` (0x7B0 / 0x7B8) or a `UdsClient`: a `FlashReport`. |
| `blobly.flash.BootSim`, `blobly.flash.FlashReport`, `blobly.flash.BootReport` | The same classes as `blobly.BootSim`, `blobly.FlashReport` and `blobly.BootReport`. |

### `SomeipMessage`

`blobly.SomeipMessage(service, method, payload=b"", type=None, iface=None, client=None,
session=None, return_code=0, at_ms=None, source=None, protocol=None)`: a SOME/IP message, its header's fields and
its payload. A value: frozen, compared field by field.

| member | what |
|---|---|
| `m.service`, `m.method` | The service id, and the method or event id. |
| `m.payload` | The payload, `bytes`. |
| `m.type` | `"request"`, `"notification"`, `"response"`, `"error"`, or `"type nn"` for another code heard. `None` to send: a notification for an event id, a request otherwise. |
| `m.iface` | The interface version (`None` to send: 1). |
| `m.client`, `m.session` | The Request ID (`None` to send: 0x1234 and the run's next session for a request, 0 for a notification). |
| `m.return_code` | The return code (an ERROR's says why). |
| `m.at_ms` | Heard: ms into the window; a call's answer, ms after the send. `None` on one not heard. |
| `m.source` | Heard: the `"host:port"` it came from. |
| `m.protocol` | Heard: the protocol version (0x01 is the only one SOME/IP defines). |
| `m.event` | Whether `method` is an event id (bit 15 set). |

### `SomeipHeard`

What a window heard (`someip.send`, `someip.listen`), a named tuple: `messages, malformed = heard`.

| member | what |
|---|---|
| `heard.messages` | The `SomeipMessage`s in the order heard. |
| `heard.malformed` | How many datagrams were not SOME/IP to their end: counted, never hidden. |

### `FlashReport`

What a completed flash did (`flash.program`).

| member | what |
|---|---|
| `r.bytes`, `r.blocks` | Header and image as transferred, and the 0x36 requests. |
| `r.wrapped` | The image was a BLBT `.img`, sent as it is. |
| `r.auth` | `"authenticated"`, `"not required"` (a keyless boot refused the challenge) or `"skipped"` (`auth=False`). |
| `r.reset_acknowledged` | The 0x11 reset was answered; `False` when its answer was lost to the reset, which is normal. |

### `BootSim`, `BootReport`

`blobly.BootSim(channel, tx=None, rx=None)`: a simulated blobly_emb bootloader on a CAN row of the
started project (see [Flashing](#13-flashing)). `with BootSim(ch) as boot:` stops it at the end of
the block.

| member | what |
|---|---|
| `boot.channel` | The `Channel` it serves. |
| `boot.stop()` | Stops it, once; returns the `BootReport`. |
| `boot.report` | The `BootReport` once stopped, else `None`. |
| `BootReport.authenticated` | The last 0x29 proof verified against the dev tester key. |
| `BootReport.erases`, `BootReport.blocks`, `BootReport.checks`, `BootReport.resets` | How many erases, 0x36 blocks, check routines and resets it answered. |
| `BootReport.bytes` | What the last download was sent, header included. |
| `BootReport.verified` | The last check routine passed: the CRC the image header states. |
### Module `blobly.bridge`

| name | what |
|---|---|
| `blobly.bridge.distributions()` | The WSL distributions installed for this user, sorted; `[]` where there is no WSL, and on Linux. |
| `blobly.bridge.start(distro, wait=True)` | Starts the bridge in `distro` unless it is connected or starting. With `wait`, returns its `rows()` once it has dialled in, and raises `BloblyError` with its reason if it fails; without, returns `None` once launched. `Refused` where it cannot be launched: no such distribution, or not on Windows. |
| `blobly.bridge.state(distro)` | `(state, reason)`: `"idle"`, `"starting"`, `"connected"` or `"failed"`, and why it failed (`""` otherwise). |
| `blobly.bridge.rows(distro)` | A connected bridge's channels as interfaces (`"bridge:Ubuntu-24.04/vcan0"`); `[]` when it is not connected. |
| `blobly.bridge.stop(distro)` | Disconnects a connected bridge, which ends it, and returns once it has gone. `BloblyError` (code -3) when it is not connected, or while a project is started; `Timeout` when it was cut but had not gone within 2 s. |
| `blobly.bridge.program()` | The `canbridge` a start runs: beside the engine (the Windows wheel's), else beside the executable; `None` when there is none (a start then runs the distribution's own) and on Linux. |

### Module `blobly.restbus`

| name | what |
|---|---|
| `blobly.restbus.create(path, under_test, buses, *, interfaces=None, name=None, recording=None, recorded=None, diagnostics=True, overwrite=False)` | Writes the project of a rest bus to `path` ([rest_bus_details.md](rest_bus_details.md#or-have-the-project-written)) and returns what there is to say about it, a `list[str]`. `under_test` is the ECU that is real on the bench, or a list of them; `buses` maps each bus's name to its database (a `.dbc`, an `.arxml#Cluster`, or a list of them), or is a list of databases (or one), each a bus named after its file. A bus is an in-process one named after it unless `interfaces` attaches it by name (`{"cabin": "can0"}`); its bitrate and CAN-FD setting are the database's. With `recording` (an `.mf4` or a candump `.log` of the real network), each bus also learns what its databases do not state — a cycle, a signal's usual value — from the recorded bus whose ids they define, or the one `recorded` names for it (`{"cabin": "can1"}`), into a file of its own beside the project that its row names as `learned:`, the frames of its messages that came on no cycle into a track beside that file ([written from a recording](rest_bus_details.md#written-from-a-recording)); the returned lines say what each bus learned. A node the ECU under test sends UDS requests to gets a diagnostic server that answers them, with what the recording shows it answered ([requests the ECU under test sends](rest_bus_details.md#requests-the-ecu-under-test-sends)); `diagnostics=False` leaves those servers out. Reading a long recording takes a while: Ctrl-C ends it (`KeyboardInterrupt`), with nothing written (a recording read into memory whole, a candump log or a small MF4, once it is read; one that arrives as the files are being written finds them written). `Refused`, with nothing written: a database that does not load, an ECU under test no database names, two buses of one name or on one wire, an interface that is not a CAN one or carries a rate, a recording that cannot be read, a `recorded` naming no bus of the plan or of the recording, a `recorded` with no `recording`, and a file that exists (the project's, a learned one's or a track's) unless `overwrite`. `ValueError` for an `interfaces` name no bus has. |

### Module `blobly.vector`

| name | what |
|---|---|
| `blobly.vector.driver()` | `None` when the Vector XL driver can be used; otherwise why not. |
| `blobly.vector.assignments()` | Every physical channel the driver lists, each a `blobly.vector.VectorHardware`; `[]` where the driver cannot be used. |
| `blobly.vector.slot(app)` | Application channel `app` (1..64): `"taken"`, `"empty"`, `"absent"` or `"unreadable"`. `Refused` where the driver cannot be used. |
| `blobly.vector.assign(app, hw, *, create=False)` | Points `vector:<app>` at `hw`, with the Discover dialog's refusals; an `"absent"` channel only with `create=True` ([Vector channel assignment](#vector-channel-assignment)). |
| `blobly.vector.release(app)` | Clears `vector:<app>` so it points at no hardware, the channel kept registered: `True`, or `False` when it pointed at nothing already; `"unreadable"` and `"absent"` refused ([Vector channel assignment](#vector-channel-assignment)). |
| `blobly.vector.VectorHardware` | One physical channel (also `blobly.VectorHardware`): see `VectorHardware`. |

### Module `blobly.lin`

| name | what |
|---|---|
| `blobly.lin.open(address, role="monitor", *, ldf=None, baud=0)` | A `LinBus` of the script's own on `address` (`inproc:<name>`, `tty:<path>[@baud]`, `pty:<path>[@baud][,plain]`), as `role` (`"master"`, `"slave"`, `"monitor"`), read by `ldf`, at `baud` (0: the address's, else the LDF's, else 19200); `Refused` when it will not open ([LIN](#lin)). |

### `LinBus`, `LinBuses`

A LIN bus ([LIN](#lin)): `net.lin.BODY` (a `LinBuses` reads as `Channels` does: `net.lin["BODY"]`,
`net.lin[0]`, `keys()`, `in`, iteration), or `blobly.lin.open(...)`.

| member | what |
|---|---|
| `bus.name`, `bus.address`, `bus.role`, `bus.ldf`, `bus.baud` | Its name (an opened bus's is its address), address, role, LDF path (`None` none) and rate (0 for an opened bus left to the address or LDF). |
| `bus.recv(timeout_ms=1000)` | The next `LinFrame` (`None`: wait for ever), `None` when none came. |
| `bus.expect(frame, timeout_ms=1000)` | The first error-free frame of `frame` (an id 0..63 or the LDF's name), within one deadline; `Timeout` saying what came instead. |
| `bus.header(id)` | One header (master). |
| `bus.set(signal, value, *, raw=False)` | What a simulated node publishes for `signal`, from its next response: a number (physical where its encoding has a physical range, else raw), a string, or bytes. |
| `bus.schedule(name)`, `bus.stop_schedule()` | An LDF schedule table started or switched to at the slot boundary; stopped (`False` when the scheduler outlived its bound). |
| `bus.wakeup()`, `bus.sleep()` | A wakeup pulse; the go-to-sleep command (master). |
| `bus.status()` | A `LinStatus`. |
| `bus.diagnostics()` | A `BusDiagnostics`: the bus's own handle's counts, this bus's lost frames in `dropped`. |
| `bus.close()`, `with bus:` | Lets it go: an opened bus is stopped and a later call refuses; a project's is untapped, and its next use taps the run's bus again. |

### `LinFrame`, `LinStatus`, `LinIdStatus`

Frozen dataclasses ([LIN](#lin)).

| field | what |
|---|---|
| `LinFrame.id`, `.pid`, `.data`, `.checksum`, `.model` | The id 0..63, the protected identifier read, the response's bytes, the checksum byte and its model (`"classic"`, `"enhanced"`). |
| `LinFrame.errs`, `.event`, `.origin` | What went wrong (a frozenset of names; empty for an error-free frame), `"frame"`, `"wakeup"` or `"sleep"`, and `"TX-S"`, `"TX"` or `"RX"`. |
| `LinFrame.name`, `.signals`, `.raw`, `.t_ms` | The LDF's frame name, `{signal: value}` and `{signal: raw}` (empty for a frame with an error flag), when it was read; none of them part of its value. |
| `LinStatus.name`, `.address`, `.role`, `.state`, `.load`, `.dropped`, `.notes` | The bus, `"active"`, `"sleep"` or `"short"`, the percent of the last whole second, frames any reader lost, what it did not take as written. |
| `LinStatus.schedule`, `.schedule_running`, `.schedule_sent`, `.schedule_failed`, `.schedule_late` | The table running (`None` none) and the scheduler's counts. |
| `LinStatus.frames` | `{id: LinIdStatus}`, in id order. |
| `LinIdStatus.id`, `.name`, `.count`, `.errors`, `.cadence_ms` | One id: its LDF name, frames seen, those with an error flag, the time between its last two error-free frames (`None` before two). |

### `VectorHardware`

A frozen dataclass, one physical channel of `blobly.vector.assignments()`: `name`, `transceiver`,
`hw_type`, `hw_index`, `hw_channel` (the driver's identity of it), `serial`, `bitrate`, `app` (the
application channel on it, 0 none), `owner_known` (`False`: `app` 0 is no proof it is free), `can`
(only a CAN channel can be assigned), `fd_iso` (ISO CAN-FD, which this backend speaks),
`fd_bosch`, `on_bus`.

### `Bus`, `Interface`

`blobly.open(address)` returns a `Bus`; a `Channel` is one too. `with blobly.open("vcan0") as bus:`
closes it at the end of the block.

| member | what |
|---|---|
| `bus.name`, `bus.iface` | The address it was opened with. |
| `bus.send`, `bus.recv`, `bus.look`, `bus.expect`, `bus.latest`, `bus.health`, `bus.load`, `bus.diagnostics`, `bus.error_counters` | As `Channel`'s; `expect` and `latest` take an int id and `ext` (a `Message` is a row's). |
| `bus.close()` | Lets the handle go; a wait in progress on another thread ends within 20 ms. Twice is nothing. |

An `Interface` (`blobly.interfaces()`, `blobly.discover_cansub()`) is a frozen dataclass:
`address`, `kind`, `description`, `fd` (`True`, `False` or `None`), `bitrate` (0 unknown),
`virtual`, `state` (a Vector application channel's `"assigned"` or `"hardware not present"`).

### `Replay`, `ReplayStatus`

`net.replay(...)`: a recording playing onto channels of the started project (see
[Replay and recording](#14-replay-and-recording)). `with net.replay(ch) as r:` stops it at the end
of the block.

| member | what |
|---|---|
| `r.channels` | The `Channel`s it plays onto. |
| `r.notes` | What the plan kept and withheld, a line per channel. |
| `r.pause()`, `r.resume()` | Holds it; plays on (a finished replay from the start). |
| `r.seek(position_s)` | Moves to that many seconds into the recording, clamped to it. |
| `r.set_speed(speed)`, `r.set_loop(on)` | The rate, the position kept; whether the end starts it again. |
| `r.status()` | A `ReplayStatus`, as of its last tick (at most 20 ms ago). |
| `r.wait_done(timeout_ms=10000)` | `True` once a non-looping replay ran out or it was stopped; `False` when the time ran out. |
| `r.stop()` | Stops it; returns its last `ReplayStatus`. Its controls are refused after, and `status()` still says what it did. |
| `ReplayStatus.state` | `"playing"`, `"paused"` or `"finished"` (a non-looping replay ran out). |
| `ReplayStatus.position_s`, `ReplayStatus.duration_s`, `ReplayStatus.speed`, `ReplayStatus.loop` | Where it is in the recording, how long that is, its rate and loop. |
| `ReplayStatus.passes` | Complete passes, the last of a non-looping replay included. |
| `ReplayStatus.sent`, `ReplayStatus.failed`, `ReplayStatus.error` | Frames the drivers took and refused since it last started, and the first refusal (`""` without one). |
| `ReplayStatus.ended` | Stopped: its buses are let go. |

### `Recording`, `RecordCounts`

`net.record(path, channels)`: channels recorded to a candump `.log` (see
[Replay and recording](#14-replay-and-recording)). `with net.record(path, ch) as rec:` stops it at
the end of the block.

| member | what |
|---|---|
| `rec.path`, `rec.channels` | The file's absolute path, and the `Channel`s it records. |
| `rec.counts()` | A `RecordCounts` of what it holds so far. |
| `rec.stop()` | Ends it, once: its readers write what is queued, the sends in flight settle (2 s at most), the file is closed. Returns its `RecordCounts`; `Refused` when a write or a receive failed on the way, or that did not finish in time (the file keeps what was written). |
| `RecordCounts.frames`, `RecordCounts.ours`, `RecordCounts.theirs` | Lines written, and of them the frames this process sent (`T`) and the rest (`R`). |
| `RecordCounts.missed` | Frames this process sent that never came back to the recorder: not written. |
| `RecordCounts.dropped` | Frames the recorder's own handles lost before it read them: it fell behind. |

### `Project`

`blobly.Project(path, interfaces=None, strict=False)`: a `.blobnet` project. `path` is a `str`,
`bytes` or path-like; a NUL in it raises `ValueError`. `interfaces` maps row names to the interfaces
they are attached to instead of the file's ([Projects](#3-projects)); a name with `=`, or a NUL or
line break in either, raises `ValueError`, and the engine refuses the rest at `load()`. `strict`
makes what the load does not use a refusal (`net.notes`). It is also an `EventLoop`.

| member | what |
|---|---|
| `net.load()` | Reads the project into the engine, which holds one load at a time, and makes its listen-only rows and CAN-FD framing the ones every send is checked against. Returns `net`. `BloblyError` with code -3 while a stopped run is still releasing (`blobly.wait_released`). A reload keeps each channel still at its position under its name, and names the rows whose handlers it dropped in a `RuntimeWarning`. |
| `net.start()` | Brings the enabled rows up (simulated ECUs, UDS servers, generators, DoIP entities, LIN buses). Reloads first if the engine holds another load. Returns `net`. |
| `net.wait_ready(timeout_ms=5000)` | Waits until none of the run's loops that open a bus is still opening (each row's simulated nodes, each UDS node, the default UDS server, each cyclic generator — up once the bus took its first frame; a generator that opens at its first fire is not waited for). Raises `BloblyError` (code -1) naming every loop that failed, a line apiece (`2 of 6 not up:` then `  CAN2: simulated nodes: cannot open ...`); `Timeout` naming those still opening when `timeout_ms` passed (`None` waits for ever); code -3 when not started. Ctrl-C ends the wait within 100 ms. |
| `net.stop()` | Ends the run. `True` when the process is free for the next start; `False` when a loop outlived the stop's bound (`blobly.wait_released`). Stopping a project that is not started answers whether the process is free. |
| `with net:` | `start()` on entry, `stop()` on exit; warns (`RuntimeWarning`) when the stop returned `False`. |
| `net.channels` | The enabled rows, a `Channels`. `BloblyError` before `load()`. |
| `net.path` | The project file's absolute path (bytes when given bytes). |
| `net.interfaces` | The interface overrides by row name, a `dict` (empty for none); every load applies them. |
| `net.strict` | Whether a load refuses what this build does not read: `Refused`, listing every line, for a key of the file no section lists (noted, not refused, in a file of a newer schema) and for a DBC record the reader does not take. |
| `net.notes` | What the last load said about the file, a `list` of lines (empty before the first): its unknown keys, references that resolve only from the working directory, and per DBC the records not read, counted by kind. |
| `net.started` | Whether this project is running. |
| `net.on_message(ch, id, fn, *, ext=None)`, `net.on_health(ch, fn)`, `net.on_timer(period_ms, fn)`, `net.run(duration_ms=1000)`, `net.wait(duration_ms)` | The event loop: see `EventLoop`. |
| `net.fault(channel, node, message, kind, ms=None, signal=None, *, group=None)` | Arms a fault on a simulated node's message while the project is started: `kind` a `FaultKind` or its string, for `ms` milliseconds or until cleared; `group` the E2E window `bad_crc` or `freeze_counter` acts on (every window when `None`). `FaultRefused` where it could not take effect. |
| `net.clear_fault(channel, node, message)` | Lifts that message's fault. |
| `net.clear_faults()` | Lifts every fault. |
| `net.set_signal(channel, node, message, signal, value)` | Holds one signal of a simulated node's message at a physical value from its next frame, until changed or cleared, while the project is started. `SignalRefused` where it could not reach the wire. |
| `net.clear_signal(channel, node, message, signal=None)` | Lets go of that signal's value (`None`: every signal of the message). |
| `net.clear_signals()` | Lets go of every value set; `clear_faults()` leaves them. |
| `net.generators` | The run's generators, a `Generators` ([Generators](#generators)). `BloblyError` (code -3) when not started. |
| `net.nodes` | The nodes of the run's system model, a `Nodes` ([Nodes and their DIDs](#nodes-and-their-dids)), and those its rows describe by ODX; empty without either. `BloblyError` (code -3) when not started. |
| `net.system` | The system.toml the run read, or `None` when none describes the project. `BloblyError` (code -3) when not started. |
| `net.lin` | The run's LIN buses, a `LinBuses` of `LinBus` ([LIN](#lin)); empty for a project with none. `BloblyError` (code -3) when not started. |
| `net.replay(channels, source=None, *, speed=None, loop=None, paused=False, exclude=None, bus=None)` | Plays a recording onto channels of the started project: a `Replay`. |
| `net.record(path, channels)` | Records channels of the started project to a candump `.log`: a `Recording`. |

### `EventLoop`

The event loop's rules without the engine, which `Project` runs over the project's channels. It
reaches time, frames and health only through hooks a subclass supplies, so a test can drive the
rules with fakes (`python/tests/test_events.py` does).

| member | what |
|---|---|
| `on_message(channel, id, fn, *, ext=None)` | `fn(frame)` for each frame on `channel` (a `Channel` or its name) received during `run()` whose id is `id`: an int (of the kind `ext` names: `None` either, `False` 11-bit, `True` 29-bit), a `Message` (its id and kind), or `None` (every frame). |
| `on_health(channel, fn)` | `fn(state)` during `run()` when the controller's ladder moves, and at its first sample. Sampled every 100 ms; never `""`. |
| `on_timer(period_ms, fn)` | `fn()` every `period_ms` (at least 1) during `run()`, on its own grid. |
| `run(duration_ms=1000)` | The loop, for a finite number of milliseconds, zero or more. |
| `wait(duration_ms)` | `run()` reading every open channel besides the handlers' ones: time passes while each channel's newest frames stay current ([The value now](#the-value-now)). |

### `Channels`, `Messages`, `Signals`

The collections of `net.channels`, `ch.messages` and `msg.signals`. All three read the same way.

| member | what |
|---|---|
| `c.Name` | The item of that name. `AttributeError` listing the names when there is none; `BloblyError` when two items share it. |
| `c["Name"]`, `c[i]` | By name (`KeyError` when there is none), or by position (`IndexError` past the end). |
| `for x in c`, `len(c)` | In project or database order. |
| `c.keys()` | The names, in order, each once. |
| `"Name" in c`, `x in c` | Whether an item has that name, or is that item. |
| `dir(c)` | The names that are identifiers, unique and not a member of the collection (`keys`): what a REPL completes. |

### `Channel`

One enabled row of the project (`net.channels.CAN1`), a `Bus` whose handle opens at its first use
after `start()`.

| member | what |
|---|---|
| `ch.name` | The row's name. |
| `ch.kind` | `"can"`, `"doip"`, `"someip"` or `"lin"`. Only a CAN row carries frames (a LIN row's are `net.lin`'s). |
| `ch.iface` | The interface the row opens: as the project composes it, and while started, as the run has it. |
| `ch.send(id, data=b"", ext=False, fd=False, brs=False, *, format=None)` | Puts a frame on the wire. `fd`/`brs` left `False` take the declared format: a project channel's own (a `canfd` row's, also on a wire a `can` row shares), else the wire's. `format` (`"classic"`, `"fd"`, `"fd_brs"`) states it instead, whatever the wire declares: a classic frame of more than 8 bytes, or a flag the statement contradicts, is `Refused`. |
| `ch.send_cyclic(id, data=b"", period_ms=100, *, ext=False, fd=False, brs=False, format=None)` | Sends the frame every `period_ms` in the background, the first at once: a `CyclicSender` ([Sending in the background](#sending-in-the-background)). |
| `ch.recv(timeout_ms=1000)` | The next frame another node sent, or `None` after `timeout_ms` (rounded down to whole ms; `0` only looks; `None` waits for ever). Ctrl-C ends the wait within 100 ms. |
| `ch.look()` | `(frame or None, spent)`: one look at what is queued, without waiting. |
| `ch.latest(id, *, ext=None)` | The newest frame on the wire with this id and kind (an int and `ext`, or a `Message`) since the handle opened, or `None` before the first: kept by the engine's reader, so current at the call while nothing reads the channel, and reading nothing off it. What the channel sends is not kept. Forgotten when the handle closes. `Timeout` when the engine's reader had not caught up within a second. |
| `ch.value(message, signal)` | `signal`'s decoded value in `ch.latest(message)`, or `None` before the first frame or where it does not carry the signal ([The value now](#the-value-now)); `Timeout` as `latest`. |
| `ch.expect(id, timeout_ms=1000, *, ext=None, e2e=False)` | The first frame another node sends with this id and kind (an int and `ext`, or a `Message`), within one deadline; `Timeout` otherwise. With `e2e=True` it must pass its E2E check, else `E2eError`. Frames read meanwhile are consumed. |
| `ch.expect_signal(message, signal, want, timeout_ms=1000, *, e2e=False)` | `(frame, value)`: the first frame of `message` whose `signal` matches `want` (a predicate, or a value compared with `==`), within one deadline; `Timeout` otherwise. With `e2e=True` every frame of `message` read must pass its E2E check, else `E2eError`. Frames read meanwhile are consumed. |
| `ch.health()` | The controller's ladder now: `"ok"`, `"error warning"`, `"ERROR-PASSIVE"`, `"BUS-OFF"`, or `""`. |
| `ch.load()` | A `BusLoad`: the load of the decoded frames this channel's handle sent and read since it opened ([Bus metrics](#bus-metrics)). |
| `ch.diagnostics()` | A `BusDiagnostics`: the backend's dropped, controller-error and undecodable counts since the handle opened (on PCAN, CANsub and the CAN bridge, the shared wire's). |
| `ch.error_counters()` | An `ErrorCounters`: the controller's transmit and receive error counters as it last reported them; `None` where the backend cannot say ([Health](#8-health)). |
| `ch.messages` | The row's database messages, a `Messages`, while the project is started. |
| `ch.decode(frame)` | `{signal: physical value}` (a byte signal's `bytes`), or `None` for a frame of no message or a remote frame. |
| `ch.uds(tx=None, rx=None, *, ext=None, timeout_ms=None, p2_star_ms=None, margin_ms=None, pending_budget_ms=None, keep_alive_ms=None, padding=0, block_size=0, stmin_ms=0, tx_dl=8, format=None)` | A `UdsClient` on this row: on a CAN row requests on `tx`, answers on `rx` (default 0x7E0 / 0x7E8), 29-bit when `ext` is `True` or either id is past 0x7FF (`ext=False` refuses such an id); on a DoIP row over its connection, `tx`, `rx` and `ext` refused. The keywords state its waits ([Timing](#10-uds-diagnostics)); `keep_alive_ms` starts its keep-alive; `padding`, `block_size`, `stmin_ms`, `tx_dl` and `format` are its ISO-TP channel's on a CAN row ([Raw ISO-TP](#raw-iso-tp)), refused on a DoIP row. |
| `ch.j1939(*, address=None)` | The row's `J1939Listener`: multi-packet messages rejoined and decoded by PGN, transfer faults, the address directory ([J1939](#j1939)); with `address`, answering RTS/CTS connections aimed at it. |
| `ch.nm(lo=None, hi=None, *, ext=False, timeout_ms=300)` | The row's `NmListener`: who reports in on its NM cluster and who keeps it awake, by its wire's configuration or the range given ([Network management](#network-management)). |
| `ch.isotp(tx, rx, *, padding=0, block_size=0, stmin_ms=0, tx_dl=8, format=None)` | An `IsoTp` on this CAN row: whole messages on `tx` and `rx`, with no UDS on top, its frames padded with `padding` (None: unpadded), the Flow Control it answers with `block_size` / `stmin_ms`, its frames up to `tx_dl` bytes long (above 8 CAN-FD) and in `format` (None: the row's) ([Raw ISO-TP](#raw-iso-tp)). |
| `ch.uds_functional(functional_id, clients, request, window_ms=1000)` | `request` once on the functional id, each of `clients` (one or more `UdsClient`s of this channel) answering on its own id: a `FunctionalReply` each, in their order. On a DoIP row the functional logical address (`None`: 0xE400) and the row's one client. `window_ms` bounds each first answer. |
| `ch.discover(timeout_ms=1200)` | A DoIP row's entity asked who it is: a `DoipAnnouncement`; `Timeout` when none came. |
| `ch.close()` | Lets the bus handle go, and the connections of its UDS clients; the next use opens another. |

### `J1939Listener`

`ch.j1939()`: the channel's J1939 reading ([J1939](#j1939)).

| member | what |
|---|---|
| `listener.channel` | The channel it reads. |
| `listener.expect_pgn(pgn, timeout_ms=1000, *, sa=None)` | The first completed `J1939Message` of `pgn` (from `sa`), within one deadline; `Timeout` otherwise. Messages of other groups ahead of it are consumed, those after it stay queued. |
| `listener.messages(timeout_ms=0)` | Every completed message waiting; none waiting, the channel read until one completes or the time is up. |
| `listener.faults()` | The `J1939Fault`s since the last call. Reads nothing. |
| `listener.addresses(window_ms=0)` | The directory by address, a `J1939Address` each, after reading the channel for `window_ms`. |
| `listener.dropped` | Messages and faults dropped untaken, the queues (1024 each) being full. |
| `listener.answer(address)` | Answers RTS/CTS connections aimed at `address` (0x00..0xFD) as the channel is read; `None` answers none. |
| `listener.answering` | The address it answers for, `None` for none. |

### `NmListener`

`ch.nm()`: the channel's NM reading ([Network management](#network-management)).

| member | what |
|---|---|
| `nm.channel` | The channel it reads. |
| `nm.explicit` | The `(lo, hi, ext, timeout_ms)` the script stated, `None` for the wire's own configuration. |
| `nm.reading(window_ms=0)` | The `NmReading` as of the handle's latest read, after reading the channel for `window_ms`. |
| `nm.state`, `nm.kept_awake_by`, `nm.woken_by`, `nm.nodes`, `nm.missing`, `nm.unknown` | That reading's fields, read nothing. |
| `nm.expect_state(state, timeout_ms=1000, *, kept_awake_by=None)` | The first reading in `state` (kept awake by exactly those nodes), within one deadline; `Timeout` otherwise. |
| `nm.expect_asleep(timeout_ms=1000)` | `expect_state("asleep", timeout_ms)`. |
| `nm.expect(predicate, timeout_ms=1000, *, what="the NM condition")` | The first reading `predicate` holds for, within one deadline; `Timeout` naming `what` otherwise. |
| `nm.release()`, `nm.request()` | The row's simulated nodes that announce NM stop announcing, or announce again at once; how many. `Refused` where none announces. |

### `NmReading`, `NmNode`, `NmBits`

Frozen dataclasses ([Network management](#network-management)).

| field | what |
|---|---|
| `NmReading.state`, `.kept_awake_by`, `.repeat_requested_by` | `"awake"`, `"releasing"` or `"asleep"`; the nodes asking for the network (declared order, then first heard); the live nodes asking for a repeat. |
| `NmReading.woken_by`, `.woken_active`, `.woken_ms` | The node whose frame ended the last silence (`None` before any), whether it said active wake-up, when. |
| `NmReading.nodes`, `.missing`, `.unknown`, `.node(name)` | The reporters as first heard then the declared nodes never heard; the names of those missing and of the reporters nothing declares; one node by name. |
| `NmReading.heard`, `.last_heard_ms`, `.frames`, `.malformed`, `.last_error`, `.dropped` | Whether an NM frame was read, the last one, the counts, why the last malformed frame did not parse, frames from reporters past the 256 kept. |
| `NmReading.timeout_ms`, `.timeout_default`, `.source`, `.origin`, `.cluster`, `.t_ms` | The configuration: its timeout (and whether it is a default), where it came from, what it was read from, its frames in words; the moment the reading is of. |
| `NmNode.name`, `.nid`, `.can_id`, `.ext`, `.missing`, `.unknown`, `.live`, `.keeps_awake` | Who it is and what it is now. |
| `NmNode.count`, `.last_heard_ms`, `.cadence_ms`, `.last_interval_ms`, `.bits`, `.pn` | Its frames, when last heard, its mean and latest interval, its latest control bits and PN request. |
| `NmBits.raw`, `.repeat_request`, `.ready_to_sleep`, `.active_wakeup`, `.pn_info`, `.wants_network` | The control bit vector, and its bits by name. |

### `J1939Message`, `J1939Fault`, `J1939Address`, `J1939Name`

Frozen dataclasses ([J1939](#j1939)).

| field | what |
|---|---|
| `J1939Message.pgn`, `.sa`, `.da`, `.priority`, `.bam` | The group, its sender, its destination (0xFF for a BAM), the announcement's priority, BAM or RTS/CTS. |
| `J1939Message.data`, `.packets` | The message, exactly its announced size, and how many data frames carried it. |
| `J1939Message.message`, `.signals`, `.note` | The `Message` it decodes as and `{signal: value}`; `None`, `{}` and why (`note`) where it does not. |
| `J1939Message.t_ms`, `.t_start_ms` | When its last packet and its announcement were read, on `blobly.now_ms()`'s clock. |
| `J1939Fault.kind`, `.sa`, `.da`, `.pgn`, `.detail`, `.text` | What went wrong (`"sequence"`, `"aborted"`, `"timeout"`, `"malformed"`, `"orphan"`, `"restarted"`, `"overflow"`, `"padding"`, `"off_spec"`, `"truncated"`), with whom, the group (`None` where none was announced), the detail and the whole line the GUI's Log writes. |
| `J1939Address.sa`, `.name`, `.t_ms` | A held source address, the `J1939Name` holding it, when that claim was read. |
| `J1939Name.raw`, `.identity`, `.manufacturer`, `.ecu_instance`, `.function_instance`, `.function`, `.function_name`, `.vehicle_system`, `.vehicle_system_instance`, `.industry_group`, `.arbitrary_address_capable` | The NAME as claimed and its J1939-81 fields; `function_name` for the 32 global functions, else `None`. |

### `BusLoad`, `BusDiagnostics`

What `ch.load()` and `ch.diagnostics()` return: named tuples ([Bus metrics](#bus-metrics)).

| field | what |
|---|---|
| `BusLoad.percent` | The load over the last whole second, in percent; `None` until one has passed. |
| `BusLoad.average` | The load since the handle opened; `None` until one second has passed. |
| `BusLoad.frames` | The frames counted since open, both directions. |
| `BusLoad.bits` | Their nominal bit-times, worst-case stuffing. |
| `BusLoad.nominal` | The arbitration rate they are priced at, bit/s. |
| `BusDiagnostics.dropped` | Frames lost before delivery: a full queue, a driver overrun, a shared ring overwritten. |
| `BusDiagnostics.bus_errors` | Controller error records the device reported. |
| `BusDiagnostics.decode_errors` | Records the backend could not decode. |

### `ErrorCounters`

What `ch.error_counters()` returns where the backend can say: a named tuple ([Health](#8-health)).

| field | what |
|---|---|
| `ErrorCounters.tx` | The transmit error counter (TEC) as the controller last reported it. |
| `ErrorCounters.rx` | The receive error counter (REC) as the controller last reported it. |

### `Frame`

`blobly.Frame(id, data=b"", ext=False, fd=False, brs=False, rtr=False, esi=False, length=None, t_ms=None, e2e=None, e2e_groups=None)`:
a CAN frame, as `recv` returns it and as `encode` builds it.

| member | what |
|---|---|
| `f.id` | The identifier. |
| `f.data` | The payload, `bytes`. |
| `f.length` | The payload's length; for a remote frame, the length it asks for. |
| `f.ext` | A 29-bit identifier. |
| `f.fd`, `f.brs` | CAN-FD, and its bit-rate switch. |
| `f.rtr` | A remote frame (no payload). |
| `f.esi` | CAN-FD's error-state indicator. |
| `f.t_ms` | When a received frame arrived, in ms on the `blobly.now_ms()` clock: its receive stamp where the backend has one, else when `recv` read it; `None` on a frame not received. Not part of the value. |
| `f.e2e` | A received frame's E2E verdict, an `E2eStatus`, where its message has E2E on its channel — the worst of its windows' where it is protected in several; `None` otherwise, and on a frame not received. Not part of the value. |
| `f.e2e_groups` | Each window's verdict, `{name: E2eStatus}` — the signal group's name, else the message's — where `f.e2e` is not `None`; `None` otherwise. Not part of the value. |
| `f == g`, `hash(f)` | Every field but `t_ms`, `e2e` and `e2e_groups` equal; equal frames hash alike, so a frame can be a set member or a dict key. A frame is a value: setting a field raises `AttributeError`. |

### `Message`

A message of a row's databases (`ch.messages.Powertrain`).

| member | what |
|---|---|
| `msg.name` | Its name in the database. |
| `msg.id`, `msg.ext` | Its identifier, and whether it is 29-bit. |
| `msg.dlc` | The payload length `encode` gives it. |
| `msg.j1939` | Whether the database declares it J1939. |
| `msg.format` | The frame format its database states (`VFrameFormat`, `CANFD_BRS`; an ARXML frame's behaviour): `"classic"`, `"fd"`, `"fd_brs"`, or `None` where it states none. `send` and `send_cyclic` send it in that format unless they state another. |
| `msg.cycle_ms` | Its `GenMsgCycleTime` (else the file's default), 0 when none. |
| `msg.send_type` | Its `GenMsgSendType`: `"cyclic"`, `"event"`, `"mixed"`, `"none"`, `"other"`, or `None` where unstated. |
| `msg.cycle_fast_ms`, `msg.repetitions`, `msg.delay_ms`, `msg.start_delay_ms` | `GenMsgCycleTimeFast`, `GenMsgNrOfRepetition`, `GenMsgDelayTime`, `GenMsgStartDelayTime`; 0 when none. |
| `msg.channel` | The `Channel` it belongs to. |
| `msg.signals` | Its signals, a `Signals`. |
| `msg.encode(**signals)` | The `Frame` with these signals at these physical values (a byte signal's `bytes`), every other at raw 0; its E2E not stamped. |
| `msg.send(*, format=None, timeout_ms=None, **signals)` | Encodes, stamps the E2E its DBC declares (the run's next counter, then the CRC) and sends on its channel; returns the `Frame` sent. `format` as `ch.send`'s; `None` sends it in `msg.format`, else the channel's. A long J1939 message goes as a BAM, or to one node as an RTS/CTS connection whose answers are each waited for `timeout_ms` (T3, 1250 ms, by default; `Timeout` when one does not come). |
| `msg.send_cyclic(period_ms, /, *, e2e=True, format=None, **signals)` | Sends it every `period_ms` in the background, encoded from `signals`, its declared E2E stamped on every frame unless `e2e=False`, in `format` as `send` takes it: a `CyclicSender`. |

### `CyclicSender`, `CyclicStatus`

A background sender (`ch.send_cyclic`, `msg.send_cyclic`). See
[Sending in the background](#sending-in-the-background).

| member | what |
|---|---|
| `sender.channel` | The `Channel` it sends on. |
| `sender.message` | The `Message` it sends, `None` for a raw frame. |
| `sender.update(data)`, `sender.update(**signals)` | A raw sender's payload, or a message sender's signals (the rest keep theirs), from its next frame. `Refused` once it is stopped. |
| `sender.period_ms` | Its period; set it to change the period from the next frame. |
| `sender.status()` | A `CyclicStatus`: `sent`, `failed`, `error` (the last refusal's words, `""` when none), `period_ms`, `running`. After a stop, what it had done when it ended. |
| `sender.stop()`, `with sender:` | Stops it: `True` once its loop is out, `False` while it is still inside a send past the bound (it sends nothing more; `stop()` again asks again). A stopped sender stops again quietly. |

### `Signal`

A signal of a message (`msg.signals.EngineSpeed`). physical = raw × `factor` + `offset`.

| member | what |
|---|---|
| `sig.name` | Its name. |
| `sig.start_bit`, `sig.length` | Where it sits, as the DBC numbers it, and its width in bits. |
| `sig.byte_order` | `"little"` (Intel) or `"big"` (Motorola). |
| `sig.kind` | `"number"` (1 .. 64 bits), `"bytes"` (wider, from a byte boundary and whole bytes long: `bytes` in `decode` and `encode`, in payload order) or `"none"` (wider and not whole bytes: left out of `decode`, refused by `encode`). |
| `sig.signed` | Whether the raw value is two's complement. |
| `sig.factor`, `sig.offset` | The scaling. |
| `sig.minimum`, `sig.maximum` | The DBC's range; both 0 where it states none. Not applied by `encode`. |
| `sig.unit` | Its unit, `""` when none. |
| `sig.multiplexor` | Whether it is the message's multiplexor. |
| `sig.multiplexed`, `sig.mux_value` | Whether it is present only for one multiplexor value, and which. |
| `sig.labels` | The value table as `{physical value: text}`. |
| `sig.raw_labels` | The value table as `{raw key: text}`, every entry. |
| `sig.start_raw`, `sig.start` | Its `GenSigStartValue` as raw bits and physical; `None` where the database states none. |
| `sig.send_type` | Its `GenSigSendType`: `"cyclic"`, `"on_write"`, `"on_change"`, `"if_active"`, `"none"`, `"other"`, or `None` where unstated. |
| `sig.send_repeats` | Whether the send a change of it starts is repeated (a `…WithRepetition` choice). |
| `sig.sends_message` | Whether a change of it sends its message in the simulation: it says on write or on change, or no signal of an event or mixed message does (then every signal of it, whatever its own `send_type`). |

### `UdsClient`, `NodeClient`

A UDS client on a CAN or DoIP row (`ch.uds()`). See [UDS diagnostics](#10-uds-diagnostics) and
[DoIP](#11-doip). A `NodeClient` (`node.uds()`) is a `UdsClient` on a node of the system model,
with the three rows at the end ([Nodes and their DIDs](#nodes-and-their-dids)).

| member | what |
|---|---|
| `diag.channel` | The `Channel` it is on. |
| `diag.tx`, `diag.rx`, `diag.ext` | The CAN ids it opened on, and whether they are 29-bit (`None` on DoIP). |
| `diag.tester`, `diag.ecu` | A DoIP row's logical addresses, the tester's and the ECU's (`None` on CAN). |
| `diag.session(session=0x01)` | 0x10 DiagnosticSessionControl. Returns the answer after its SID: the session, then its timing record, whose P2 and P2* the client adopts. |
| `diag.tester_present()` | 0x3E 00 TesterPresent. |
| `diag.read_did(did)` | 0x22 ReadDataByIdentifier: the DID's value. |
| `diag.write_did(did, data)` | 0x2E WriteDataByIdentifier. |
| `diag.security_access(level, key_fn=None)` | 0x27: the seed for `level`, the key from `key_fn(seed)` (the reference key without one) at `level + 1`. Returns the seed; an all-zero seed (unlocked already) sends no key. |
| `diag.authenticate(level, key=None)` | 0x29 Authentication (ACR, Ed25519) for `level` 1..8: the level's application message (a context, the level, the challenge — never the bare challenge) signed with the tester seed `key` (`None`/`"reference"` the dev key, 32 bytes as any byte sequence, 64 hex, or a seed file's path — `os.PathLike` included; an empty key or one holding a NUL raises `ValueError`). |
| `diag.reset(kind=0x01)` | 0x11 ECUReset (1 hard, 2 key-off-on, 3 soft). Returns the answer after its SID. |
| `diag.comm_control(control, comm_type=0x01)` | 0x28 CommunicationControl: `control` 0..3 for messages of `comm_type`. |
| `diag.dtc_setting(on)` | 0x85 ControlDTCSetting: `True` on, `False` off (anything else is a `TypeError`). |
| `diag.clear_dtcs(group=0xFFFFFF)` | 0x14 ClearDiagnosticInformation: one DTC or a 24-bit group (the default is all). |
| `diag.routine(rid, option=b"", control=0x01)` | 0x31 RoutineControl: `control` 1 start, 2 stop, 3 results on routine `rid` with its option record. Returns the answer after the echoed control and identifier: the routine's info and status record. |
| `diag.io_control(did, parameter, state=b"", mask=b"")` | 0x2F InputOutputControlByIdentifier: `parameter` 0 return control to the ECU, 1 reset to default, 2 freeze current state, 3 short-term adjustment, then the control state and enable mask. Returns the answer after the echoed DID and parameter (`UndecodableAnswer` when the parameter is not echoed). |
| `diag.read_memory(address, size, *, address_bytes=4, size_bytes=2)` | 0x23 ReadMemoryByAddress: `size` bytes at `address`, the two as wide as `address_bytes` and `size_bytes` say (1..8 each). Returns exactly the bytes read (`UndecodableAnswer` for any other count). |
| `diag.write_memory(address, data, *, address_bytes=4, size_bytes=2)` | 0x3D WriteMemoryByAddress: `data` at `address`, widths as `read_memory`'s. |
| `diag.dtcs(mask=0xFF)` | 0x19 02: the DTCs with any of `mask`'s status bits, each a `Dtc`. |
| `diag.supported_dtcs()` | 0x19 0A: every DTC the ECU supports, each with its whole status. |
| `diag.dtc_count(mask=0xFF)` | 0x19 01: how many DTCs have any of `mask`'s status bits. |
| `diag.snapshot_ids()` | 0x19 03: each DTC holding a snapshot, a `SnapshotId`. |
| `diag.snapshot(dtc, record=0xFF)` | 0x19 04: a `Snapshot` of DTC `dtc` (its code, or its name). |
| `diag.extended(dtc, record=0xFF)` | 0x19 06: the `Extended` data of DTC `dtc`. |
| `diag.did_size(did, size)` | States a snapshot DID's size, for one the client cannot read to learn it. |
| `diag.ext_record_size(record, size)` | States an extended data record's size (blobly_emb's 0x01..0x03 are known). |
| `diag.raw(request)` | Sends `request`; returns the positive answer, its SID included. |
| `diag.raw_suppressed(request)` | Sends `request` with suppress-positive-response set on its sub-function: silence is success, a refusal raises. Returns whether a positive answer came anyway. |
| `diag.last` | The last exchange, an `Exchange`, or `None` before the first, after a stop let the connection go, and after a functional request (its `FunctionalReply` is the answer). |
| `diag.timeout_ms`, `diag.p2_star_ms`, `diag.margin_ms`, `diag.pending_budget_ms` | Its waits in ms, as they stand (1000, 5000, 1000, 120000 until set or a 0x10 answer adopts): the first answer, the ECU's P2* after each 0x78 plus the margin, one request from its send. Settable, from the next request on, and held on every connection the client opens ([UDS diagnostics](#10-uds-diagnostics)). |
| `diag.retarget(address=None)` | DoIP: requests go to logical address `address`, a node behind the gateway the entity is, on the same connection; `None` goes back to the row's `ecu_address`. Another target starts again from the waits and sizes the script set. Refused on a CAN row, and inside a `security_access` key function ([DoIP](#11-doip)). |
| `diag.keep_alive(period_ms=2000)` | Keeps a non-default session alive: 3E 80 every `period_ms` (250 .. 60000) between the client's calls; `None` stops it ([UDS diagnostics](#10-uds-diagnostics)). |
| `diag.keep_alive_status` | A `KeepAliveStatus`: `period_ms` (0: none), `sent`, `failures` on the current connection, `running`. |
| `diag.close()`, `with diag:` | Lets the connection go for good; a later call refuses. |
| `diag.node` | `NodeClient` only: the `Node` it is on. |
| `diag.read(did)` | `NodeClient` only: 0x22 of `did` (its name or its identifier), decoded by the node's layout — one part's `int`, `bool`, `str` or `bytes`, or `{label: value}` where `by_label`. |
| `diag.write(did, value)`, `diag.write(did, **parts)` | `NodeClient` only: 0x2E of `did`, encoded by the node's layout. `Refused` (nothing sent) for a value the layout does not hold or a DID with no write gate; `WriteGated` when the connection lacks the gate's session or level. |
| `diag.run_routine(routine, value)`, `diag.run_routine(routine, **parts)` | `NodeClient` only: 0x31 of the routine control `routine` (its name), its option encoded by the node's layout and gated as `write` is; returns its answer decoded — `None` for a record of no parts, one part's value, or `{label: value}`. |

### `IsoTp`

A raw ISO-TP channel on a CAN row (`ch.isotp(tx, rx)`). See [Raw ISO-TP](#raw-iso-tp).

| member | what |
|---|---|
| `tp.channel` | The `Channel` it is on. |
| `tp.tx`, `tp.rx`, `tp.ext` | The CAN ids it sends and receives on, and whether they are 29-bit. |
| `tp.send(data)` | Sends one whole message (1 to 65535 bytes); returns once it is on the wire. `Timeout` when the receiver sent no Flow Control. |
| `tp.recv(timeout_ms=1000)` | The next whole message on `rx`, or `None` when none came within `timeout_ms` (`0` only looks). Ctrl-C ends the wait within 100 ms. |
| `tp.close()`, `with tp:` | Lets the handle go for good; a later call refuses. |

### `Exchange`

One request a `UdsClient` put through, answered or not (`diag.last`).

| member | what |
|---|---|
| `x.request` | The request as it went out (a suppressed one with its bit set). |
| `x.answer` | The positive answer, a negative one's `7F <sid> <nrc>`, an undecodable one as it came, or `b""` when none came. |
| `x.nrc` | The negative response's code, else `None`. |
| `x.sent` | Whether the request went out whole. `False`: the ECU never had all of it, so repeating it does not ask twice. |
| `x.rtt_us` | From the send to the final answer, or to the failure, in microseconds. |
| `x.pending`, `x.pending_us` | How many responsePending (0x78) came, and the time from the first to the end. |

### `KeepAliveStatus`, `KeepAliveWarning`

`diag.keep_alive_status` is a `KeepAliveStatus`, a frozen dataclass: `period_ms`, `sent`,
`failures`, `running`. A `KeepAliveWarning` (a `RuntimeWarning`) is a keep-alive that failed since
the client's previous call, said at that call: refused (the session then not kept until one is
answered again), responsePending past its window, or the carrier failed.

### `Dtc`, `SnapshotId`, `SnapshotRecord`, `Snapshot`, `Extended`

The fault memory as the ECU reported it.

| member | what |
|---|---|
| `Dtc.code`, `Dtc.name` | The 24-bit DTC and failure-type byte, and SAE J2012's display (`U0121-00`). |
| `Dtc.status`, `Dtc.availability` | The status byte, and the bits the ECU reports (0xFF where its answer carries no mask). |
| `Dtc.bits` | `{name: bool}` for each ISO 14229-1 status bit the ECU reports. |
| `Dtc.fault`, `SnapshotId.fault` | A `NodeClient`'s: the name of the node's `[[fault]]` with that DTC; `None` otherwise. |
| `SnapshotId.code`, `SnapshotId.name`, `SnapshotId.record` | A DTC holding a snapshot, and the record's number. |
| `SnapshotRecord.number`, `SnapshotRecord.dids` | A snapshot record's number, and `{did: value}` in the ECU's order. |
| `Snapshot.dtc`, `Snapshot.records` | The DTC with its status, and its records (none: nothing stored). |
| `Extended.dtc`, `Extended.records` | The DTC with its status, and `{record number: bytes}`. |
| `Extended.occurrence`, `Extended.aging`, `Extended.failed_cycles` | blobly_emb's counters (records 0x01, 0x02, 0x03), `None` where the answer does not carry one. |

### `Nodes`, `Node`, `NodeTarget`, `NodeFaults`, `Fault`, `Routines`, `Routine`

`net.nodes` is a `Nodes`: the nodes of the run's system model, in system.toml's order, read like
`Channels` (`net.nodes.zone_a`, `net.nodes["zone-a"]`, `net.nodes[0]`, `net.nodes.keys()`). A
`Node` belongs to the run that listed it: after a stop and a start it goes on working while the
run's model has a node of its name at its position, and refuses otherwise.

| member | what |
|---|---|
| `node.name` | Its name in system.toml. |
| `node.described` | Its ecu.toml was read; else `node.problem` says why, and it lists only the ISO DIDs. |
| `node.problem` | Why its ecu.toml was not read, `""` when it was. |
| `node.server` | Its ecu.toml declares a diagnostic server (`[uds]`, `[isotp]` or `[doip]`). |
| `node.reference_key` | Its `[uds] security_key` is blobly_net's reference key, which `security_access` computes without a `key_fn`. |
| `node.authenticates` | Its `[uds] access` is `"authentication"`: it unlocks with `authenticate` (0x29) and answers 0x27 serviceNotSupported. |
| `node.dids` | Its DIDs, a `Dids`: its own, then the ISO identification DIDs it does not declare. |
| `node.faults` | Its `[[fault]]`s, a `NodeFaults` (`node.faults.SpeedImplausible`), each a `Fault`. |
| `node.routines` | Its routine controls, a `Routines` (`node.routines.Start_SelfTest`, by position, `keys()`), each a `Routine`: an ODX node's 0x31 services, or an ecu.toml's `[[routine]]` tables (`Start_`, `Stop_` and `RequestResults_` before the name). |
| `node.targets` | Where the run reaches it, each a `NodeTarget`. |
| `node.did(key)` | The listed `Did` that `key` names (its name, or its identifier); `None` for an identifier it does not list; `KeyError` for a name none has. |
| `node.uds(channel=None)` | A `NodeClient` on it, on `channel` when it is reached on several. `Refused`, saying how it is reached, when no channel of the run reaches it. |
| `NodeTarget.channel`, `NodeTarget.tx`, `NodeTarget.rx`, `NodeTarget.ext` | The `Channel`, and on CAN the request and response ids and whether they are 29-bit (`None`, `None`, `False` on DoIP). |
| `Fault.name`, `Fault.dtc`, `Fault.dtc_name` | The fault's name, its 24-bit DTC and SAE J2012's display of it (`U0401-00`). |
| `Routine.name`, `Routine.id`, `Routine.control` | Its name, the routine identifier, and `"start"`, `"stop"` or `"results"`. |
| `Routine.option`, `Routine.answer` | The parts its request carries past the identifier and those its positive answer returns, each a `DidPart` (none: the record carries nothing). |
| `Routine.option_size`, `Routine.answer_size` | Those records' bytes, `None` where the description does not say. |
| `Routine.gate` | A `Gate`, or `None` where none is declared: it runs in any session, unlocked. |
| `Routine.index` | Its position in the node's listing. |
| `nodes.keys()`, `node.faults.keys()`, `node.routines.keys()` | The names, in order, each once. |

### `Dids`, `Did`, `DidPart`, `Gate`

`node.dids` is a `Dids`, read like `Channels` (`node.dids.SteerLimit`, `node.dids["ECU serial
number"]`, by position, `node.dids.keys()`). A DID of no name is reached by position or
`node.did(identifier)`.

| member | what |
|---|---|
| `Did.id`, `Did.name` | The identifier, and its name: its signal's or parameter's, ISO's for a standard identifier, else `""`. |
| `Did.kind` | Where its value comes from: `"ascii"`, `"bytes"`, `"signal"`, `"param"`, `"param_status"`, `"tx_saturations"`, for a node a row describes by ODX `"fields"`, `"text"` or `"data"` (the ECU's value laid out as integers, as a text, or bytes; a `[[did]]` with `crash = true` is `"fields"` too, the crash the node restarted from, and so is one with `can_errors = "<bus>"`: `rx_overruns` and `busoff_recoveries`, what the node's CAN driver counted on that bus since start), or `"unknown"` (no layout known: bytes). |
| `Did.size` | Its value's bytes, `None` where the description does not say. |
| `Did.parts` | What a value is made of, each a `DidPart`. |
| `Did.by_label` | `read` answers `{label: value}`: several parts, or a parameter status. |
| `Did.read_gate`, `Did.write_gate` | A `Gate`, or `None` where none is declared: read in any session; not writable. |
| `Did.index` | Its position in the node's listing. |
| `DidPart.label`, `DidPart.kind`, `DidPart.hint` | A field's name (else `"text"` or `"bytes"`), `"int"`, `"bool"`, `"text"`, `"bytes"`, `"number"` (a value the description scales: read as a float, written as a number rounded to the nearest raw value) or `"label"` (a text-table label: a str, written as a label or an integer raw value), and what it accepts as the engine says it (`"u16 0..360"`, `"number -40..6513.5 °C"`, `"one of Off, On, Auto"`). |
| `Gate.sessions`, `Gate.level` | The sessions it is served in by their ecu.toml names (none: any), and the security level it needs (0: none). `str(gate)` is `"extended, level 1"`. |
| `dids.keys()` | The names, in order, each once. |

### `FunctionalReply`

One client's reply to a functional request (`ch.uds_functional`).

| member | what |
|---|---|
| `r.outcome` | `"positive"`, `"negative"`, `"silent"`, `"pending"` or `"failed"`. |
| `r.answer` | The answer's bytes (positive, or `7F <sid> <nrc>`); `b""` for none. |
| `r.nrc` | A negative answer's code, else `None`. |
| `r.pended` | Whether responsePending came on the way. |
| `r.error` | Why it failed, else `""`. |

### `DoipAnnouncement`

What a DoIP entity says about itself (`ch.discover`, `blobly.doip_listen`).

| member | what |
|---|---|
| `a.vin` | The VIN, or `None` when the entity has none. |
| `a.logical_address` | Its logical address. |
| `a.eid`, `a.gid` | Its entity id and group id, 6 bytes each. |
| `a.source` | `"host:port"` it came from, which a tester dials. |

### `E2eStatus`

A received frame's E2E verdict (`f.e2e`), a `str` enum: each member equals its string
([E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends)).

| member | what |
|---|---|
| `E2eStatus.OK` | `"ok"`: its CRC matches, and its counter is the next one. |
| `E2eStatus.BAD_CRC` | `"bad_crc"`: its CRC does not match its bytes. |
| `E2eStatus.REPEATED` | `"repeated"`: its counter repeated the previous frame's. |
| `E2eStatus.SKIPPED` | `"skipped"`: its counter jumped, or holds a value the profile never sends. |
| `E2eStatus.TRUNCATED` | `"truncated"`: shorter than its message. |
| `E2eStatus.TIMEOUT` | `"timeout"`: later than its message's `E2ETimeout` after the last valid frame. |

### `E2eError`

`blobly.E2eError(message, code=-12, status=None, frame=None)`, a `BloblyError`: what `expect` and
`expect_signal` with `e2e=True` raise for a frame of their message that does not pass.

| member | what |
|---|---|
| `str(e)` | The frame, and its verdict with what it means. |
| `e.status` | The verdict, an `E2eStatus`; `None` where the frame's message has no E2E to check. |
| `e.frame` | The `Frame`. |
| `e.code` | -12. |

### `FaultKind`

`blobly.FaultKind`, a `str` enum: what `net.fault` does to a message. Its plain string works too.

| member | what |
|---|---|
| `FaultKind.DROP` | `"drop"`: not sent. |
| `FaultKind.BAD_CRC` | `"bad_crc"`: sent with its E2E checksum inverted. |
| `FaultKind.FREEZE_COUNTER` | `"freeze_counter"`: sent, its E2E alive counter stopped. |
| `FaultKind.OUT_OF_RANGE` | `"out_of_range"`: sent with one signal past its declared range. |

### `FaultRefused`

`blobly.FaultRefused`, a `Refused`: the engine refused a fault that could not take effect,
and armed nothing.

| member | what |
|---|---|
| `str(e)` | Why, in the engine's words. |
| `e.code` | -1. |

### `SignalRefused`

`blobly.SignalRefused`, a `Refused`: the engine refused a signal value that could not reach the
wire, and set nothing.

| member | what |
|---|---|
| `str(e)` | Why, in the engine's words. |
| `e.code` | -1. |

### `Generators`, `Generator`

`net.generators` is a `Generators`: the run's generators, every CAN channel's in project order.

| member | what |
|---|---|
| `gens["Name"]`, `gens["CAN1/Name"]`, `gens[i]` | By name, else by channel and name (`KeyError` for none, or for a name two share); by position (`IndexError` past the end). |
| `for g in gens`, `len(gens)` | In project order. |
| `g.name`, `g.channel`, `g.message`, `g.trigger` | Its name, the name of the channel it is written under, its DBC message (`""` for a raw frame), and `"manual"`, `"key"` or `"cyclic"` as the project writes it. |
| `g.id`, `g.ext` | The frame's id (its message's) and whether it is 29-bit. |
| `g.running` | Sending on its cycle now. |
| `g.cycle_ms` | Its cycle, 0 for none; set it (1 .. 3600000) to change it from the next frame. |
| `g.sent` | Frames its bus took, fired and cyclic alike. |
| `g.skipped` | Slots of its cycle it left out because its sending loop, or its last send, was late: never sent back to back afterwards. On a cycle, `sent + skipped` follows the slots that passed; a fire adds to `sent` alone, and a slot whose send failed is in neither. |
| `g.applied` | The last frame its bus took was built after the last edit of what it sends (`set`, `source`, `unset`, `data`); `True` before any edit. |
| `g.wait_applied(timeout_ms=1000)` | Waits until `g.applied`; `Timeout` when it did not happen within `timeout_ms`. |
| `g.data` | A raw generator's payload (`b""` for a message's); set it (bytes) to send that from the next frame (8 bytes at most, 64 on a CAN-FD row or wire). |
| `g.signals()` | The signals it lists as the next frame takes them: `{name: value}` for a static one, `{name: (kind, params)}` for a sourced one, `params` exactly what that kind reads; `{}` for a raw frame. |
| `g.unset(signal)` | Takes `signal` off its list from the next frame: the message's template holds it again. |
| `g.target`, `g.note` | The interface it sends on, and why it cannot send (`""` when it can). |
| `g.fire(timeout_ms=5000)` | Sends its current frame once; returns once the bus took it. `Timeout` after `timeout_ms` (at most 5000). |
| `g.start(cycle_ms=None)`, `g.stop()` | Sends it on its cycle (its own for `None` or 0); ends that. |
| `g.set(signal, value)` | `signal` at a static value from the next frame. |
| `g.source(signal, kind, **params)` | `signal` on a value source from the next frame: `kind` one of `"const"`, `"sine"`, `"sawtooth"`, `"counter"`, `"stepmod"`; `params` from `value`, `offset`, `amplitude`, `freq`, `phase`, `min`, `max`, `period`, `start`, `step` (1 when omitted), `modulo`, `count`, `base`, every other 0. |

### `GeneratorRefused`

`blobly.GeneratorRefused`, a `Refused`: the engine refused a generator call that could not take
effect, and nothing changed.

| member | what |
|---|---|
| `str(e)` | Why, in the engine's words. |
| `e.code` | -1. |

### `BloblyError`, `Refused`, `NegativeResponse`, `Timeout`, `PendingExpired`, `UndecodableAnswer`, `CarrierFailed`, `ConnectionLost`, `RoutingDenied`, `FlashFailed`, `WriteGated`

`blobly.BloblyError(message, code=-1)`, an `Exception`: the engine refused, or a call failed. The
others are its subclasses (see [Errors](#17-errors) and
[UDS diagnostics](#10-uds-diagnostics)).

| member | what |
|---|---|
| `str(e)` | The engine's message; for an expectation's `Timeout`, what was expected and what came instead. |
| `e.code` | -1 refused, -2 no such handle, -3 the wrong state; -4 to -10 the ways a UDS call fails; -11 a flash's own verdict; -12 a frame that failed its E2E check (`E2eError`); -13 a described write its gate does not allow yet. |
| `e.nrc`, `e.nrc_name` | `NegativeResponse` only: the code, and ISO 14229-1's name for it. |
| `e.exchange` | `NegativeResponse` and `ConnectionLost`: the `Exchange` it ended. |
| `e.routing_code`, `e.routing_name`, `e.hint`, `e.tester` | `RoutingDenied` only: the routing activation response code, ISO 13400-2's meaning, what to do about it, and the tester address asked for. |
| `e.session`, `e.level` | `WriteGated` only: the session to switch to (0: none) and the security level to unlock (0: none; its seed request is `security_access(2 * level - 1)`). |

### `blobly.pytest_plugin`

The pytest plugin ([Testing with pytest](#15-testing-with-pytest)). Not imported by `blobly`: a
suite loads it with `pytest_plugins = ["blobly.pytest_plugin"]` or `-p blobly.pytest_plugin`.

| name | what |
|---|---|
| `project` | Fixture: the started `Project`, its run the test module's (or the session's, `blobly_run`), its loops waited for after each start (`wait_ready`); each test hears what arrives from its start, its channels kept on the bus, and its handlers and faults go with it. |
| `can1`, ... | Fixtures: one per enabled channel, named after it (lowercased, `_` for what a Python name cannot hold). |
| `diag` | Fixture: a `UdsClient` on the first enabled CAN channel (at 0x7E0 / 0x7E8), else the first DoIP one, or on the one named by parametrizing it indirectly — a `NodeClient` when the name is a node's of the system model; closed after the test. |
| `blobly_project` | Ini value: the project, relative to the ini file. |
| `--blobly-project=PATH` | Command line: the project, relative to the working directory; overrides the ini value. |
| `blobly_run` | Ini value: `module` (default), a run per test module, or `session`, one run for the session. |
| `--blobly-run=SCOPE` | Command line: `module` or `session`; overrides the ini value. |
| `blobly_channels` | Ini value: `lazy` (default), a row that does not open warned of once per run, or `required`, each test's setup an error. |
| `blobly_interfaces` | Ini value: rows attached elsewhere than the project says, one `NAME=IFACE` a line (`blobly.Project`'s `interfaces`). |
| `--blobly-interface=NAME=IFACE` | Command line, repeatable: one row's interface; replaces the ini's for that row. |

---

## 19. What is not there yet

Python covers bringing a project up, its channels, raw CAN, DBC messages and signals, the event
loop, background senders, bus health and metrics, fault injection, generator control, E2E (verdicts on received frames,
the declared E2E stamped on sends, the Profile 1 and Profile 5 helpers), UDS over CAN and DoIP
(0x27 and 0x29 unlocking, its timing, and a node behind a DoIP gateway), nodes of the system model with their DIDs by name, raw ISO-TP, DoIP
discovery, SOME/IP send, call and listen, flashing, replay and recording to a file, the WSL bridge, J1939 transport-protocol messages and address claims, the NM reading, LIN buses (a project's and one by address), a bus opened by address,
interface discovery and Vector channel assignment, `expect` and a pytest plugin. [#507](https://github.com/MartenH/blobly_net/issues/507)
planned it in phases; Phases 1 and 2 are done, and what is left is in Phase 3:

**Phase 1: diagnostics from Python.**
- UDS over CAN is here ([UDS diagnostics](#10-uds-diagnostics)): sessions, DIDs, 0x27 and 0x29,
  resets, 0x14 / 0x28 / 0x85, routines (0x31), I/O control (0x2F), memory by address (0x23 /
  0x3D), DTCs with snapshots and extended data, functional addressing, raw and suppressed
  requests, the exchange timing and typed errors.
- The DoIP tester is here ([DoIP](#11-doip)): UDS over DoIP rows, functional addressing to
  0xE400, `discover` and `doip_listen`, with a denied routing activation and a lost connection
  typed.

**Phase 2: the rest of Lua's surface, and gaps both languages share.**
- SOME/IP send, call and listen are here ([SOME/IP](#12-someip)), and so is `flash.program`
  ([Flashing](#13-flashing)), with a simulated bootloader to rehearse it against.
- Stating a frame's format is here (`format=` on `ch.send`, `ch.send_cyclic`, `msg.send` and
  `msg.send_cyclic`, and a message's own format from its database, `msg.format`;
  [Raw frames](#5-raw-frames)).
- Generator control is here ([Generators](#generators)): fire, start, stop, the cycle, a signal's
  value or source.
- Replay control and recording to a file are here ([Replay and recording](#14-replay-and-recording)).
- E2E verify on receive, and E2E declared in the DBC applied on send, are here
  ([E2E on what a script reads and sends](#e2e-on-what-a-script-reads-and-sends)).
- Background cyclic senders and a session keep-alive are here
  ([Sending in the background](#sending-in-the-background),
  [UDS diagnostics](#10-uds-diagnostics)). An `on_send` callback that computes each frame is
  not: a frame computed afresh each period is the event loop's `on_timer` and `send`.
- Bus metrics are here ([Bus metrics](#bus-metrics)): load, and the dropped, error and
  undecodable counters, during a run.
- Targets by node name from `system.toml` (or a row's ODX), and the DID codec from `ecu.toml` (or
  the ODX), are here ([Nodes and their DIDs](#nodes-and-their-dids)): a node reached by its name,
  its DIDs read and written by name through its layout, a gated write refused with what it needs,
  and its DTCs named.
- Raw ISO-TP, UDS timing and the DoIP gateway retarget are here ([Raw ISO-TP](#raw-iso-tp),
  [UDS diagnostics](#10-uds-diagnostics), [DoIP](#11-doip)).
- J1939 transport-protocol reassembly and the address directory are here ([J1939](#j1939)).
- The NM reading is here ([Network management](#network-management)).

**Phase 3: hardening for AI.** A JSON run report and an overall run timeout are the Lua runner's
(`cmd/script --report`, `--timeout`), beside pytest's own reports here, and the typed package with
VS Code as its console is here ([vscode.md](vscode.md)). Still planned: an API stability policy
for this package, and, optionally, a stub generator for a project's channel and message names
(`blobly stubs`) and an MCP server.

Not planned: Python inside the GUI, or a console panel there. VS Code is the console
([vscode.md](vscode.md)), and this package brings a project up in your own process. Also not
built: removing a handler, and wheels for platforms other than Linux x86_64 and Windows x64.
