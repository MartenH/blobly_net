"""restbus — a rest bus created from its databases (docs/rest_bus.md): the project file that
simulates every node of each bus but the ECU under test.

    import blobly
    notes = blobly.restbus.create(
        "bench.blobnet", under_test="Body",
        buses={"chassis": "com/chassis.dbc", "cabin": "com/cabin.dbc"},
        interfaces={"cabin": "can0"})
    with blobly.Project("bench.blobnet") as net:
        ..."""
import os
from collections.abc import Iterable, Mapping

from . import _lib

__all__ = ["create"]

_Path = str | os.PathLike[str]


def _field(what: str, value: str) -> str:
    """One field of a plan line: a `|` or a line break in it would read as another field or line."""
    if any(c in value for c in "|\0\r\n"):
        raise ValueError(f"{what} {value!r}: a | , a NUL or a line break cannot be passed")
    return value


def _databases(dbs: _Path | Iterable[_Path]) -> list[str]:
    if isinstance(dbs, (str, os.PathLike)):
        dbs = [dbs]
    out = [_field("database", os.fspath(d)) for d in dbs]
    if not out:
        raise ValueError("a bus needs a database")
    return out


def create(path: _Path, under_test: str | Iterable[str],
           buses: Mapping[str, _Path | Iterable[_Path]] | Iterable[_Path] | _Path, *,
           interfaces: Mapping[str, str] | None = None, name: str | None = None,
           overwrite: bool = False) -> list[str]:
    """Writes the project of a rest bus to `path` and returns what there is to say about it, one
    line each (what each bus simulates, a rate no database states).

    `under_test` is the ECU that is real on the bench (or several). `buses` maps each bus's name
    to its database — a .dbc or an .arxml#Cluster, or a list of them — or is a list of databases
    (or one), each a bus named after its file. A bus is an in-process one named after it unless `interfaces`
    attaches it ({"cabin": "can0"}, an interface as a project row names it, without a rate); its
    rates and CAN-FD setting are the database's. `name` is the project's name.

    Raises Refused with nothing written: a database that does not load, an ECU under test no
    database names (the nodes they name are listed), two buses of one name or on one wire, an
    interface that is not a CAN one, and a file that exists unless `overwrite`."""
    ecus = [under_test] if isinstance(under_test, str) else list(under_test)
    lines = [f"under_test={_field('under_test', e)}" for e in ecus]
    if name is not None:
        lines.append(f"name={_field('name', name)}")
    attach = dict(interfaces or {})
    if isinstance(buses, (str, os.PathLike)):
        buses = [buses]
    if isinstance(buses, Mapping):
        named = [(_field("bus", n), _databases(d)) for n, d in buses.items()]
    else:
        if attach:
            raise ValueError("interfaces names buses: give `buses` as {name: database}")
        named = [("", _databases(d)) for d in buses]
    for n in attach:
        if n not in [b for b, _ in named]:
            raise ValueError(f"interfaces: no bus {n!r} (buses: {', '.join(b for b, _ in named)})")
    for n, dbs in named:
        lines.append("|".join(["bus=" + n, _field("interface", attach.get(n, "")), *dbs]))
    out = os.fspath(path)
    if "\0" in out:  # a C string would end there and name another file
        raise ValueError(f"a path has no NUL: {out!r}")
    lib = _lib.lib()
    with _lib.state_lock:  # the notes are the library's until the next create
        # the plan carries file names: encoded as the file system's, so one that is not UTF-8 passes
        _lib.check(lib.bb_restbus_create(os.fsencode(out), os.fsencode("\n".join(lines)),
                                         1 if overwrite else 0))
        return [_lib.text(lib.bb_restbus_note(i)) for i in range(lib.bb_restbus_note_count())]
