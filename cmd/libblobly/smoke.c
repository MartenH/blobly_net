/* smoke.c — a C host of libblobly: loads the library at run time, brings sim-demo up, hears
 * its simulated ECUs on inproc:CAN1, sends a frame, and does the same from a thread the HOST
 * created — the one the V runtime's collector did not see born — encodes and decodes through
 * CAN1's database (dbc/blobly_net.dbc), reads a DID of CAN1's SUT over UDS and over raw ISO-TP,
 * states a UDS handle's timing, retargets a DoIP handle, arms and clears a
 * fault and stamps an E2E Profile 1 frame, flashes a simulated bootloader on CAN1 with C
 * callbacks, fires and cycles a generator, then stops and starts again; then LIN, on a bus of its
 * own and on projects/lin-demo's BODY beside it; then 0x29 Authentication on projects/auth-demo's
 * node, over its CAN and its DoIP row.
 *
 *   gcc -o build/bb_smoke cmd/libblobly/smoke.c -ldl -lpthread   (Linux)
 *   build/bb_smoke build/libblobly.so projects/sim-demo.blobnet
 *
 * Exit 0 only when every step held; each failure names the step and bb_last_error. */
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "bb.h"

#ifdef _WIN32
#include <windows.h>
typedef HMODULE lib_t;
static lib_t lib_open(const char *p) { return LoadLibraryA(p); }
static void *lib_sym(lib_t l, const char *n) { return (void *)GetProcAddress(l, n); }
#else
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
typedef void *lib_t;
static lib_t lib_open(const char *p) { return dlopen(p, RTLD_NOW); }
static void *lib_sym(lib_t l, const char *n) { return dlsym(l, n); }
#endif

typedef const char *(*str_fn)(void);
typedef int (*int_fn)(void);
typedef int64_t (*i64_fn)(void);
typedef int (*str_int_fn)(const char *);
typedef const char *(*idx_str_fn)(int);
typedef int (*send_fn)(int, const bb_frame *);
typedef int (*recv_fn)(int, int, bb_frame *);
typedef int (*int_int_fn)(int);
typedef int (*vector_assign_fn)(int, int, int, int, int);
typedef int (*msg_info_fn)(int, int, bb_message *);
typedef int (*msg_str_fn)(int, int, char *, int);
typedef int (*sig_info_fn)(int, int, int, bb_signal *);
typedef int (*sig_str_fn)(int, int, int, char *, int);
typedef int (*sig_label_fn)(int, int, int, int, uint64_t *, double *, char *, int);
typedef int (*encode_fn)(int, int, int, const char *const *, const double *, bb_frame *);
typedef int (*decode_fn)(int, const bb_frame *, int *, double *, uint8_t *, int);
typedef int (*uds_open_fn)(int, const int64_t *, const int64_t *, bb_uds_target *);
typedef int (*uds_did_fn)(int, int, uint8_t *, int);
typedef int (*uds_last_fn)(int, bb_uds_exchange *, uint8_t *, int, uint8_t *, int);
typedef int (*uds_data_fn)(int, uint8_t *, int);
typedef int (*uds_dtc_fn)(int, int, bb_dtc *);
typedef int (*dtc_name_fn)(int, char *, int);
static int_int_fn bb_uds_supported_dtcs_p;
static uds_dtc_fn bb_uds_dtc_p;
static dtc_name_fn bb_dtc_name_p;
static uds_open_fn bb_uds_open_p;
typedef int (*uds_open_ext_fn)(int, const int64_t *, const int64_t *, int, bb_uds_target *);
static uds_open_ext_fn bb_uds_open_ext_p;
static uds_did_fn bb_uds_read_did_p;
static uds_last_fn bb_uds_last_p;
static uds_data_fn bb_uds_data_p;
typedef int (*doip_discover_fn)(const char *, int, int, bb_doip_announcement *);
typedef int (*doip_endpoint_fn)(int, char *, int, int *);
static doip_discover_fn bb_doip_discover_p;
static doip_endpoint_fn bb_doip_endpoint_p;
typedef int (*last_nrc_fn)(uint8_t *);
static last_nrc_fn bb_last_nrc_p;
typedef int (*fault_fn)(int, const char *, const char *, const char *, int, const char *);
typedef int (*p01_crc_fn)(const uint8_t *, int, int, int, int, const char *);
typedef int (*p01_protect_fn)(uint8_t *, int, int, int, int, int, const char *);
static fault_fn bb_sim_fault_p;
static int_fn bb_sim_clear_faults_p;
static p01_crc_fn bb_e2e_p01_crc_p;
static p01_protect_fn bb_e2e_p01_protect_p;
typedef int (*p05_crc_fn)(const uint8_t *, int, int, int);
typedef int (*p05_protect_fn)(uint8_t *, int, int, int, int);
static p05_crc_fn bb_e2e_p05_crc_p;
static p05_protect_fn bb_e2e_p05_protect_p;
typedef int (*e2e_attach_fn)(int, int);
typedef int (*e2e_stamp_fn)(int, int, bb_frame *);
static e2e_attach_fn bb_e2e_attach_p;
static e2e_stamp_fn bb_e2e_stamp_p;
static int_fn bb_thread_attach_p, bb_thread_detach_p;
typedef int (*flash_defaults_fn)(bb_flash_opts *);
typedef int (*flash_program_fn)(int, const uint8_t *, int, const bb_flash_opts *, bb_flash_report *);
typedef int (*boot_sim_fn)(int, const int64_t *, const int64_t *);
typedef int (*boot_stop_fn)(int, bb_boot_report *);
static flash_defaults_fn bb_flash_defaults_p;
static uds_open_fn bb_flash_open_p;
static flash_program_fn bb_flash_program_p;
static boot_sim_fn bb_boot_sim_p;
static boot_stop_fn bb_boot_sim_stop_p;
typedef int (*node_info_fn)(int, bb_node *);
typedef int (*str_out_fn)(char *, int);
static int_fn bb_node_count_p;
static vector_assign_fn bb_vector_assign_p;
static int_int_fn bb_vector_release_p;
static node_info_fn bb_node_info_p;
static str_out_fn bb_system_path_p;
typedef int (*gen_find_fn)(const char *);
typedef int (*gen_info_fn)(int, bb_generator *);
typedef int (*gen_text_fn)(int, int, char *, int);
typedef int (*gen_cycle_fn)(int, int);
typedef int (*gen_set_fn)(int, const char *, double);
typedef int (*gen_source_fn)(int, const char *, const bb_wave *);
static gen_find_fn bb_gen_find_p;
static gen_info_fn bb_gen_info_p;
static gen_text_fn bb_gen_text_p;
static gen_cycle_fn bb_gen_start_p, bb_gen_cycle_p;
static gen_set_fn bb_gen_set_p;
static gen_source_fn bb_gen_source_p;
static int (*bb_gen_fire_p)(int, int64_t, int64_t);
static int (*bb_gen_stop_p)(int);
static int (*bb_gen_count_p)(void);
static int (*bb_gen_run_p)(int64_t *);
static int (*bb_gen_signals_p)(int);
static int (*bb_gen_signal_info_p)(int, int, bb_gen_signal *);
static int (*bb_gen_signal_text_p)(int, int, int, char *, int);
static int (*bb_gen_unset_p)(int, const char *);
static int (*bb_gen_data_p)(int, uint8_t *, int);
static int (*bb_gen_set_data_p)(int, const uint8_t *, int);
static int (*bb_listing_count_p)(int);
static int (*bb_listing_free_p)(int);
static int (*bb_cyclic_start_p)(int, const bb_frame *, int);
static int (*bb_cyclic_data_p)(int, const uint8_t *, int);
static int (*bb_cyclic_status_p)(int, bb_cyclic_info *);
static int (*bb_cyclic_stop_p)(int);
static int (*bb_cyclic_free_p)(int);
typedef int (*replay_defaults_fn)(bb_replay_opts *);
typedef int (*replay_start_fn)(const int *, int, const bb_replay_opts *);
typedef int (*replay_info_fn)(int, bb_replay_info *);
typedef int (*record_start_fn)(const int *, int, const char *);
typedef int (*record_report_fn)(int, bb_record_report *);
typedef int (*int2_fn)(int, int);
static replay_defaults_fn bb_replay_defaults_p;
static replay_start_fn bb_replay_start_p;
static replay_info_fn bb_replay_status_p, bb_replay_stop_p;
static int2_fn bb_replay_wait_p;
static record_start_fn bb_record_start_p;
static record_report_fn bb_record_stop_p;
static int_int_fn bb_message_count_p;
static msg_info_fn bb_message_info_p;
static msg_str_fn bb_message_name_p;
static sig_info_fn bb_signal_info_p;
static sig_str_fn bb_signal_name_p, bb_signal_unit_p;
static sig_label_fn bb_signal_label_p;
static encode_fn bb_encode_p;
static decode_fn bb_decode_p;

static str_fn bb_version_p, bb_last_error_p;
static int_fn bb_init_p, bb_start_p, bb_stop_p, bb_channel_count_p;
static str_int_fn bb_load_p, bb_bus_open_p;
static idx_str_fn bb_channel_name_p, bb_channel_iface_p;
static send_fn bb_bus_send_p;
static recv_fn bb_bus_recv_p;
static i64_fn bb_now_ns_p;
static int_int_fn bb_bus_health_p, bb_bus_close_p, bb_channel_kind_p, bb_channel_health_source_p, bb_wait_released_p,
	bb_wait_ready_p, bb_uds_close_p;

/* raw ISO-TP, UDS timing and the DoIP retarget */
static int (*bb_isotp_open_p)(int, int64_t, int64_t, bb_uds_target *);
static int (*bb_isotp_send_p)(int, const uint8_t *, int);
static int (*bb_isotp_recv_p)(int, int, uint8_t *, int);
static int_int_fn bb_isotp_close_p, bb_uds_tester_present_p, bb_uds_cancel_p;
static int (*bb_uds_get_timing_p)(int, bb_uds_timing *);
static int (*bb_uds_set_wait_p)(int, int, int);
static int (*bb_uds_check_wait_p)(int, int);
static int (*bb_uds_retarget_p)(int, const int64_t *);

typedef int (*load_fn)(int, bb_busload *);
typedef int (*diag_fn)(int, bb_diagnostics *);
static load_fn bb_bus_load_p;
static diag_fn bb_bus_diagnostics_p;
static int (*bb_bus_error_counters_p)(int, int *, int *);
static int_int_fn bb_bus_watch_p, bb_bus_latest_clear_p;
static int (*bb_bus_latest_p)(int, uint32_t, int, bb_frame *);

/* J1939 on a row's frames */
static int (*bb_j1939_attach_p)(int, int, int);
static int (*bb_j1939_take_message_p)(int, bb_j1939_message *, double *, uint8_t *, int);
static int (*bb_j1939_address_count_p)(int);
static int (*bb_j1939_address_info_p)(int, int, bb_j1939_address *);
static int (*bb_j1939_function_name_p)(int, char *, int);
static int (*bb_nm_attach_p)(int, int);
static int (*bb_nm_attach_range_p)(int, int, int64_t, int64_t, int, int);
static int (*bb_nm_read_view_p)(int, bb_nm_view *);
static int (*bb_nm_node_info_p)(int, int, bb_nm_node *);

