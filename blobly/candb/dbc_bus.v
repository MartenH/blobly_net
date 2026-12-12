// What a DBC states about the bus it describes, in the network attributes Vector's templates
// define: `Baudrate`, `BaudrateCANFD` and `BusType`. Each is the file's `BA_` record at network
// scope, else the attribute's `BA_DEF_DEF_` unless the file defines the attribute at an object's
// scope. Carried on the Database (`bus`) and written back by a Save; a merge (merge_dbs) carries
// none, as for `nm`.
module candb

const bus_attr_names = ['Baudrate', 'BaudrateCANFD', 'BusType']

// DbcBus is a DBC's statement about its bus.
pub struct DbcBus {
pub:
	baudrate    int    // `Baudrate`, bit/s; 0: not stated
	fd_baudrate int    // `BaudrateCANFD`, the data phase's rate; 0: not stated
	bus_type    string // `BusType` as written (`CAN`, `CAN FD`); '': not stated
}

// fd is whether the file calls its bus CAN-FD.
pub fn (b DbcBus) fd() bool {
	return b.bus_type.to_lower().replace(' ', '') == 'canfd'
}

// BusAttrs collects the three attributes' records while a file is read.
struct BusAttrs {
mut:
	values   map[string]string // the BA_ records at network scope
	defaults map[string]string // the BA_DEF_DEF_ records
	scoped   map[string]bool   // defined at an object's scope: its default is not the network's
}

const object_scopes = ['BU_', 'BO_', 'SG_', 'EV_']

// take keeps `line` when it is one of these attributes' `BA_` at network scope or its
// `BA_DEF_DEF_`. A `BA_DEF_` is looked at for its scope and left to the reader.
fn (mut c BusAttrs) take(line string) bool {
	if line.starts_with('BA_DEF_ ') {
		def := line['BA_DEF_ '.len..].trim_space()
		if def.all_before(' ') in object_scopes && def.all_after('"').all_before('"') in bus_attr_names {
			c.scoped[def.all_after('"').all_before('"')] = true
		}
		return false
	}
	is_default := line.starts_with('BA_DEF_DEF_ "')
	if !is_default && !line.starts_with('BA_ "') {
		return false
	}
	body := line.all_after('"')
	name := body.all_before('"')
	if name !in bus_attr_names {
		return false
	}
	value := body.all_after('"').trim_space().trim_right(';').trim_space()
	if is_default {
		c.defaults[name] = value
		return true
	}
	// at network scope the value follows the name; an object keyword puts it at another scope
	if value.all_before(' ') in object_scopes {
		return false
	}
	c.values[name] = value
	return true
}

// stated is what the file says of the network's `name`: its own record, else the default of an
// attribute not defined at an object's scope.
fn (c BusAttrs) stated(name string) ?string {
	if v := c.values[name] {
		return v
	}
	if name in c.scoped {
		return none
	}
	return c.defaults[name] or { return none }
}

// resolve is the bus the records state, with a note per rate that is not a number.
fn (c BusAttrs) resolve() (DbcBus, []string) {
	mut notes := []string{}
	mut rates := map[string]int{}
	for name in ['Baudrate', 'BaudrateCANFD'] {
		value := c.stated(name) or { continue }
		rates[name] = attr_count(value) or {
			notes << '${name} ${value} is not a rate in bit/s; not read, and a Save drops it'
			continue
		}
	}
	bus_type := c.stated('BusType') or { '' }
	return DbcBus{
		baudrate:    rates['Baudrate']
		fd_baudrate: rates['BaudrateCANFD']
		bus_type:    bus_type.trim('"')
	}, notes
}

// bus_records is the three attributes as the writer emits them: [definitions], [defaults],
// [values], each only where the bus states it.
fn bus_records(b DbcBus) ([]string, []string, []string) {
	mut defs := []string{}
	mut defaults := []string{}
	mut vals := []string{}
	if b.baudrate > 0 {
		defs << 'BA_DEF_ "Baudrate" INT 0 ${if b.baudrate > 1000000 { b.baudrate } else { 1000000 }};'
		defaults << 'BA_DEF_DEF_ "Baudrate" 0;'
		vals << 'BA_ "Baudrate" ${b.baudrate};'
	}
	if b.fd_baudrate > 0 {
		defs << 'BA_DEF_ "BaudrateCANFD" INT 0 ${if b.fd_baudrate > 16000000 {
			b.fd_baudrate
		} else {
			16000000
		}};'
		defaults << 'BA_DEF_DEF_ "BaudrateCANFD" 0;'
		vals << 'BA_ "BaudrateCANFD" ${b.fd_baudrate};'
	}
	if b.bus_type != '' {
		defs << 'BA_DEF_ "BusType" STRING ;'
		defaults << 'BA_DEF_DEF_ "BusType" "";'
		vals << 'BA_ "BusType" "${b.bus_type}";'
	}
	return defs, defaults, vals
}
