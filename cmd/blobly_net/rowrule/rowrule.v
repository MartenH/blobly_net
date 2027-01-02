module rowrule

// A PROJECT ROW'S IDENTITY IS ITS INDEX (#575). A row's name and interface are not one: nothing
// makes the pair unique, and every key built from it was shared by two rows that agree on both —
// the Simulation panel's ids, and a DoIP entity's Log lines, which could not say which of two rows
// had failed to bind. The index is what app.chans is built 1:1 from (Chan.proj_idx), and a run's
// rows do not change (#120), so it holds for every worker that reads one. What the Simulation
// panel's ticks say is kept in the row itself (project.Channel.switched_off), so it goes where the
// row goes.

// sim_key names one simulated ECU for the panel's widgets: project row `row`, and the node by
// name. The row's name and interface are kept in the key, so what a widget remembers does not
// follow a row renamed or re-addressed into something else. Length-prefixed, so no name, interface or node can spell
// another's key.
pub fn sim_key(row int, name string, iface string, node string) string {
	return '${row}|${name.len}:${name}|${iface.len}:${iface}|${node}'
}

// label is how a Log line names project row `i` of rows named `names`: its name, and its row
// number (counted from 1, as the Configuration panel lists them) when another row has that name
// too — of two such rows, the one whose entity failed to bind could not be told apart. A number
// is added again while the label is still another row's literal name, so no two rows' labels are
// one string.
pub fn label(names []string, i int) string {
	if i < 0 || i >= names.len {
		return ''
	}
	mut l := names[i]
	for {
		mut taken := false
		for j, x in names {
			if j != i && x == l {
				taken = true
				break
			}
		}
		if !taken {
			return l
		}
		l = '${l} (row ${i + 1})'
	}
	return l
}

// chip_lit says whether a generator's bus chip for row `ci` (on `iface`) is lit. A generator
// that resolved to ONE row (`owner` >= 0) lights that row's chip alone, whatever other rows share
// its name and interface. One that resolved to no row — a `bus:` several rows answer to, or a
// wire no row owns — lights every row on the wire it transmits on (`target`), because that is
// all the file says: the chips then agree with the verdict instead of picking one of them.
pub fn chip_lit(ci int, iface string, owner int, target string) bool {
	if owner >= 0 {
		return ci == owner
	}
	return target != '' && iface == target
}