/* LIN */
static int (*bb_lin_count_p)(void);
static int (*bb_lin_info_p)(int, bb_lin_bus *);
static int (*bb_lin_text_p)(int, int, char *, int);
static int (*bb_lin_open_p)(int, const char *, int, const char *, int);
static int (*bb_lin_recv_p)(int, int, bb_lin_frame *);
static int (*bb_lin_decode_p)(int, const bb_lin_frame *, int *);
static int (*bb_lin_frame_name_p)(int, char *, int);
static int (*bb_lin_frame_id_p)(int, const char *);
static int (*bb_lin_signal_info_p)(int, int, bb_lin_signal *);
static int (*bb_lin_signal_text_p)(int, int, int, char *, int);
static int (*bb_lin_header_p)(int, int);
static int (*bb_lin_set_signal_p)(int, const char *, int, double, const uint8_t *, int);
static int (*bb_lin_schedule_p)(int, const char *);
static int (*bb_lin_read_status_p)(int, bb_lin_status *);
static int (*bb_lin_status_id_p)(int, int, bb_lin_id *);
static int (*bb_lin_status_text_p)(int, int, int, char *, int);
static int (*bb_lin_diagnostics_p)(int, bb_diagnostics *);
static int (*bb_lin_close_p)(int);
static int (*bb_uds_authenticate_p)(int, int, const uint8_t *, int);
static int (*bb_tester_seed_p)(const char *, uint8_t *, int);
static int (*bb_uds_session_p)(int, int, uint8_t *, int);

#define FAIL(step) do { fprintf(stderr, "FAIL %s: %s\n", step, bb_last_error_p()); return 1; } while (0)

/* hear n frames and send one, on a handle of this thread's own */
static int exchange(const char *who, int n) {
	int h = bb_bus_open_p("inproc:CAN1");
	if (h < 0) { fprintf(stderr, "FAIL %s open: %s\n", who, bb_last_error_p()); return 1; }
	bb_frame f;
	for (int i = 0; i < n; i++) {
		int64_t before = bb_now_ns_p();
		int rc = bb_bus_recv_p(h, 1000, &f);
		if (rc != 0) { fprintf(stderr, "FAIL %s recv %d: rc=%d %s\n", who, i, rc, bb_last_error_p()); return 1; }
		/* a software bus has no stamp: the frame carries its receipt, inside the call */
		if (f.t_ns < before || f.t_ns > bb_now_ns_p()) { fprintf(stderr, "FAIL %s recv %d: t_ns outside the call\n", who, i); return 1; }
	}
	memset(&f, 0, sizeof f);
	f.id = 0x123; f.len = 3; f.data[0] = 1; f.data[1] = 2; f.data[2] = 3;
	if (bb_bus_send_p(h, &f) != 0) { fprintf(stderr, "FAIL %s send: %s\n", who, bb_last_error_p()); return 1; }
	if (bb_bus_health_p(h) != BB_HEALTH_UNKNOWN) { fprintf(stderr, "FAIL %s health: a software bus has no ladder\n", who); return 1; }
	bb_busload load;
	bb_diagnostics diag;
	if (bb_bus_load_p(h, &load) != 0 || load.frames != (uint64_t)n + 1) { fprintf(stderr, "FAIL %s load: %s\n", who, bb_last_error_p()); return 1; }
	if (bb_bus_diagnostics_p(h, &diag) != 0) { fprintf(stderr, "FAIL %s diagnostics: %s\n", who, bb_last_error_p()); return 1; }
	int tec = -1, rec = -1;
	if (bb_bus_error_counters_p(h, &tec, &rec) != BB_NONE) { fprintf(stderr, "FAIL %s error counters: a software bus has none\n", who); return 1; }
	if (bb_bus_close_p(h) != 0) { fprintf(stderr, "FAIL %s close: %s\n", who, bb_last_error_p()); return 1; }
	if (bb_bus_recv_p(h, 0, &f) != BB_ERR_HANDLE) { fprintf(stderr, "FAIL %s: a closed handle must refuse\n", who); return 1; }
	printf("ok   %s: %d frames heard, one sent\n", who, n);
	return 0;
}

/* the row's message called `name`, by its index; -1 when there is none */
static int message_named(int row, const char *name) {
	char buf[256];
	int n = bb_message_count_p(row);
	for (int m = 0; m < n; m++) {
		int len = bb_message_name_p(row, m, buf, sizeof buf);
		if (len >= 0 && len < (int)sizeof buf && strcmp(buf, name) == 0) return m;
	}
	return -1;
}

static int signal_named(int row, int m, const char *name) {
	char buf[256];
	bb_message mi;
	if (bb_message_info_p(row, m, &mi) != 0) return -1;
	for (int s = 0; s < mi.signals; s++) {
		int len = bb_signal_name_p(row, m, s, buf, sizeof buf);
		if (len >= 0 && len < (int)sizeof buf && strcmp(buf, name) == 0) return s;
	}
	return -1;
}

/* bb_bus_latest, and its clear, asked again while the reader is behind (BB_ERR_TIMEOUT, each ask
   100 ms at most): a second at most, as Python's latest asks */
static int latest_settled(int h, uint32_t id, int ext, bb_frame *f) {
	int rc = BB_ERR_TIMEOUT;
	for (int i = 0; i < 10 && rc == BB_ERR_TIMEOUT; i++) rc = bb_bus_latest_p(h, id, ext, f);
	return rc;
}

static int latest_clear_settled(int h) {
	int rc = BB_ERR_TIMEOUT;
	for (int i = 0; i < 10 && rc == BB_ERR_TIMEOUT; i++) rc = bb_bus_latest_clear_p(h);
	return rc;
}

/* the newest frame per id on a watched handle, current though nothing reads it */
static int newest_steps(void) {
	int a = bb_bus_open_p("inproc:SMOKE_NEWEST"), b = bb_bus_open_p("inproc:SMOKE_NEWEST");
	bb_frame f;
	if (a < 0 || b < 0) FAIL("newest open");
	if (bb_bus_latest_p(a, 0x321, -1, &f) != BB_ERR_STATE) { fprintf(stderr, "FAIL latest on a handle not watched must refuse\n"); return 1; }
	if (bb_bus_watch_p(a) != 0 || bb_bus_watch_p(a) != 0) FAIL("watch, twice");
	if (latest_settled(a, 0x321, -1, &f) != BB_NONE) { fprintf(stderr, "FAIL latest before the first frame: %s\n", bb_last_error_p()); return 1; }
	for (int i = 1; i <= 3; i++) {
		memset(&f, 0, sizeof f);
		f.id = 0x321; f.len = 1; f.data[0] = (uint8_t)i;
		if (bb_bus_send_p(b, &f) != 0) FAIL("newest send");
	}
	memset(&f, 0, sizeof f);
	f.id = 0x322; f.len = 1; f.data[0] = 9;
	if (bb_bus_send_p(a, &f) != 0) FAIL("newest own send");
	if (latest_settled(a, 0x321, 0, &f) != 0 || f.data[0] != 3 || f.ext || f.t_ns <= 0 || f.t_ns > bb_now_ns_p()) {
		fprintf(stderr, "FAIL latest is the newest frame sent before the call: %s\n", bb_last_error_p()); return 1;
	}
	if (latest_settled(a, 0x322, -1, &f) != BB_NONE) { fprintf(stderr, "FAIL what the handle sent is not kept\n"); return 1; }
	if (latest_settled(a, 0x321, 2, &f) != BB_ERR) { fprintf(stderr, "FAIL ext 2 must refuse\n"); return 1; }
	bb_frame q;
	if (bb_bus_recv_p(a, 0, &q) != 0 || q.data[0] != 1) { fprintf(stderr, "FAIL latest reads nothing off the handle\n"); return 1; }
	if (latest_clear_settled(a) != 0 || latest_settled(a, 0x321, -1, &f) != BB_NONE) FAIL("latest clear");
	if (bb_bus_close_p(a) != 0 || bb_bus_close_p(b) != 0) FAIL("newest close");
	printf("ok   newest frame: current without a read, own sends left out\n");
	return 0;
}

#define CHECK(cond, ...) do { if (!(cond)) { fprintf(stderr, "FAIL " __VA_ARGS__); fprintf(stderr, " (%s)\n", bb_last_error_p()); return 1; } } while (0)

/* CAN1's database, dbc/blobly_net.dbc: Powertrain is 0x100, 8 bytes, EngineSpeed 0|16 at 0.25 rpm,
 * Gear 43|4 with a value table (3 "Third") */
