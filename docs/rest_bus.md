# Rest-bus simulation

An ECU on a bench is alone. It expects the car around it, and without it sets timeout DTCs, falls
back, or goes to sleep. A **rest bus** is that car, played by Blobly Net: the ECU under test is the
one real node, and every other node on its buses is simulated.

![A DBC or ARXML database feeds Blobly Net's simulated nodes, which put cyclic frames on the CAN bus, with E2E counters and checksums where the database declares them; from the project they also answer UDS requests and, where the bus's NM cluster is configured, announce network management. The real ECU under test sits on the other side of the bus, and a Python or Lua test sets signals in the simulated nodes and checks what the ECU under test sends back.](rest-bus.drawio.svg)

## Which case is yours?

Start with case 1. The others add to it, in any combination.

| | the ECU under test needs | you need |
|---|---|---|
| [**1. Traffic only**](#1-traffic-only) | the other nodes' messages on the bus; nothing answers it | the databases |
| [**2. UDS answers**](#2-uds-answers) | the nodes it reads by diagnostics to answer | a recording, or the answers typed in |
| [**3. Answers to ordinary frames**](#3-answers-to-ordinary-frames) | a node to react when it sends something | the rule: you write it |
| [**4. Traffic like the real car's**](#4-traffic-like-the-real-cars) | the cycles, values and events the databases leave out | a recording |
| [**5. Something going wrong**](#5-something-going-wrong) | a message missing or corrupt, on purpose | a test, or the Simulation panel |

This page has the short way through each. [Rest-bus simulation in detail](rest_bus_details.md) has
the rules behind it.

## 1. Traffic only

Every node of the databases sends its messages, except the ECU under test. Nothing answers it.

In the app: **Configuration ▸ New rest bus...**, add one database per bus (`.dbc` or `.arxml`), tick
the ECU under test, **Create**, then **▶ Start**. The project it makes is short enough to type in
**Configuration ▸ File** instead:

```yaml
project:
  name: Bench
  version: 15
  under_test: [Body]          # everything that is real on the bench

buses:
  - name: cabin
    adapter: socketcan        # virtual: no hardware; pcan, kvaser, vector: Windows
    address: can0
    databases: [db/cabin.dbc]
    builtin_uds: false        # no diagnostic server beside the real ECU
```

What goes out, with nothing more to configure:

- each cyclic message at the database's cycle, every signal at its start value;
- a fresh counter and checksum in each message whose database declares AUTOSAR E2E Profile 1 or 5;
- network management, where the database states the cluster.

What does not: a message the database gives no cycle. The Simulation panel says per node how many
those are and shows each in grey, and [case 4](#4-traffic-like-the-real-cars) is how to get them.

**To be sure nothing answers.** **New rest bus...** sets up UDS answers for each node it sees the
ECU under test ask ([case 2](#2-uds-answers)). Untick **Include diagnostics** there to leave them
all out, or untick a node's **UDS** in the Simulation panel later. Two replies always remain, because a bus that carries
such messages does not work without them: Flow Control for a message
[longer than a frame](rest_bus_details.md#messages-longer-than-a-frame-can-tp), and the answer to a
[J1939 Request](j1939.md#a-request-for-a-parameter-group).

More: [from a DBC](rest_bus_details.md#from-a-dbc-in-one-line) ·
[naming the ECU once](rest_bus_details.md#or-name-the-ecu-under-test-once) ·
[having the project written](rest_bus_details.md#or-have-the-project-written) ·
[from ARXML](rest_bus_details.md#from-autosar-arxml) ·
[protection and network management](rest_bus_details.md#protection-and-network-management)

## 2. UDS answers

A gateway or a body computer reads its neighbours by UDS and reports the ones that stay silent.
Each node it asks gets a diagnostic server of its own.

**With a recording** that holds such an exchange, there is nothing to type: pick it under
**Recording...** in **New rest bus...**. Each node answers what it was asked there, with the values
it gave. The notes say which nodes answer, and which recorded requests they answer differently.

**Without one**, the databases can give the ids (where they mark their diagnostic messages) but
never the content. Type it in, on the bus:

```yaml
    simulation:
      - name: Door
        uds:
          rx: "0x730"         # the ECU under test asks here
          tx: "0x738"         # Door answers here
          dids:
            - { id: "0xF190", text: "YV1AB12C3D4567890" }
          dtcs:
            - { code: "0x900101", status: 9 }
```

Anything not listed is refused, as a real ECU refuses it. An ECU under test that unlocks its
neighbours with a security key of its own is refused too.

**To switch one off**, untick **UDS** on the node's line in the Simulation panel. Its requests then
go unanswered, its other messages go on, and it works while running. Like the other ticks there it
is [saved with the project](simulation.md#try-it-in-one-minute).

The other direction needs no simulation: to read the ECU under test yourself, use the
**Diagnostics** panel or a script.

More: [requests the ECU under test sends](rest_bus_details.md#requests-the-ecu-under-test-sends) ·
[everything a `uds:` block can hold](simulation.md#diagnostics-a-uds-server-per-ecu) ·
[over DoIP](simulation.md#the-same-ecu-over-ethernet-doip)

## 3. Answers to ordinary frames

The ECU under test sends a command and expects a status back. No CAN database says which frame
answers which, so this is the one case you write yourself.

**A fixed reply** is a rule on the node that answers. It sends the request's bytes back under
another id, with `add` added to one of them:

```yaml
    simulation:
      - name: Door
        responses:
          - { request: "0x101", response: "0x102", byte: 0, add: 1 }
```

**Anything else** is a few lines of script. Here `Door` opens when `Body`, the ECU under test, asks
for it, and sends an event frame with it (which this demo also sends on its own, from its recording):

```python
import blobly

with blobly.Project("projects/restbus-learned.blobnet") as net:
    net.wait_ready(5000)
    cabin = net.channels.cabin

    def on_command(frame):
        wake = cabin.decode(frame)["Wake"]
        net.set_signal(cabin, "Door", "DoorState", "Open", wake)  # in a message Door already sends
        cabin.messages.DoorEvent.send(Pressed=wake)               # a frame of its own

    net.on_message(cabin, cabin.messages.BodyCommand, on_command)
    net.run(2000)  # answers for two seconds
```

In Lua the calls are `on_message`, `sim.set`, `bus.send_message` and `run`.

**Which frames need an answer?** With a recording,
[`restbus --coverage`](rest_bus_details.md#what-answers-the-ecu-under-test) lists signals that
seem to answer the ECU under test, with how often and how fast. They are candidates to read; it
writes no rule. (It runs from a [source checkout](building.md#command-line-tools-source-checkout-only).)

More: [the rule](simulation.md#answering-requests) ·
[setting a signal](simulation.md#setting-a-signal) ·
[callbacks in Lua](scripting.md#reactive-callbacks--on_message--on_health--on_timer--run)

## 4. Traffic like the real car's

Databases leave things out: messages with no cycle that the car does send, start values no running
car shows, events. A recording of the real network has them, and there are two ways to use it.

| | learn from it | replay it |
|---|---|---|
| what is sent | the simulated nodes' own frames, at the recorded cycles and typical values; messages on no cycle at their recorded times | the recorded frames, without the ECU under test's |
| counters and checksums | fresh | as recorded, so they jump where it loops |
| set a signal, inject a fault, answer | yes | only for nodes simulated beside it |
| choose it when | nearly always | the ECU needs the real signal curves and jitter |

**Learn**: pick the file (`.mf4` or a candump `.log`) under **Recording...** in **New rest bus...**.
What it learned is written in files beside the project, which you can read and edit; the
recording itself is not needed again.

The learned events follow the recording's clock, over and over. They do not wait for the ECU under
test: a frame that answered it in the car is sent at its recorded time, asked or not. If you answer
that message yourself as in [case 3](#3-answers-to-ordinary-frames), delete its entry from the
learned file so that it is not sent twice.

**Replay**: a bus with `mode: replay`, and the ECU under test in `exclude:`:

```yaml
  - name: cabin
    adapter: socketcan
    address: can0
    mode: replay
    databases: [db/cabin.dbc]
    replay: { source: logs/drive.mf4, bus: can1, exclude: [Body], loop: true }
```

More: [what is learned](rest_bus_details.md#written-from-a-recording) ·
[the learned file](rest_bus_details.md#what-a-recording-taught-learned) ·
[replay](rest_bus_details.md#from-a-recording-instead) ·
[how much the databases alone give](rest_bus_details.md#how-much-of-the-rest-bus-the-databases-give)

## 5. Something going wrong

Does the ECU under test notice? Break one message of one node, from the **Simulation** panel or a
test:

| fault | what the ECU under test sees |
|---|---|
| `drop` | the message stops |
| `bad_crc` | its checksum is wrong |
| `freeze_counter` | its alive counter stands still |
| `out_of_range` | a signal past its declared range, in a valid frame |

```python
import blobly

with blobly.Project("projects/restbus-db.blobnet") as net:
    net.wait_ready(5000)
    can1 = net.channels.CAN1
    net.fault(can1, "ChassisECU", "WheelSpeeds", "drop", ms=500)      # gone for half a second
    net.set_signal(can1, "ChassisECU", "BrakeStatus", "BrakePedal", 80)
    can1.expect_signal("BrakeStatus", "BrakePedal", 80, 1000)
```

In the Simulation panel, untick a message to stop it (Save keeps that with the project); the other faults are behind its `fault...`
button. Unticking a node silences all of it.

More: [fault injection](simulation.md#fault-injection) ·
[signals that move](rest_bus_details.md#making-it-behave) ·
[checking the ECU's own counters and checksums](simulation.md#checking-the-other-sides-protection)

## Running it

- **In the app**, press **▶ Start**. In the trace's `origin` column `TX-S` is the rest bus, `TX` is
  you, and `RX` is what others sent: the ECU under test.
- **From a test**, Python and Lua start the same project without the app, on the bench or in CI
  with no hardware ([running it](rest_bus_details.md#running-it)).

What it cannot do is listed under [limits](rest_bus_details.md#limits).

**Examples**, all without hardware:

| project | shows |
|---|---|
| [restbus-db](../projects/restbus-db.blobnet) | case 1, listing the simulated nodes on the bus |
| [restbus-under-test](../projects/restbus-under-test.blobnet) | case 1, two buses, naming the ECU under test |
| [sim-demo](../projects/sim-demo.blobnet) | cases 2 and 3: `uds:` blocks and a `responses:` rule |
| [restbus-learned](../projects/restbus-learned.blobnet) | case 4, learned |
| [replay-answer](../projects/replay-answer.blobnet) | case 4, replayed, with a node that answers live |
