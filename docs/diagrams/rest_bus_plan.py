"""The rest bus built from the databases and a recording: what goes in, what is written beside the
project, and what runs (docs/rest_bus_design.md). Three pictures: the whole path, where each
message's timing and values come from, and the phases."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from drawio import Diagram

out = sys.argv[1]


def card(d, x, y, w, h, title, body, pal, dashed=False):
    """A box with its title in bold above its body."""
    d.box(x, y, w, h, '', pal, dashed=dashed)
    d.text(x, y + 8, w, 16, title, fs=11, bold=True, color='#000000', align='center')
    d.text(x, y + 26, w, h - 32, body, fs=10, color='#000000', align='center')


def badge(d, x, y, n):
    """The phase that builds a piece, as a small numbered box at its corner."""
    d.box(x, y, 18, 18, str(n), 'red', fs=10, bold=True)


# ── 1. the whole path ────────────────────────────────────────────────────────────────────────
d = Diagram('rest-bus-plan', 'A rest bus from the databases and a recording', 1130, 520)

# what goes in
d.text(20, 14, 170, 18, 'what you have', fs=11, bold=True, color='#333333')
d.box(20, 40, 170, 56, 'DBC or ARXML per bus\nthe network\'s databases', 'yellow', bold=True, fs=11)
d.text(20, 100, 170, 44, 'ids, layout, cycles, start\nvalues, E2E, NM, senders', fs=10)
d.box(20, 160, 170, 44, 'the ECU under test\none name', 'yellow', bold=True, fs=11)
d.box(20, 262, 170, 56, 'a recording, optional\n.mf4 or candump .log', 'yellow', bold=True, fs=11,
      dashed=True)
d.text(20, 322, 170, 44, 'a drive or a bench capture\nof the real vehicle', fs=10)

# the dialog
d.box(225, 28, 210, 392, 'New rest bus…', 'grey', bold=True, valign='top', fs=12)
d.text(237, 50, 190, 30, 'a dialog — and one call from\nPython or the command line', fs=10)
d.box(239, 92, 182, 62, 'a bus per database;\nevery sender but the ECU\nunder test is simulated', 'blue', fs=10)
d.box(239, 166, 182, 62, 'recorded buses matched to\nthe databases by the ids\nthey carry', 'blue', fs=10)
d.box(239, 240, 182, 88, 'extract, per message:\nthe cycle the database does\nnot state · steady values ·\nthe non-periodic occurrences',
      'blue', fs=10)
d.box(239, 340, 182, 66, 'coverage report: sent right,\nwrong timing, never;\nevery E2E CRC recomputed', 'plain',
      fs=10, dashed=True)
badge(d, 411, 332, 0)
d.line([(190, 68), (225, 68)])
d.line([(190, 182), (225, 182)])
d.line([(190, 290), (225, 290)])

# what it writes
d.box(470, 28, 230, 392, 'what it writes', 'grey', bold=True, valign='top', fs=12)
card(d, 484, 62, 202, 92, 'the project  (.blobnet)', 'a row per bus, reading its\ndatabase; under_test: the ECU',
     'orange')
d.text(484, 160, 202, 18, 'and beside it, per bus:', fs=10, color='#333333')
card(d, 484, 184, 202, 96, 'profile', 'learned cycles and steady\nvalues, by message and\nsignal name', 'orange')
badge(d, 676, 176, 2)
card(d, 484, 300, 202, 96, 'track', 'the non-periodic messages:\nwhen, and with what payload', 'orange')
badge(d, 676, 292, 3)
d.line([(435, 108), (470, 108)])
d.line([(435, 284), (470, 284)])

# what runs
d.box(735, 28, 215, 392, 'Blobly Net at run time', 'grey', bold=True, valign='top', fs=12)
d.text(747, 50, 195, 18, 'the only sender; no recording here', fs=10)
d.box(749, 78, 187, 46, 'a generator per message of\nevery simulated node', 'blue', fs=10, bold=True)
d.box(749, 134, 187, 60, 'when: the database\'s cycle,\na learned cycle, or the\ntrack\'s occurrences', 'plain', fs=10)
d.box(749, 204, 187, 60, 'what: start values, steady\nvalues, the track\'s payload,\nor what a script sets', 'plain', fs=10)
d.box(749, 274, 187, 60, 'stamped per frame: E2E\ncounter and CRC; NM\nannounced', 'plain', fs=10)
badge(d, 926, 266, 1)
d.box(749, 344, 187, 60, 'answers: response rules,\na UDS server per node', 'plain', fs=10, dashed=True)
badge(d, 926, 336, 4)
d.line([(700, 108), (735, 108)])
d.line([(700, 232), (735, 232)])
d.line([(700, 348), (735, 348)])

# the buses and the ECU
d.bar(975, 28, 14, 392, 'orange')
d.text(947, 424, 70, 30, 'CAN / CAN-FD\nevery bus', fs=10, align='center', bold=True)
for y in (120, 224, 328):
    d.line([(950, y), (975, y)])
d.box(1010, 184, 105, 80, 'ECU under\ntest\nthe one real\nnode', 'green', bold=True, fs=11)
d.line([(989, 224), (1010, 224)], both=True)

# the test
d.box(735, 450, 215, 56, 'your test — Python, Lua, the GUI:\nset a signal, inject a fault,\nexpect the answer', 'orange', fs=10)
d.line([(842, 450), (842, 420)])
d.text(20, 452, 690, 50, 'The recording is read once, to build generators; nothing plays it at run time.\n'
       'A number in red is the phase that builds the piece (0 the yardstick … 4 answers).', fs=11,
       color='#333333')
d.write(os.path.join(out, 'rest-bus-plan.drawio.svg'))


# ── 2. per message: when and what ────────────────────────────────────────────────────────────
d = Diagram('rest-bus-sources', 'Where each message\'s timing and values come from', 1010, 500)
COL = [(20, 215), (250, 215), (480, 250), (745, 245)]
for (x, w), head in zip(COL, ['what the database says', 'what the wire shows',
                              'when the generator sends', 'what it sends']):
    d.text(x, 14, w, 20, head, fs=12, bold=True, color='#333333')


def ticks(d, x, y, at, wide=2):
    """A time axis with a mark per frame."""
    d.line([(x + 10, y + 46), (x + 205, y + 46)], color='#999999', arrow=False)
    for t in at:
        d.line([(x + 10 + t, y + 30), (x + 10 + t, y + 46)], arrow=False, width=wide)


ROWS = [
    ('cyclic, as declared', 'a cycle time, and the wire agrees',
     [i * 26 for i in range(8)],
     ('yellow', 'the database\'s cycle'),
     ('orange', 'steady values from the profile;\nstart values with no recording')),
    ('cyclic, and more on a change', 'a cycle, with signals sent\non change or on write',
     [0, 26, 52, 60, 66, 78, 104, 130, 156, 162, 182],
     ('yellow', 'the cycle, and a change of a\nsignal that declares it'),
     ('orange', 'steady values; a value track\nwhere the changes matter')),
    ('no cycle, periodic all the same', 'sent on write, or network\nmanagement: no cycle time',
     [i * 36 + 8 for i in range(6)],
     ('orange', 'a cycle learned from the recording\n(NM: the database\'s NM attributes)'),
     ('orange', 'steady values from the profile')),
    ('sporadic, or in bursts', 'object lists, transport\nsessions, events',
     [4, 9, 14, 19, 74, 79, 84, 131, 136, 141, 146, 151],
     ('orange', 'the track: the recorded occurrences,\nlooped on the engine\'s clock'),
     ('orange', 'the track: the recorded payloads')),
]
for i, (name, says, at, when, what) in enumerate(ROWS):
    y = 44 + i * 88
    (x0, w0), (x1, w1), (x2, w2), (x3, w3) = COL
    card(d, x0, y, w0, 74, name, says, 'grey')
    d.box(x1, y, w1, 74, '', 'plain')
    ticks(d, x1, y, at)
    d.box(x2, y, w2, 74, when[1], when[0], fs=10)
    d.box(x3, y, w3, 74, what[1], what[0], fs=10)
d.box(20, 400, 970, 40, 'whatever the source, the engine stamps each frame: E2E counter and CRC fresh (no jump where a track '
      'wraps),\nand a fault or a value a script sets is applied before the checksum', 'green', fs=10)
d.box(20, 456, 16, 16, '', 'yellow')
d.text(44, 454, 200, 20, 'stated by the database', fs=10)
d.box(250, 456, 16, 16, '', 'orange')
d.text(274, 454, 420, 20, 'learned from the recording, kept in the files beside the project', fs=10)
d.write(os.path.join(out, 'rest-bus-sources.drawio.svg'))


# ── 3. the phases ────────────────────────────────────────────────────────────────────────────
d = Diagram('rest-bus-phases', 'The phases, each judged by the coverage report', 1010, 250)
PH = [
    ('0 · the yardstick', 'coverage report: what the\nrest bus sends right, with\nthe wrong timing, or never,\nheld against a recording', 'plain', False),
    ('1 · the database, read fully', 'E2E as the file spells it;\nsignal send types; NM from\nits attributes; under_test:\nin one line', 'yellow', False),
    ('2 · the profile', 'learned cycles and steady\nvalues, by name, in a file\nbeside the project', 'orange', False),
    ('3 · the track', 'non-periodic messages sent\nby the engine, re-stamped;\nJ1939 transfers re-sent as\nmessages', 'orange', False),
    ('4 · answers', 'request and answer pairs\nfound in the recording,\nproposed as rules; UDS for\nthe ECU\'s own requests', 'plain', True),
]
for i, (title, body, pal, dashed) in enumerate(PH):
    x = 20 + i * 198
    card(d, x, 20, 178, 130, title, body, pal, dashed)
    if i:
        d.line([(x - 20, 85), (x, 85)])
d.box(20, 172, 970, 30, 'New rest bus… — the dialog grows with them: databases and the ECU from phase 1, the recording '
      'from phase 2', 'blue', fs=10)
d.text(20, 212, 970, 30, 'Each phase is its own pull requests with hand-made fixtures, and is judged by the coverage '
       'report moving. Phase 4 is decided after 0–3 show what is still missing.', fs=10)
d.write(os.path.join(out, 'rest-bus-phases.drawio.svg'))