static int dbc_steps(int row) {
	int pt = message_named(row, "Powertrain");
	CHECK(pt >= 0, "no Powertrain in CAN1's database");
	bb_message mi;
	CHECK(bb_message_info_p(row, pt, &mi) == 0 && mi.id == 0x100 && !mi.ext && mi.dlc == 8 && mi.signals == 6 && !mi.j1939,
		"Powertrain's info: id 0x%X dlc %d signals %d", mi.id, mi.dlc, mi.signals);
	CHECK(mi.cycle_ms == 100 && mi.repetitions == 0 && mi.send_type == BB_SEND_UNSTATED,
		"Powertrain's send attributes: cycle %d send type %d", mi.cycle_ms, mi.send_type);
	char cut[4];
	CHECK(bb_message_name_p(row, pt, cut, sizeof cut) == 10 && strcmp(cut, "Pow") == 0, "a cut name answers its whole length");
	CHECK(bb_message_name_p(row, pt, NULL, 0) == 10, "cap 0 asks for the length alone");
	int es = signal_named(row, pt, "EngineSpeed"), gear = signal_named(row, pt, "Gear");
	CHECK(es >= 0 && gear >= 0, "Powertrain's signals");
	bb_signal si;
	char unit[16];
	CHECK(bb_signal_info_p(row, pt, es, &si) == 0 && si.start_bit == 0 && si.length == 16 && si.factor == 0.25
		&& !si.big_endian && !si.is_signed && si.labels == 0 && si.maximum == 16383.75 && !si.has_start
		&& si.start_raw == 0 && si.send_type == BB_SIG_SEND_UNSTATED && !si.send_repeats && !si.sends_message,
		"EngineSpeed's info");
	CHECK(bb_signal_unit_p(row, pt, es, unit, sizeof unit) == 3 && strcmp(unit, "rpm") == 0, "EngineSpeed's unit: %s", unit);
	CHECK(bb_signal_info_p(row, pt, gear, &si) == 0 && si.labels == 7, "Gear's value table: %d labels", si.labels);
	char label[32];
	double value = -1;
	uint64_t raw = 99;
	CHECK(bb_signal_label_p(row, pt, gear, 3, &raw, &value, label, sizeof label) == 5 && strcmp(label, "Third") == 0
		&& raw == 3 && value == 3, "Gear's label 3: %s = %g", label, value);
	CHECK(bb_signal_label_p(row, pt, gear, 3, NULL, NULL, NULL, 0) == 5, "a label's length alone");
	CHECK(bb_signal_label_p(row, pt, gear, 7, &raw, &value, label, sizeof label) == BB_ERR, "a label past the table must refuse");

	/* encode as bus.send_message does: the named signals set, every other at raw 0 */
	const char *names[] = {"EngineSpeed", "Gear"};
	const double values[] = {1500, 3};
	bb_frame f;
	memset(&f, 0xAA, sizeof f);
	CHECK(bb_encode_p(row, pt, 2, names, values, &f) == 0, "encode");
	const uint8_t want[8] = {0x70, 0x17, 0, 0, 0, 0x18, 0, 0}; /* 1500 / 0.25 = 0x1770; 3 << 43 */
	CHECK(f.id == 0x100 && f.len == 8 && !f.ext && !f.fd && !f.brs && memcmp(f.data, want, 8) == 0 && f.data[8] == 0,
		"Powertrain encoded as %02X %02X .. %02X", f.data[0], f.data[1], f.data[5]);
	const char *bad[] = {"Nope"};
	CHECK(bb_encode_p(row, pt, 1, bad, values, &f) == BB_ERR && strstr(bb_last_error_p(), "unknown signal \"Nope\" in Powertrain"),
		"an unknown signal must refuse by name");
	/* sim-demo declares no E2E: a stamp leaves the frame as encoded, and a short one is refused */
	bb_encode_p(row, pt, 2, names, values, &f);
	CHECK(bb_e2e_stamp_p(row, pt, &f) == BB_NONE && memcmp(f.data, want, 8) == 0, "Powertrain declares no E2E to stamp");
	f.len = 4;
	CHECK(bb_e2e_stamp_p(row, pt, &f) == BB_ERR && strstr(bb_last_error_p(), "shorter than Powertrain"), "a short frame must refuse");

	/* decode it back: the message, each signal's physical value, every one carried */
	bb_encode_p(row, pt, 2, names, values, &f);
	int m = -1;
	double got[16];
	uint8_t on[16];
	CHECK(bb_decode_p(row, &f, &m, got, on, 16) == 0 && m == pt && got[es] == 1500 && got[gear] == 3 && on[es] && on[gear],
		"decode: message %d, EngineSpeed %g, Gear %g", m, got[es], got[gear]);
	m = -1;
	CHECK(bb_decode_p(row, &f, &m, got, on, 2) == BB_ERR && m == pt, "arrays too short must refuse, naming the message");
	bb_frame other = {.id = 0x7FF, .len = 1};
	CHECK(bb_decode_p(row, &other, &m, got, on, 16) == BB_NONE, "a frame of no message is BB_NONE");
	bb_frame remote = {.id = 0x100, .len = 8, .rtr = 1};
	CHECK(bb_decode_p(row, &remote, &m, got, on, 16) == BB_NONE, "a remote frame carries nothing to decode");

	/* what the simulated SUT sends decodes too */
	int h = bb_bus_open_p("inproc:CAN1");
	CHECK(h >= 0, "open for decode");
	CHECK(bb_e2e_attach_p(h, row) == 0, "sim-demo's CAN1 has no message with E2E to judge");
	int decoded = 0;
	for (int i = 0; i < 20 && !decoded; i++) {
		CHECK(bb_bus_recv_p(h, 1000, &f) == 0 && f.e2e == BB_E2E_NONE, "recv for decode");
		decoded = bb_decode_p(row, &f, &m, got, on, 16) == 0;
	}
	bb_bus_close_p(h);
	CHECK(decoded, "nothing the simulation sent decoded");
	printf("ok   CAN1's database: Powertrain listed, encoded, decoded; a frame the simulation sent decoded\n");
	return 0;
}

/* J1939 on CAN1, whose row says nothing of it: a BAM another handle sends rejoined once asked, and
 * an address claim in the directory; the structs' layout as bb.h states it */
static int j1939_steps(int row) {
	int h = bb_bus_open_p("inproc:CAN1"), peer = bb_bus_open_p("inproc:CAN1");
	CHECK(h >= 0 && peer >= 0, "open for J1939");
	CHECK(bb_j1939_attach_p(h, row, 0) == 0, "CAN1 does not say J1939: nothing attached unasked");
	CHECK(bb_j1939_attach_p(h, row, 1) == 1, "asked, it listens");
	bb_frame f = {.id = 0x1CECFF21, .len = 8, .ext = 1, .data = {32, 20, 0, 3, 0xFF, 0x10, 0xFF, 0x00}};
	CHECK(bb_bus_send_p(peer, &f) == 0, "send the BAM");
	for (int seq = 1; seq <= 3; seq++) {
		f.id = 0x1CEBFF21;
		f.data[0] = (uint8_t)seq;
		for (int k = 1; k < 8; k++) f.data[k] = (seq - 1) * 7 + k - 1 < 20 ? (uint8_t)((seq - 1) * 7 + k - 1) : 0xFF;
		CHECK(bb_bus_send_p(peer, &f) == 0, "send packet %d", seq);
	}
	uint64_t raw = 7 | (uint64_t)1 << 63; /* identity 7, the Engine function (0) */
	f.id = 0x18EEFF00;
	for (int k = 0; k < 8; k++) f.data[k] = (uint8_t)(raw >> (8 * k));
	CHECK(bb_bus_send_p(peer, &f) == 0, "send the claim");
	static bb_j1939_message m;
	double v[1];
	uint8_t on[1];
	int got = BB_NONE;
	for (int i = 0; i < 500 && got == BB_NONE; i++) { /* the simulated ECUs talk on CAN1 too */
		CHECK(bb_bus_recv_p(h, 1000, &f) == 0, "recv for J1939");
		got = bb_j1939_take_message_p(h, &m, v, on, 1);
	}
	CHECK(got == 0 && m.pgn == 0xFF10 && m.sa == 0x21 && m.da == 0xFF && m.bam && m.len == 20 && m.data[19] == 19
		&& m.message == -1 && m.note[0] == 0 && m.t_start_ns <= m.t_end_ns, "the BAM rejoined: PGN 0x%X, %d bytes", m.pgn, m.len);
	for (int i = 0; i < 500 && bb_j1939_address_count_p(h) == 0; i++)
		CHECK(bb_bus_recv_p(h, 1000, &f) == 0, "recv for the claim");
	CHECK(bb_j1939_address_count_p(h) == 1, "the claim read");
	bb_j1939_address a;
	CHECK(bb_j1939_address_info_p(h, 0, &a) == 0 && a.sa == 0x00 && a.name == raw && a.identity == 7 && a.function == 0
		&& a.arbitrary_address_capable, "the directory holds SA 0x%02X", a.sa);
	char fname[64];
	CHECK(bb_j1939_function_name_p(0, fname, sizeof fname) == 6 && strcmp(fname, "Engine") == 0, "function 0 is the Engine");
	bb_bus_close_p(peer);
	bb_bus_close_p(h);
	printf("ok   J1939 on CAN1: a BAM rejoined, an address claim in the directory\n");
	return 0;
}

/* NM on CAN1, whose wire has no NM configuration: nothing attached unasked, a stated range read */
static int nm_steps(int row) {
	int h = bb_bus_open_p("inproc:CAN1"), peer = bb_bus_open_p("inproc:CAN1");
	CHECK(h >= 0 && peer >= 0, "open for NM");
	CHECK(bb_nm_attach_p(h, row) == 0, "CAN1 has no NM configuration: nothing attached");
	CHECK(bb_nm_attach_range_p(h, row, 0x600, 0x500, 0, 300) == BB_ERR, "a range upside down is refused");
	CHECK(bb_nm_attach_range_p(h, row, 0x500, 0x53F, 0, 300) == 1, "a stated range listens");
	bb_frame f = {.id = 0x511, .len = 8, .data = {0x11, 0x11}};
	CHECK(bb_bus_send_p(peer, &f) == 0, "send an NM frame");
	static bb_nm_view v;
	v.frames = 0;
	for (int i = 0; i < 500 && v.frames == 0; i++) {
		CHECK(bb_bus_recv_p(h, 1000, &f) == 0, "recv for NM");
		CHECK(bb_nm_read_view_p(h, &v) == 0, "the reading");
	}
	CHECK(v.state == BB_NM_AWAKE && v.nodes == 1 && v.keepers == 1 && v.woke == 0 && v.woke_active
		&& v.source == BB_NM_SCRIPT && v.timeout_ms == 300 && v.t_ns > 0, "awake, woken by its one node");
	static bb_nm_node n;
	CHECK(bb_nm_node_info_p(h, 0, &n) == 0 && n.nid == 0x11 && n.id == 0x511 && n.has_id && n.keeper == 0 && n.live
		&& n.cbv == 0x11 && !n.missing && !n.unknown && strcmp(n.name, "NID 0x11") == 0, "the node: %s", n.name);
	CHECK(bb_nm_node_info_p(h, 1, &n) == BB_ERR, "no second node");
	CHECK(bb_nm_attach_p(h, row) == 0 && bb_nm_read_view_p(h, &v) == 0 && v.nodes == 1,
		"a refused return to the wire's configuration keeps the stated range");
	bb_bus_close_p(peer);
	bb_bus_close_p(h);
	printf("ok   NM on CAN1: a stated range read, its node awake\n");
	return 0;
}

/* UDS on CAN1: sim-demo's SUT answers 0x7E0 / 0x7E8, its VIN 17 bytes (a multi-frame answer) */
static int uds_steps(int row) {
	bb_uds_target t;
	int64_t bad = -2;
	CHECK(bb_uds_open_p(row, &bad, NULL, &t) == BB_ERR && strstr(bb_last_error_p(), "not a CAN identifier"), "tx -2 must refuse");
	int u = bb_uds_open_p(row, NULL, NULL, &t);
	CHECK(u >= 0 && t.tx == 0x7E0 && t.rx == 0x7E8 && !t.ext, "open on the default ids");
	uint8_t cut[4], vin[32];
	CHECK(bb_uds_read_did_p(u, 0xF190, cut, sizeof cut) == 17 && memcmp(cut, "BLOB", 4) == 0, "a VIN cut at the buffer answers its whole length");
	CHECK(bb_uds_data_p(u, vin, sizeof vin) == 17 && memcmp(vin, "BLOBLYNETV0SUT001", 17) == 0, "bb_uds_data copies it again, whole");
	CHECK(bb_uds_read_did_p(u, 0xABCD, vin, sizeof vin) == BB_ERR_NEGATIVE, "an unknown DID is a negative response");
	uint8_t nrc = 0;
	CHECK(bb_last_nrc_p(&nrc) == 0 && nrc == 0x31, "the thread's last NRC is 0x31");
	CHECK(bb_uds_data_p(u, vin, sizeof vin) == 0, "a failed call holds no bytes of an earlier one");
	bb_uds_exchange x;
	uint8_t req[8], ans[8];
	CHECK(bb_uds_last_p(u, &x, req, sizeof req, ans, sizeof ans) == 0 && x.negative && x.nrc == 0x31 && x.sent
		&& x.request_len == 3 && x.answer_len == 3 && ans[0] == 0x7F && req[0] == 0x22, "the last exchange names NRC 0x31");
	CHECK(bb_uds_read_did_p(u, 0x10000, vin, sizeof vin) == BB_ERR, "a DID past 16 bits must refuse");
	/* a buffer bb.h does not allow is refused BEFORE the request goes out */
	CHECK(bb_uds_read_did_p(u, 0xF190, NULL, 4) == BB_ERR, "a NULL buffer of 4 bytes must refuse");
	CHECK(bb_uds_last_p(u, &x, req, sizeof req, ans, sizeof ans) == 0 && x.nrc == 0x31, "a refused call sent nothing");
	/* the fault memory as a model: SUT's two DTCs, the first P1234-56, confirmed and failing */
	bb_dtc d;
	char name[16];
	CHECK(bb_uds_supported_dtcs_p(u) == 2 && bb_uds_dtc_p(u, 0, &d) == 0 && d.code == 0x123456 && d.status == 0x09,
		"0x19 0A: two DTCs, the first 0x123456 status 0x09");
	CHECK(bb_dtc_name_p((int)d.code, name, sizeof name) == 8 && strcmp(name, "P1234-56") == 0, "its display name: %s", name);
	CHECK(bb_uds_dtc_p(u, 2, &d) == BB_ERR, "a DTC past the answer must refuse");
	CHECK(bb_uds_close_p(u) == 0 && bb_uds_close_p(u) == BB_ERR_HANDLE, "a closed UDS handle is gone");
	/* a width stated: 29-bit on the default ids, which bb_uds_open opens 11-bit; 11-bit refusing an
	   id past 0x7FF; a code that is no width refused */
	int64_t wide = 0x18DAF110;
	CHECK(bb_uds_open_ext_p(row, NULL, NULL, 2, &t) == BB_ERR && strstr(bb_last_error_p(), "ext 2"), "ext 2 must refuse");
	CHECK(bb_uds_open_ext_p(row, NULL, &wide, 0, &t) == BB_ERR && strstr(bb_last_error_p(), "ext = false"),
		"an 11-bit width on a 29-bit id must refuse: %s", bb_last_error_p());
	u = bb_uds_open_ext_p(row, NULL, NULL, 1, &t);
	CHECK(u >= 0 && t.tx == 0x7E0 && t.rx == 0x7E8 && t.ext, "a stated 29-bit width opens 29-bit on 0x7E0 / 0x7E8");
	CHECK(bb_uds_close_p(u) == 0, "close the 29-bit handle");
	u = bb_uds_open_ext_p(row, NULL, NULL, -1, &t);
	CHECK(u >= 0 && t.tx == 0x7E0 && !t.ext && bb_uds_close_p(u) == 0, "ext -1 opens as bb_uds_open");
	printf("ok   UDS on CAN1: the VIN read, a negative response typed with its NRC, the DTCs, a stated width\n");
	return 0;
}

/* UDS over sim-demo's DoIP1, from tester 0x0E80 to its entity at 0x1000, and the entity asked who
 * it is */
static int doip_steps(int doip) {
	bb_uds_target t;
	int64_t id = 0x7E0;
	CHECK(bb_uds_open_p(doip, &id, NULL, &t) == BB_ERR && strstr(bb_last_error_p(), "DoIP addressing"), "CAN ids on a DoIP row must refuse");
	CHECK(bb_uds_open_ext_p(doip, NULL, NULL, 1, &t) == BB_ERR && strstr(bb_last_error_p(), "drop ext"), "a width on a DoIP row must refuse");
	int u = bb_uds_open_p(doip, NULL, NULL, &t);
	CHECK(u >= 0 && t.tx == 0x0E80 && t.rx == 0x1000, "open on the row's logical addresses");
	CHECK(bb_uds_open_p(doip, NULL, NULL, &t) == BB_ERR, "a second handle on the row's connection must refuse");
	uint8_t vin[32];
	CHECK(bb_uds_read_did_p(u, 0xF190, vin, sizeof vin) == 17 && memcmp(vin, "BLOBLYNETV0SUT001", 17) == 0, "the VIN over DoIP");
	CHECK(bb_uds_close_p(u) == 0, "close the DoIP handle");
	bb_doip_announcement a;
	char host[64];
	int port = 0;
	CHECK(bb_doip_endpoint_p(doip, host, sizeof host, &port) > 0 && port > 0, "the run's DoIP1 endpoint");
	CHECK(bb_doip_discover_p(host, port, 1200, &a) == 0 && strcmp(a.vin, "BLOBLYNETV0SUT001") == 0 && a.logical_address == 0x1000,
		"discover: %s 0x%04X", a.vin, a.logical_address);
	printf("ok   UDS over DoIP1: the VIN read; discovered %s at 0x%04X from %s\n", a.vin, a.logical_address, a.source);
	return 0;
}

/* raw ISO-TP on CAN1 (sim-demo's SUT answers 0x7E0 / 0x7E8), a UDS handle's timing, and a DoIP
 * handle moved to another target (sim-demo's entity routes to none: it refuses one) and back */
static int isotp_steps(int row, int doip) {
	bb_uds_target t;
	CHECK(bb_isotp_open_p(doip, 0x7E0, 0x7E8, &t) == BB_ERR && strstr(bb_last_error_p(), "carries no ISO-TP"), "raw ISO-TP on a DoIP row must refuse");
	int h = bb_isotp_open_p(row, 0x7E0, 0x7E8, &t);
	CHECK(h >= 0 && t.tx == 0x7E0 && t.rx == 0x7E8 && !t.ext, "open raw ISO-TP on CAN1");
	uint8_t msg[64];
	CHECK(bb_isotp_send_p(h, (const uint8_t *)"\x22\xF1\x90", 3) == 0, "send 22 F1 90");
	CHECK(bb_isotp_recv_p(h, 1000, msg, sizeof msg) == 20 && msg[0] == 0x62 && memcmp(msg + 3, "BLOBLYNETV0SUT001", 17) == 0,
		"the VIN answer, reassembled");
	CHECK(bb_isotp_send_p(h, (const uint8_t *)"\x22\xF1", 2) == 0 && bb_isotp_recv_p(h, 1000, msg, sizeof msg) == 3
		&& msg[0] == 0x7F && msg[2] == 0x13, "a malformed request answered 7F 22 13");
	CHECK(bb_isotp_recv_p(h, 50, msg, sizeof msg) == BB_ERR_TIMEOUT, "nothing more is a timeout");
	CHECK(bb_isotp_send_p(h, msg, 0) == BB_ERR && bb_isotp_recv_p(h, -1, msg, sizeof msg) == BB_ERR, "an empty message and a negative wait refused");
	CHECK(bb_isotp_close_p(h) == 0 && bb_isotp_close_p(h) == BB_ERR_HANDLE, "a closed ISO-TP handle is gone");

	CHECK(bb_uds_check_wait_p(BB_WAIT_MARGIN, 0) == 0 && bb_uds_check_wait_p(BB_WAIT_PENDING_BUDGET, 0) == BB_ERR,
		"a wait checked of no handle");
	int64_t tx = 0x6F0, rx = 0x6F8;  /* nothing answers there */
	int u = bb_uds_open_p(row, &tx, &rx, &t);
	bb_uds_timing tm;
	CHECK(u >= 0 && bb_uds_get_timing_p(u, &tm) == 0 && tm.timeout_ms == 1000 && tm.p2_star_ms == 5000 && tm.margin_ms == 1000
		&& tm.pending_budget_ms == 120000, "the default timing");
	CHECK(bb_uds_set_wait_p(u, BB_WAIT_TIMEOUT, 0) == BB_ERR && bb_uds_set_wait_p(u, 4, 100) == BB_ERR,
		"a first wait of 0 ms, and a wait bb.h does not name, must refuse");
	CHECK(bb_uds_set_wait_p(u, BB_WAIT_TIMEOUT, 100) == 0 && bb_uds_get_timing_p(u, &tm) == 0 && tm.timeout_ms == 100
		&& tm.margin_ms == 1000, "a first wait of 100 ms, the others kept");
	int64_t t0 = bb_now_ns_p();
	CHECK(bb_uds_tester_present_p(u) == BB_ERR_TIMEOUT && bb_now_ns_p() - t0 < 600000000LL, "nobody answers within the 100 ms");
	int64_t node = 0x2000;
	CHECK(bb_uds_retarget_p(u, &node) == BB_ERR, "a CAN handle has no target to move");
	CHECK(bb_uds_close_p(u) == 0, "close the CAN handle");

	u = bb_uds_open_p(doip, NULL, NULL, &t);
	CHECK(u >= 0 && bb_uds_retarget_p(u, &node) == 0, "retarget the DoIP handle");
	CHECK(bb_uds_read_did_p(u, 0xF190, msg, sizeof msg) == BB_ERR_CARRIER && strstr(bb_last_error_p(), "negative ack"),
		"an entity with nothing behind it refuses the target");
	int64_t past16 = 0x10000;  /* not `far`: windows.h defines that away */
	CHECK(bb_uds_retarget_p(u, &past16) == BB_ERR && bb_uds_retarget_p(u, NULL) == 0, "past 16 bits refused; back to the row's address");
	CHECK(bb_uds_read_did_p(u, 0xF190, msg, sizeof msg) == 17, "the VIN again");
	CHECK(bb_uds_close_p(u) == 0, "close the DoIP handle");
	printf("ok   raw ISO-TP on CAN1, a UDS handle's timing, a DoIP handle retargeted and back\n");
	return 0;
}

/* faults on CAN1's simulated ECUs, refused by name where they could not take effect, and E2E
 * Profile 1 on blobly_emb overspeed's BrakeStatus layout (blobly/sim/e2e_p01_test.v's vectors) */
static int fault_steps(int row, int doip) {
	CHECK(bb_sim_fault_p(doip, "SUT", "Powertrain", "drop", 0, NULL) == BB_ERR && strstr(bb_last_error_p(), "DoIP channel"),
		"a fault on a DoIP row must refuse by name");
	CHECK(bb_sim_fault_p(row, "SUT", "Powertrain", "bad_crc", 0, NULL) == BB_ERR && strstr(bb_last_error_p(), "no configured checksum"),
		"bad_crc where nothing is protected must refuse");
	CHECK(bb_sim_fault_p(row, "SUT", "Powertrain", "drop", 500, NULL) == 0, "drop Powertrain");
	CHECK(bb_sim_fault_p(row, "SUT", "Powertrain", "clear", 0, "") == 0 && bb_sim_clear_faults_p() == 0, "clear");
	uint8_t f[6] = {0xE8, 0x03, 0x5A, 0x00, 0x00, 0x03};
	CHECK(bb_e2e_p01_crc_p(f, 6, 0x1244, 4, 5, NULL) == 0xCF && bb_e2e_p01_crc_p(f, 6, 0x1244, 4, 5, "alt") == 0x78,
		"the Profile 1 CRC of counter 3");
	f[5] = 0xA0;
	CHECK(bb_e2e_p01_protect_p(f, 6, 0x1244, 4, 5, 3, "") == 0 && f[5] == 0xA3 && f[4] == bb_e2e_p01_crc_p(f, 6, 0x1244, 4, 5, ""),
		"protect writes the counter's nibble and stamps the CRC");
	CHECK(bb_e2e_p01_protect_p(f, 6, 0x1244, 4, 5, 15, "") == BB_ERR && strstr(bb_last_error_p(), "0..14"), "counter 15 must refuse");
	uint8_t g[8] = {0x00, 0x00, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55};
	CHECK(bb_e2e_p05_protect_p(g, 8, 0x1234, 1, 0) == 0 && g[0] == 0xF2 && g[1] == 0x4F && g[2] == 1
		&& bb_e2e_p05_crc_p(g, 8, 0x1234, 0) == 0x4FF2, "the Profile 5 CRC of counter 1, low byte first");
	CHECK(bb_e2e_p05_protect_p(g, 8, 0x1234, 256, 0) == BB_ERR && strstr(bb_last_error_p(), "0..255"), "counter 256 must refuse");
	printf("ok   faults armed and refused by name; E2E Profiles 1 and 5 are the reference\n");
	return 0;
}

/* sim-demo's generators: a manual one fired with a value set, its cycle started and stopped, a
 * cyclic one's cycle changed, and the refusals typed */
/* the system model: sim-demo has no system.toml, so a started run names no nodes; a stopped one
 * none at all */
static int node_steps(void) {
	char path[64];
	if (bb_system_path_p(path, sizeof path) != 0 || path[0] != 0) { fprintf(stderr, "FAIL sim-demo has no system.toml: %s\n", bb_last_error_p()); return 1; }
	if (bb_node_count_p() != 0) { fprintf(stderr, "FAIL nodes without a system.toml\n"); return 1; }
	bb_node node;
	if (bb_node_info_p(0, &node) != BB_ERR) { fprintf(stderr, "FAIL a node past the end\n"); return 1; }
	printf("ok   no system.toml: no nodes\n");
	return 0;
}

static int gen_steps(void) {
	CHECK(bb_gen_count_p() == 4, "sim-demo writes four generators");
	int hb = bb_gen_find_p("CAN1/Heartbeat pulse");
	CHECK(hb >= 0, "find a generator by channel and name");
	char msg[32];
	CHECK(bb_gen_text_p(hb, BB_GEN_MESSAGE, msg, sizeof msg) == 9 && strcmp(msg, "Heartbeat") == 0, "its message");
	CHECK(bb_gen_set_p(hb, "Counter", 42) == 0 && bb_gen_fire_p(hb, 0, 0) == 0, "set and fire");
	int64_t run;
	CHECK(bb_gen_run_p(&run) == 0 && bb_gen_fire_p(hb, run, 0) == 0 && bb_gen_fire_p(hb, run + 1, 0) == BB_ERR_STATE,
		"a fire names its run, and another run's is refused");
	bb_wave w = {.kind = "counter", .step = 1, .modulo = 256};
	CHECK(bb_gen_source_p(hb, "Counter", &w) == 0 && bb_gen_start_p(hb, 20) == 0, "a source, then a cycle");
	bb_generator g;
	CHECK(bb_gen_info_p(hb, &g) == 0 && g.running && g.cycle_ms == 20 && g.id == 0x700 && g.sent >= 1
		&& g.skipped >= 0, "its state");
	CHECK(bb_gen_stop_p(hb) == 0 && bb_gen_info_p(hb, &g) == 0 && !g.running, "stop");
	int wake = bb_gen_find_p("Cyclic wake (0x123)");
	CHECK(wake >= 0 && bb_gen_cycle_p(wake, 250) == 0, "a cyclic generator's cycle");
	CHECK(bb_gen_cycle_p(wake, 0) == BB_ERR && strstr(bb_last_error_p(), "a cycle is 1"), "cycle 0 must refuse");
	CHECK(bb_gen_set_p(wake, "Counter", 1) == BB_ERR && strstr(bb_last_error_p(), "raw frame"), "a raw frame has no signals");
	CHECK(bb_gen_find_p("nope") == BB_ERR, "an unknown generator must refuse");
	int list = bb_gen_signals_p(hb);
	bb_gen_signal sig;
	char name[32], kind[16];
	CHECK(list >= 0 && bb_listing_count_p(list) == 1 && bb_gen_signal_info_p(list, 0, &sig) == 0
		&& sig.sourced && sig.source.modulo == 256 && sig.reads == ((1 << 8) | (1 << 9) | (1 << 10))
		&& bb_gen_signal_text_p(list, 0, BB_GEN_SIGNAL_NAME, name, sizeof name) == 7 && strcmp(name, "Counter") == 0
		&& bb_gen_signal_text_p(list, 0, BB_GEN_SIGNAL_KIND, kind, sizeof kind) == 7 && strcmp(kind, "counter") == 0,
		"its signals read back");
	CHECK(bb_listing_free_p(list) == 0 && bb_gen_unset_p(hb, "Counter") == 0 && bb_gen_info_p(hb, &g) == 0
		&& !g.applied, "a signal unset, not yet on the wire");
	uint8_t data[8];
	const uint8_t two[2] = {2, 0};
	CHECK(bb_gen_data_p(wake, data, sizeof data) == 4 && data[0] == 0xDE && bb_gen_set_data_p(wake, two, 2) == 0
		&& bb_gen_data_p(wake, data, sizeof data) == 2 && data[0] == 2, "a raw payload read and set");
	CHECK(bb_gen_set_data_p(hb, two, 2) == BB_ERR && strstr(bb_last_error_p(), "set its signals"),
		"a message generator takes no payload");
	printf("ok   generators fired, cycled and refused by name\n");
	return 0;
}

/* a frame's stated format (bb_frame.format): what it states goes out, zero states nothing, and a
 * statement the frame contradicts is refused at the send; the struct's size is what it was */
static int format_steps(void) {
	CHECK(sizeof(bb_frame) == 88 && offsetof(bb_frame, format) == 75 && offsetof(bb_frame, t_ns) == 80,
		"bb_frame's layout: %zu bytes", sizeof(bb_frame));
	int tx = bb_bus_open_p("inproc:BB_SMOKE_FMT"), rx = bb_bus_open_p("inproc:BB_SMOKE_FMT");
	CHECK(tx >= 0 && rx >= 0, "open the format wire");
	bb_frame r;
	bb_frame fd = {.id = 0x321, .len = 2, .data = {1, 2}, .format = BB_FORMAT_FD_BRS};
	CHECK(bb_bus_send_p(tx, &fd) == 0 && bb_bus_recv_p(rx, 1000, &r) == 0 && r.id == 0x321 && r.fd && r.brs
		&& r.format == 0, "a frame stated FD_BRS arrives FD with BRS on a wire declaring nothing");
	bb_frame plain = {.id = 0x322, .len = 2};
	CHECK(bb_bus_send_p(tx, &plain) == 0 && bb_bus_recv_p(rx, 1000, &r) == 0 && r.id == 0x322 && !r.fd,
		"a zero format states nothing: classic on a classic wire");
	bb_frame wide = {.id = 0x323, .len = 9, .format = BB_FORMAT_CLASSIC};
	CHECK(bb_bus_send_p(tx, &wide) == BB_ERR && strstr(bb_last_error_p(), "at most 8 bytes"),
		"a classic frame of 9 bytes must refuse at the statement");
	bb_frame both = {.id = 0x324, .len = 1, .fd = 1, .format = BB_FORMAT_CLASSIC};
	CHECK(bb_bus_send_p(tx, &both) == BB_ERR && strstr(bb_last_error_p(), "stated classic"),
		"fd on a frame stated classic must refuse");
	bb_frame odd = {.id = 0x325, .len = 1, .format = 9};
	CHECK(bb_bus_send_p(tx, &odd) == BB_ERR && strstr(bb_last_error_p(), "enum bb_format"),
		"a format bb.h does not name must refuse");
	CHECK(bb_bus_recv_p(rx, 0, &r) == BB_NONE, "nothing refused reached the wire");
	bb_bus_close_p(tx);
	bb_bus_close_p(rx);
	printf("ok   a stated format goes out as stated, an unstated one as declared; contradictions refused\n");
	return 0;
}

/* a background sender on CAN1, heard by a bus handle of the host's own at its period */
static int cyclic_steps(int can1) {
	int h = bb_bus_open_p("inproc:CAN1");
	CHECK(h >= 0, "open a handle to hear the sender on");
	bb_frame f = {.id = 0x3A1, .len = 1, .data = {7}};
	int c = bb_cyclic_start_p(can1, &f, 10);
	CHECK(c >= 0, "start a background sender");
	int heard = 0;
	bb_frame r;
	int64_t until = bb_now_ns_p() + 200000000;
	while (bb_now_ns_p() < until) {
		if (bb_bus_recv_p(h, 20, &r) == 0 && r.id == 0x3A1 && r.data[0] == 7) heard++;
	}
	CHECK(heard >= 5, "heard %d frames at 10 ms in 200 ms", heard);
	uint8_t nine = 9;
	CHECK(bb_cyclic_data_p(c, &nine, 1) == 0, "update its payload");
	bb_cyclic_info i;
	CHECK(bb_cyclic_status_p(c, &i) == 0 && i.running && i.sent >= 5 && i.failed == 0 && i.period_ms == 10, "its state");
	CHECK(bb_cyclic_start_p(can1, &f, 0) == BB_ERR && strstr(bb_last_error_p(), "a period of 0 ms"), "period 0 must refuse");
	CHECK(bb_cyclic_stop_p(c) == 0 && bb_cyclic_status_p(c, &i) == 0 && !i.running && i.sent >= 5, "stop, its final state kept");
	CHECK(bb_cyclic_free_p(c) == 0 && bb_cyclic_stop_p(c) == BB_ERR_HANDLE, "freed, it is gone");
	bb_bus_close_p(h);
	printf("ok   a background sender heard at its period, and stopped\n");
	return 0;
}

/* samples/demo.log replayed onto CAN1 at 50x while CAN1 is recorded: every frame the replay sent
 * is in the file as ours */
static int replay_steps(int row, const char *project) {
	static char source[4096], out[4096];
	const char *slash = strrchr(project, '/'), *back = strrchr(project, '\\');
	if (back > slash) slash = back;
	if (slash) snprintf(source, sizeof source, "%.*s/../samples/demo.log", (int)(slash - project), project);
	else snprintf(source, sizeof source, "../samples/demo.log");
	const char *tmp = getenv("TMPDIR") ? getenv("TMPDIR") : getenv("TEMP") ? getenv("TEMP") : ".";
#ifdef _WIN32
	long pid = (long)GetCurrentProcessId();
#else
	long pid = (long)getpid();
#endif
	snprintf(out, sizeof out, "%s/bb_smoke_replay_%ld.log", tmp, pid);
	int rows[1] = {row};
	int rec = bb_record_start_p(rows, 1, out);
	CHECK(rec >= 0, "record start");
	bb_replay_opts o;
	CHECK(bb_replay_defaults_p(&o) == 0 && o.loop == -1 && o.source == NULL, "replay defaults");
	o.source = source;
	o.speed = 50;
	o.loop = 0;
	int r = bb_replay_start_p(rows, 1, &o);
	CHECK(r >= 0, "replay start");
	CHECK(bb_replay_wait_p(r, 5000) == 0, "replay runs out");
	bb_replay_info st;
	CHECK(bb_replay_stop_p(r, &st) == 0 && st.state == BB_REPLAY_FINISHED && st.sent == 60 && st.ended, "replay status");
	CHECK(bb_replay_status_p(r, &st) == 0 && st.ended && st.sent == 60, "a stopped replay's handle stays readable");
	bb_record_report c;
	CHECK(bb_record_stop_p(rec, &c) == 0 && c.ours >= 60 && c.frames == c.ours + c.theirs, "record report");
	remove(out);
	printf("ok   a replay of %lld frames recorded, %lld of %lld lines ours\n", (long long)st.sent, (long long)c.ours,
	       (long long)c.frames);
	return 0;
}

/* a flash of a simulated bootloader on CAN1, its milestones and progress through C callbacks */
static int notes, progress_calls, last_done;
static void on_note(void *ctx, const char *line) { (void)ctx; (void)line; notes++; }
static void on_progress(void *ctx, int32_t done, int32_t total) { (void)ctx; (void)total; progress_calls++; last_done = done; }
static int flash_steps(int row) {
	int sim = bb_boot_sim_p(row, NULL, NULL);
	CHECK(sim >= 0, "boot sim");
	bb_uds_target t;
	int u = bb_flash_open_p(row, NULL, NULL, &t);
	CHECK(u >= 0 && t.tx == 0x7B0 && t.rx == 0x7B8, "flash open on the bootloader's ids");
	bb_flash_opts o;
	CHECK(bb_flash_defaults_p(&o) == 0 && o.base == 0x08020000 && o.auth == 1, "flash defaults");
	o.note = on_note;
	o.progress = on_progress;
	static uint8_t image[3000];
	bb_flash_report r;
	CHECK(bb_flash_program_p(u, image, sizeof image, &o, &r) == 0 && r.auth == BB_FLASH_AUTHENTICATED && r.reset_acknowledged,
		"flash");
	CHECK(notes > 3 && progress_calls > 0 && last_done == r.blocks, "the callbacks: %d notes, %d progress", notes, progress_calls);
	bb_boot_report b;
	CHECK(bb_uds_close_p(u) == 0 && bb_boot_sim_stop_p(sim, &b) == 0 && b.verified && b.bytes == r.bytes, "boot sim report");
	printf("ok   flashed %d bytes in %d blocks; %d notes, %d progress calls\n", r.bytes, r.blocks, notes, progress_calls);
	return 0;
}

/* the next frame of `id` on LIN handle h, error-free, within ~2 s; 0 when none came */
static int lin_frame_of(int h, int id, bb_lin_frame *f) {
	for (int i = 0; i < 200; i++) {
		int rc = bb_lin_recv_p(h, 20, f);
		if (rc < 0) return 0;
		if (rc == 0 && f->id == id && f->event == BB_LIN_EVENT_FRAME && f->errs == 0) return 1;
	}
	return 0;
}

/* signal `name` of LIN handle h's last decode, by index; -1 when it holds none */
static int lin_signal_named(int h, int n, const char *name) {
	char buf[64];
	for (int k = 0; k < n; k++)
		if (bb_lin_signal_text_p(h, k, BB_LIN_SIGNAL_NAME, buf, sizeof buf) >= 0 && strcmp(buf, name) == 0) return k;
	return -1;
}

/* 0x29 Authentication: projects/auth-demo's node unlocks level 1 with ACR (Ed25519) — over its CAN
 * row and its DoIP row, the dev key by NULL, a wrong seed refused 0x58 */
static int auth_on(int row, const char *what) {
	bb_uds_target t;
	uint8_t buf[64];
	int u = bb_uds_open_p(row, NULL, NULL, &t);
	CHECK(u >= 0, "open %s", what);
	CHECK(bb_uds_session_p(u, 0x03, buf, sizeof buf) >= 0, "%s: extended session", what);
	CHECK(bb_uds_read_did_p(u, 0xF1B0, buf, sizeof buf) == BB_ERR_NEGATIVE, "%s: the gated DID before authenticating", what);
	CHECK(bb_uds_authenticate_p(u, 9, NULL, 0) == BB_ERR, "%s: level 9 must refuse", what);
	CHECK(bb_uds_authenticate_p(u, 1, NULL, 0) == 0, "%s: authenticate with the dev key", what);
	CHECK(bb_uds_read_did_p(u, 0xF1B0, buf, sizeof buf) == 14 && memcmp(buf, "SECRET-LEVEL-1", 14) == 0, "%s: the gated DID", what);
	uint8_t wrong[32], nrc = 0;
	memset(wrong, 0x11, sizeof wrong);
	CHECK(bb_uds_authenticate_p(u, 1, wrong, sizeof wrong) == BB_ERR_NEGATIVE && bb_last_nrc_p(&nrc) == 0 && nrc == 0x58,
		"%s: a wrong seed refused 0x58 (got 0x%02X)", what, nrc);
	CHECK(bb_uds_close_p(u) == 0, "close %s", what);
	return 0;
}

static int auth_steps(const char *sim_project) {
	static char dir[2048], project[4096];
	const char *slash = strrchr(sim_project, '/'), *back = strrchr(sim_project, '\\');
	if (back > slash) slash = back;
	snprintf(dir, sizeof dir, "%.*s", slash ? (int)(slash - sim_project) : 1, slash ? sim_project : ".");
	snprintf(project, sizeof project, "%s/auth-demo/auth-demo.blobnet", dir);
	uint8_t seed[32];
	CHECK(bb_tester_seed_p("reference", seed, sizeof seed) == 32 && seed[0] == 0x20 && seed[31] == 0x3F, "the dev tester seed by name");
	CHECK(bb_tester_seed_p("abc", seed, sizeof seed) == BB_ERR, "three hex characters must refuse");
	CHECK(bb_tester_seed_p("", seed, sizeof seed) == BB_ERR, "an empty key must refuse, not name the dev seed");
	CHECK(bb_tester_seed_p(NULL, seed, sizeof seed) == 32 && seed[0] == 0x20, "NULL is the dev tester seed");
	CHECK(bb_load_p(project) == 0, "load auth-demo");
	CHECK(bb_start_p() == 0, "start auth-demo");
	if (auth_on(0, "AUTH (CAN)") || auth_on(1, "AUTH_IP (DoIP)")) return 1;
	CHECK(bb_stop_p() == 0, "stop auth-demo");
	printf("ok   0x29 Authentication on auth-demo's node, over CAN and DoIP\n");
	return 0;
}

/* LIN: a bus of the host's own on an address with no project loaded, then projects/lin-demo's BODY
 * (master, simulating CEM, LSM and RSM on NormalTable): its frames decoded through
 * dbc/lin_demo.ldf, a signal LSM publishes changed, the bus's view, and a tap kept past its run */
static int lin_steps(const char *sim_project) {
	static char dir[2048], project[4096], ldf[4096];
	const char *slash = strrchr(sim_project, '/'), *back = strrchr(sim_project, '\\');
	if (back > slash) slash = back;
	snprintf(dir, sizeof dir, "%.*s", slash ? (int)(slash - sim_project) : 1, slash ? sim_project : ".");
	snprintf(project, sizeof project, "%s/lin-demo.blobnet", dir);
	snprintf(ldf, sizeof ldf, "%s/../dbc/lin_demo.ldf", dir);
	CHECK(bb_lin_count_p() == BB_ERR_STATE, "the LIN buses are the run's: none while stopped");

	/* a master of the host's own: a header nobody answers is read as no response */
	int own = bb_lin_open_p(-1, "inproc:BB_SMOKE_LIN", BB_LIN_ROLE_MASTER, ldf, 0);
	CHECK(own >= 0, "open a LIN master on an address");
	CHECK(bb_lin_open_p(-1, "inproc:BB_SMOKE_LIN", BB_LIN_ROLE_MASTER, NULL, 0) == BB_ERR, "a second master on one bus must refuse");
	CHECK(bb_lin_header_p(own, 0x01) == 0, "a header");
	bb_lin_frame f;
	int got = 0;
	for (int i = 0; i < 50 && !got; i++)
		got = bb_lin_recv_p(own, 20, &f) == 0 && f.id == 0x01 && (f.errs & BB_LIN_ERR_NO_RESPONSE) && f.origin == BB_LIN_ORIGIN_TX;
	CHECK(got, "the unanswered header read back as no response");
	CHECK(bb_lin_header_p(own, 64) == BB_ERR, "id 64 must refuse");
	CHECK(bb_lin_close_p(own) == 0 && bb_lin_recv_p(own, 0, &f) == BB_ERR_HANDLE, "closed, it is gone");

	CHECK(bb_load_p(project) == 0, "load lin-demo");
	CHECK(bb_start_p() == 0, "start lin-demo");
	CHECK(bb_lin_count_p() == 1, "lin-demo has one LIN bus");
	bb_lin_bus bus;
	char text[256];
	CHECK(bb_lin_info_p(0, &bus) == 0 && bus.role == BB_LIN_ROLE_MASTER && bus.baud == 19200, "BODY's info");
	CHECK(bb_lin_text_p(0, BB_LIN_TEXT_NAME, text, sizeof text) == 4 && strcmp(text, "BODY") == 0, "BODY's name");
	CHECK(bb_lin_text_p(0, BB_LIN_TEXT_ADDRESS, text, sizeof text) > 0 && strcmp(text, "inproc:body") == 0, "BODY's address");
	CHECK(bb_lin_info_p(1, &bus) == BB_ERR, "a LIN bus past the end must refuse");
	CHECK(bb_lin_open_p(0, NULL, BB_LIN_ROLE_MONITOR, NULL, 0) == BB_ERR, "a run's bus takes its role from the project");
	int h = bb_lin_open_p(0, NULL, BB_LIN_ROLE_PROJECT, NULL, 0);
	CHECK(h >= 0, "open a tap on BODY");

	/* CEM_Frm2 at its template: CabinTemp init 120 at 0.5 degC from -40, VehicleSpeed 0x0FA at 0.0625 */
	int n = -1;
	CHECK(lin_frame_of(h, 0x02, &f) && f.len == 3 && f.origin == BB_LIN_ORIGIN_TX_S, "CEM_Frm2 heard");
	CHECK(bb_lin_decode_p(h, &f, &n) == 0 && n == 2, "CEM_Frm2 decoded: %d signals", n);
	CHECK(bb_lin_frame_name_p(h, text, sizeof text) == 8 && strcmp(text, "CEM_Frm2") == 0, "its LDF name: %s", text);
	bb_lin_signal sig;
	int ct = lin_signal_named(h, n, "CabinTemp"), vs = lin_signal_named(h, n, "VehicleSpeed");
	CHECK(ct >= 0 && bb_lin_signal_info_p(h, ct, &sig) == 0 && sig.has_physical && sig.physical == 20 && sig.raw == 120, "CabinTemp");
	CHECK(bb_lin_signal_text_p(h, ct, BB_LIN_SIGNAL_UNIT, text, sizeof text) == 4 && strcmp(text, "degC") == 0, "CabinTemp's unit");
	CHECK(vs >= 0 && bb_lin_signal_info_p(h, vs, &sig) == 0 && sig.physical == 15.625, "VehicleSpeed");
	CHECK(bb_lin_frame_id_p(h, "LSM_Frm2") == 0x12 && bb_lin_frame_id_p(h, "Nope") == BB_ERR, "a frame's id by its LDF name");

	/* IntTest is logical: the text "passed" is raw 2, from LSM's next response */
	CHECK(bb_lin_set_signal_p(h, "IntTest", BB_LIN_VALUE_TEXT, 0, (const uint8_t *)"passed", 6) == 0, "set IntTest");
	int passed = 0;
	for (int i = 0; i < 10 && !passed; i++) {
		CHECK(lin_frame_of(h, 0x12, &f) && bb_lin_decode_p(h, &f, &n) == 0, "LSM_Frm2 heard");
		int k = lin_signal_named(h, n, "IntTest");
		passed = k >= 0 && bb_lin_signal_info_p(h, k, &sig) == 0 && sig.raw == 2
			&& bb_lin_signal_text_p(h, k, BB_LIN_SIGNAL_TEXT, text, sizeof text) == 6 && strcmp(text, "passed") == 0;
	}
	CHECK(passed, "LSM_Frm2 carries IntTest passed");
	CHECK(bb_lin_set_signal_p(h, "IntTest", BB_LIN_VALUE_RAW, 0.5, NULL, 0) == BB_ERR, "a raw value of 0.5 must refuse");
	CHECK(bb_lin_set_signal_p(h, "IntTest", BB_LIN_VALUE_NUMBER, 0, NULL, 0) == 0, "IntTest back to 0");
	CHECK(bb_lin_schedule_p(h, "NoTable") == BB_ERR, "an unknown schedule table must refuse");

	bb_lin_status st;
	bb_lin_id id;
	CHECK(bb_lin_read_status_p(h, &st) == 0 && st.role == BB_LIN_ROLE_MASTER && st.state == BB_LIN_STATE_ACTIVE
		&& st.frames > 0 && st.sched_running && st.sched_sent > 0, "BODY's status");
	CHECK(bb_lin_status_text_p(h, BB_LIN_STATUS_SCHEDULE, 0, text, sizeof text) > 0 && strcmp(text, "NormalTable") == 0, "its schedule");
	CHECK(bb_lin_status_id_p(h, 0, &id) == 0 && id.id == 0x01 && id.count > 0, "its first id row");
	CHECK(bb_lin_status_text_p(h, BB_LIN_STATUS_FRAME, 0, text, sizeof text) > 0 && strcmp(text, "CEM_Frm1") == 0, "that row's name");
	bb_diagnostics d;
	CHECK(bb_lin_diagnostics_p(h, &d) == 0 && d.dropped == 0, "its diagnostics");

	/* a tap kept past its run's stop answers BB_ERR_STATE */
	CHECK(bb_stop_p() == 0, "stop lin-demo");
	CHECK(bb_lin_recv_p(h, 0, &f) == BB_ERR_STATE, "a tap of a stopped run must refuse as BB_ERR_STATE");
	CHECK(bb_lin_close_p(h) == 0, "close the kept tap");
	printf("ok   LIN: a bus on an address with no project; lin-demo's BODY decoded through its LDF, a signal set\n");
	return 0;
}

static int can1_row = -1; /* CAN1's row, for the host thread's database read */

#ifndef _WIN32
#include <time.h>
/* blocks in an unbounded recv on a quiet wire until the main thread closes the handle */
static int quiet_handle;
static void *blocked_recv(void *arg) {
	(void)arg;
	static int rc;
	if (bb_thread_attach_p() != 0) { rc = 99; return &rc; }
	bb_frame f;
	rc = bb_bus_recv_p(quiet_handle, -1, &f);
	bb_thread_detach_p();
	return &rc;
}

/* waits in a UDS request nothing answers until the main thread cancels it */
static int pending_uds, pending_done;
static void *pending_request(void *arg) {
	(void)arg;
	static int rc;
	if (bb_thread_attach_p() != 0) { rc = 99; return &rc; }
	rc = bb_uds_tester_present_p(pending_uds);
	__atomic_store_n(&pending_done, 1, __ATOMIC_SEQ_CST);
	bb_thread_detach_p();
	return &rc;
}

/* A thread the host created: the V runtime's collector did not see it born. Short-lived handles
 * first, so that a COLLECTION happens on this thread (an unregistered thread collecting is
 * Boehm's "Collecting from unknown thread" abort: measured at 10 churns, 3 of 3 runs, and
 * survived at 5 — 200 is the margin) — then the exchange. */
static void *host_thread(void *arg) {
	(void)arg;
	static int rc;
	if (bb_thread_attach_p() != 0) { fprintf(stderr, "FAIL attach: %s\n", bb_last_error_p()); rc = 1; return &rc; }
	for (int i = 0; i < 200; i++) {
		int h = bb_bus_open_p("inproc:CAN1");
		if (h < 0 || bb_bus_close_p(h) != 0) { fprintf(stderr, "FAIL host thread churn %d: %s\n", i, bb_last_error_p()); rc = 1; return &rc; }
	}
	rc = exchange("host thread", 20);
	if (!rc && bb_message_count_p(can1_row) <= 0) { fprintf(stderr, "FAIL a database read on the host thread: %s\n", bb_last_error_p()); rc = 1; }
	if (bb_thread_detach_p() != 0) { fprintf(stderr, "FAIL detach: %s\n", bb_last_error_p()); rc = 1; }
	return &rc;
}
#endif

int main(int argc, char **argv) {
	if (argc < 3) { fprintf(stderr, "usage: bb_smoke <libblobly.so> <project.blobnet>\n"); return 2; }
	lib_t lib = lib_open(argv[1]);
	if (!lib) { fprintf(stderr, "FAIL load %s\n", argv[1]); return 1; }
#define SYM(name) do { name##_p = lib_sym(lib, #name); if (!name##_p) { fprintf(stderr, "FAIL symbol %s\n", #name); return 1; } } while (0)
	SYM(bb_version); SYM(bb_init); SYM(bb_last_error); SYM(bb_thread_attach); SYM(bb_thread_detach); SYM(bb_load); SYM(bb_start); SYM(bb_stop);
	SYM(bb_channel_count); SYM(bb_channel_name); SYM(bb_channel_iface);
	SYM(bb_bus_open); SYM(bb_bus_send); SYM(bb_bus_recv); SYM(bb_now_ns); SYM(bb_bus_health); SYM(bb_bus_close);
	SYM(bb_bus_load); SYM(bb_bus_diagnostics); SYM(bb_bus_error_counters);
	SYM(bb_bus_watch); SYM(bb_bus_latest); SYM(bb_bus_latest_clear);
	SYM(bb_channel_kind); SYM(bb_channel_health_source); SYM(bb_wait_released); SYM(bb_wait_ready);
	SYM(bb_message_count); SYM(bb_message_info); SYM(bb_message_name); SYM(bb_signal_info);
	SYM(bb_signal_name); SYM(bb_signal_unit); SYM(bb_signal_label); SYM(bb_encode); SYM(bb_decode);
	SYM(bb_uds_open); SYM(bb_uds_open_ext); SYM(bb_uds_read_did); SYM(bb_uds_last); SYM(bb_uds_data); SYM(bb_uds_close); SYM(bb_last_nrc);
	SYM(bb_sim_fault); SYM(bb_sim_clear_faults); SYM(bb_e2e_p01_crc); SYM(bb_e2e_p01_protect);
	SYM(bb_e2e_p05_crc); SYM(bb_e2e_p05_protect);
	SYM(bb_e2e_attach); SYM(bb_e2e_stamp);
	SYM(bb_uds_supported_dtcs); SYM(bb_uds_dtc); SYM(bb_dtc_name); SYM(bb_doip_discover); SYM(bb_doip_endpoint);
	SYM(bb_flash_defaults); SYM(bb_flash_open); SYM(bb_flash_program); SYM(bb_boot_sim); SYM(bb_boot_sim_stop);
	SYM(bb_gen_count); SYM(bb_gen_run); SYM(bb_gen_find); SYM(bb_gen_info); SYM(bb_gen_text); SYM(bb_gen_fire); SYM(bb_gen_start);
	SYM(bb_gen_stop); SYM(bb_gen_cycle); SYM(bb_gen_set); SYM(bb_gen_source);
	SYM(bb_gen_signals); SYM(bb_gen_signal_info); SYM(bb_gen_signal_text); SYM(bb_gen_unset); SYM(bb_gen_data);
	SYM(bb_gen_set_data);
	SYM(bb_listing_count); SYM(bb_listing_free);
	SYM(bb_cyclic_start); SYM(bb_cyclic_data); SYM(bb_cyclic_status); SYM(bb_cyclic_stop); SYM(bb_cyclic_free);
	SYM(bb_node_count); SYM(bb_node_info); SYM(bb_system_path); SYM(bb_vector_assign); SYM(bb_vector_release);
	SYM(bb_isotp_open); SYM(bb_isotp_send); SYM(bb_isotp_recv); SYM(bb_isotp_close); SYM(bb_uds_tester_present); SYM(bb_uds_cancel);
	SYM(bb_uds_get_timing); SYM(bb_uds_set_wait); SYM(bb_uds_check_wait); SYM(bb_uds_retarget);
	SYM(bb_replay_defaults); SYM(bb_replay_start); SYM(bb_replay_wait); SYM(bb_replay_status); SYM(bb_replay_stop);
	SYM(bb_record_start); SYM(bb_record_stop);
	SYM(bb_j1939_attach); SYM(bb_j1939_take_message); SYM(bb_j1939_address_count); SYM(bb_j1939_address_info);
	SYM(bb_j1939_function_name);
	SYM(bb_nm_attach);
	SYM(bb_nm_attach_range);
	SYM(bb_nm_read_view);
	SYM(bb_nm_node_info);
	SYM(bb_lin_count); SYM(bb_lin_info); SYM(bb_lin_text); SYM(bb_lin_open); SYM(bb_lin_recv); SYM(bb_lin_decode);
	SYM(bb_lin_frame_name); SYM(bb_lin_frame_id); SYM(bb_lin_signal_info); SYM(bb_lin_signal_text); SYM(bb_lin_header);
	SYM(bb_lin_set_signal); SYM(bb_lin_schedule); SYM(bb_lin_read_status); SYM(bb_lin_status_id); SYM(bb_lin_status_text);
	SYM(bb_lin_diagnostics); SYM(bb_lin_close);
	SYM(bb_uds_authenticate); SYM(bb_tester_seed); SYM(bb_uds_session);

	if (bb_init_p() != 0) FAIL("init");
	if (bb_thread_attach_p() != 0) FAIL("attach on the loading thread must be harmless");
	printf("libblobly %s\n", bb_version_p());
	if (bb_start_p() != BB_ERR_STATE) { fprintf(stderr, "FAIL start before load must refuse\n"); return 1; }
	if (bb_wait_ready_p(0) != BB_ERR_STATE) { fprintf(stderr, "FAIL wait_ready before start must refuse\n"); return 1; }
	/* an error longer than BB_ERROR_MAX is cut before a whole character: a path of 3000 two-byte
	 * characters makes one of ~6000 bytes */
	{
		static char longpath[3000 * 2 + 1];
		for (int i = 0; i < 3000; i++) { longpath[2 * i] = (char)0xC3; longpath[2 * i + 1] = (char)0xA9; }
		if (bb_load_p(longpath) != BB_ERR) { fprintf(stderr, "FAIL a missing project must refuse\n"); return 1; }
		const char *e = bb_last_error_p();
		size_t el = strlen(e);
		if (el == 0 || el > BB_ERROR_MAX) { fprintf(stderr, "FAIL error length %zu\n", el); return 1; }
		/* the last character is whole: count the trailing continuation bytes behind its lead */
		size_t k = el;
		while (k > 0 && ((unsigned char)e[k - 1] & 0xC0) == 0x80) k--;
		unsigned char lead = k > 0 ? (unsigned char)e[k - 1] : 0;
		size_t want = (lead & 0xE0) == 0xC0 ? 1 : (lead & 0xF0) == 0xE0 ? 2 : (lead & 0xF8) == 0xF0 ? 3 : 0;
		if (el - k != want) { fprintf(stderr, "FAIL the error was cut inside a UTF-8 character\n"); return 1; }
		printf("ok   a %zu-byte error, cut at a character boundary\n", el);
	}
	if (bb_load_p(argv[2]) != 0) FAIL("load");
	int n = bb_channel_count_p();
	if (n < 2) { fprintf(stderr, "FAIL channels: %d\n", n); return 1; }
	int doip = -1, can1 = -1;
	static char doip_iface[256];
	for (int i = 0; i < n; i++) {
		int kind = bb_channel_kind_p(i), src = bb_channel_health_source_p(i);
		if (strcmp(bb_channel_name_p(i), "CAN1") == 0) can1 = i;
		printf("     channel %s (%s) kind %d health source %d\n", bb_channel_name_p(i), bb_channel_iface_p(i), kind, src);
		if (kind < 0 || src < 0) FAIL("channel kind / health source");
		if (kind == BB_KIND_DOIP) { doip = i; snprintf(doip_iface, sizeof doip_iface, "%s", bb_channel_iface_p(i)); }
		/* sim-demo's CAN rows are inproc: a software bus has no ladder */
		if (kind == BB_KIND_CAN && strncmp(bb_channel_iface_p(i), "inproc:", 7) == 0 && src != BB_HEALTH_SOURCE_NONE) { fprintf(stderr, "FAIL inproc health source %d\n", src); return 1; }
	}
	if (doip < 0 || can1 < 0) { fprintf(stderr, "FAIL sim-demo has a DoIP row and a CAN1\n"); return 1; }
	if (bb_message_count_p(can1) != BB_ERR_STATE) { fprintf(stderr, "FAIL a row's databases are the run's: none before start\n"); return 1; }
	if (bb_channel_kind_p(n) != BB_ERR) { fprintf(stderr, "FAIL kind of a row past the end\n"); return 1; }
	/* a DoIP endpoint is not a CAN bus: refused by name, not as a missing SocketCAN device */
	if (bb_bus_open_p(doip_iface) != BB_ERR || strstr(bb_last_error_p(), "is a DoIP endpoint") == NULL) { fprintf(stderr, "FAIL open of a DoIP row: %s\n", bb_last_error_p()); return 1; }
	printf("ok   kinds and health sources; a DoIP row refused by name\n");
	/* a UDS connection opens on the run's rows: before start no listen-only mark is published */
	if (bb_uds_open_p(can1, NULL, NULL, NULL) != BB_ERR_STATE) { fprintf(stderr, "FAIL a UDS open before start must refuse\n"); return 1; }
	if (bb_sim_fault_p(can1, "SUT", "Powertrain", "drop", 0, NULL) != BB_ERR_STATE) { fprintf(stderr, "FAIL a fault before start must refuse\n"); return 1; }
	if (bb_node_count_p() != BB_ERR_STATE) { fprintf(stderr, "FAIL the system model is the run's: none before start\n"); return 1; }
	if (bb_start_p() != 0) FAIL("start");
	if (bb_wait_ready_p(5000) != 0) { fprintf(stderr, "FAIL every loop up: %s\n", bb_last_error_p()); return 1; }
	if (bb_start_p() != BB_ERR_STATE) { fprintf(stderr, "FAIL a second start must refuse\n"); return 1; }
	/* the driver's persistent mapping is not rewritten under a started run, on any platform */
	if (bb_vector_assign_p(1, 57, 0, 0, 1) != BB_ERR_STATE || !strstr(bb_last_error_p(), "not while a run is started")) {
		fprintf(stderr, "FAIL a Vector assignment while started must refuse as BB_ERR_STATE: %s\n", bb_last_error_p()); return 1;
	}
	if (bb_vector_release_p(1) != BB_ERR_STATE || !strstr(bb_last_error_p(), "not while a run is started")) {
		fprintf(stderr, "FAIL a Vector release while started must refuse as BB_ERR_STATE: %s\n", bb_last_error_p()); return 1;
	}

	if (exchange("main thread", 20)) return 1;
	if (newest_steps()) return 1;
	if (dbc_steps(can1)) return 1;
	if (uds_steps(can1)) return 1;
	if (j1939_steps(can1)) return 1;
	if (nm_steps(can1)) return 1;
	if (doip_steps(doip)) return 1;
	if (isotp_steps(can1, doip)) return 1;
	if (fault_steps(can1, doip)) return 1;
	if (flash_steps(can1)) return 1;
	if (gen_steps()) return 1;
	if (cyclic_steps(can1)) return 1;
	if (format_steps()) return 1;
	if (node_steps()) return 1;
	if (replay_steps(can1, argv[2])) return 1;
	can1_row = can1;
	if (bb_message_count_p(n) != BB_ERR) { fprintf(stderr, "FAIL the databases of a row past the end\n"); return 1; }
#ifndef _WIN32
	pthread_t t;
	if (pthread_create(&t, NULL, host_thread, NULL) != 0) { fprintf(stderr, "FAIL pthread_create\n"); return 1; }
	int *rc;
	pthread_join(t, (void **)&rc);
	if (*rc) return 1;
	/* a close on this thread ends an unbounded recv on another, as BB_ERR_HANDLE */
	quiet_handle = bb_bus_open_p("inproc:BB_SMOKE_QUIET");
	if (quiet_handle < 0) FAIL("open quiet");
	pthread_t q;
	pthread_create(&q, NULL, blocked_recv, NULL);
	struct timespec ts = {0, 100 * 1000 * 1000};
	nanosleep(&ts, NULL);
	if (bb_bus_close_p(quiet_handle) != 0) FAIL("close under a blocked recv");
	int *qrc;
	pthread_join(q, (void **)&qrc);
	if (*qrc != BB_ERR_HANDLE) { fprintf(stderr, "FAIL a closed handle's blocked recv: rc=%d\n", *qrc); return 1; }
	printf("ok   a close ended a blocked recv on another thread\n");
	/* a cancel on this thread ends a UDS request waiting on another, and the next call is its own */
	int64_t silent_tx = 0x6F0, silent_rx = 0x6F8;  /* nothing answers there */
	bb_uds_target st;
	pending_uds = bb_uds_open_p(can1, &silent_tx, &silent_rx, &st);
	if (pending_uds < 0 || bb_uds_set_wait_p(pending_uds, BB_WAIT_TIMEOUT, 10000) != 0) FAIL("open a silent UDS handle");
	if (bb_uds_cancel_p(pending_uds) != 0) FAIL("a cancel with no call in progress");
	pthread_t p;
	pthread_create(&p, NULL, pending_request, NULL);
	nanosleep(&ts, NULL);
	int64_t c0 = bb_now_ns_p();
	/* asked again until it lands, as a host does: a cancel before the call began is not its */
	struct timespec poll = {0, 20 * 1000 * 1000};
	while (!__atomic_load_n(&pending_done, __ATOMIC_SEQ_CST) && bb_now_ns_p() - c0 < 2000000000LL) {
		if (bb_uds_cancel_p(pending_uds) != 0) FAIL("cancel a pending request");
		nanosleep(&poll, NULL);
	}
	int *prc;
	pthread_join(p, (void **)&prc);
	int64_t took = bb_now_ns_p() - c0;
	if (*prc != BB_ERR_CANCELLED || took > 500000000LL) {
		fprintf(stderr, "FAIL a cancelled request: rc=%d after %lld ms\n", *prc, (long long)(took / 1000000));
		return 1;
	}
	if (bb_uds_set_wait_p(pending_uds, BB_WAIT_TIMEOUT, 100) != 0 || bb_uds_tester_present_p(pending_uds) != BB_ERR_TIMEOUT
		|| bb_uds_close_p(pending_uds) != 0) FAIL("the call after a cancel");
	printf("ok   a cancel ended a pending UDS request on another thread in %lld ms\n", (long long)(took / 1000000));
#endif
	/* -1 is a handle no open returned: refused and named, not read as 4294967295 (V3's int is
	 * 64 bits, C's 32) */
	if (bb_bus_close_p(-1) != BB_ERR_HANDLE) { fprintf(stderr, "FAIL close(-1)\n"); return 1; }
	if (strstr(bb_last_error_p(), "-1") == NULL) { fprintf(stderr, "FAIL close(-1) names: %s\n", bb_last_error_p()); return 1; }
	(void)bb_version_p();
	if (bb_last_error_p()[0] != 0) { fprintf(stderr, "FAIL a success leaves the error empty\n"); return 1; }
	printf("ok   handle -1 refused by name; a success clears the error\n");
	/* the run moved the hosted DoIP entity onto a port it could bind; a stop gives the project's back */
	if (strcmp(bb_channel_iface_p(doip), doip_iface) == 0) { fprintf(stderr, "FAIL the run did not move %s\n", doip_iface); return 1; }
	/* a DoIP handle kept across the stop: its carrier was the run's moved port, so it refuses */
	bb_uds_target kt;
	int kept = bb_uds_open_p(doip, NULL, NULL, &kt);
	if (kept < 0) { fprintf(stderr, "FAIL open the kept DoIP handle: %s\n", bb_last_error_p()); return 1; }
	if (bb_stop_p() != 0) FAIL("stop");
	uint8_t kvin[32];
	if (bb_uds_read_did_p(kept, 0xF190, kvin, sizeof kvin) != BB_ERR_STATE) { fprintf(stderr, "FAIL a DoIP handle of a stopped run must refuse: %s\n", bb_last_error_p()); return 1; }
	if (bb_message_count_p(can1) != BB_ERR_STATE) { fprintf(stderr, "FAIL the databases outlived the run\n"); return 1; }
	if (strcmp(bb_channel_iface_p(doip), doip_iface) != 0) { fprintf(stderr, "FAIL after stop the DoIP row is %s, not %s\n", bb_channel_iface_p(doip), doip_iface); return 1; }
	if (bb_wait_released_p(0) != 0) { fprintf(stderr, "FAIL a clean stop must leave the process released\n"); return 1; }
	printf("ok   stop restores the project's interfaces; released at once\n");
	if (bb_stop_p() != BB_ERR_STATE) { fprintf(stderr, "FAIL a second stop must refuse\n"); return 1; }
	/* the process is free again: the same project starts a second time */
	if (bb_start_p() != 0) FAIL("start again");
	if (exchange("second run", 5)) return 1;
	if (bb_uds_read_did_p(kept, 0xF190, kvin, sizeof kvin) != BB_ERR_STATE) { fprintf(stderr, "FAIL a DoIP handle of an earlier run must refuse: %s\n", bb_last_error_p()); return 1; }
	if (bb_uds_close_p(kept) != 0) FAIL("close the kept DoIP handle");
	printf("ok   a DoIP handle kept across a stop refuses as BB_ERR_STATE\n");
	if (bb_stop_p() != 0) FAIL("stop again");
	if (lin_steps(argv[2])) return 1;
	if (auth_steps(argv[2])) return 1;
	printf("ok   libblobly smoke\n");
	return 0;
}
