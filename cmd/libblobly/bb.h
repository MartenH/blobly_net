/* bb.h — the C ABI of libblobly, the Blobly Net engine as a shared library (cmd/libblobly).
 *
 * THE ONE STATEMENT OF THE ABI: V compiles this header in (cmd/libblobly/lib.v) and every host
 * — the C smoke, the ctypes smoke, a Python package — reads it. What the two sides disagree on
 * is a crash, so nothing about a call lives anywhere else.
 *
 * Conventions:
 *   - every call returns int: 0 on success, < 0 on error, and bb_last_error() names the last
 *     error (the message belongs to the library; copy it if you keep it; at most BB_ERROR_MAX
 *     bytes, a longer one cut before a whole UTF-8 character). Calls that have a non-error
 *     answer that is not plain success return > 0 for it, one of the BB_* answers below.
 *     bb_bus_open, bb_uds_open, bb_bus_health and the bb_channel_* enums return their value
 *     when >= 0.
 *   - LOAD THE LIBRARY FROM THE PROCESS'S MAIN THREAD, and call bb_init() once before anything
 *     else. The V runtime initialises itself when the library is loaded (a constructor) and takes
 *     the loading thread for the main one — loaded from a worker, its collector scans the wrong
 *     stack and the real main thread is unknown to it; nothing inside can detect or repair that.
 *     bb_init is where a host-side requirement would go, and a host that calls it is not broken
 *     by one. It starts the CAN bridge listener when BLOBLY_BRIDGE_LISTEN asks for one, and fails
 *     with the reason when that setting or BLOBLY_BRIDGE_TOKEN cannot be used.
 *   - a thread the HOST created calls bb_thread_attach() before its first other call and
 *     bb_thread_detach() before it ends: the library's collector scans the stacks of the threads
 *     it knows, and an allocation on an unknown one aborts the process at the next collection
 *     ("Collecting from unknown thread"). The loading thread needs neither: attaching it is
 *     harmless, and detaching a thread attach did not register is refused.
 *   - bb_last_error is PER THREAD: the calling thread's last error, "" after its last success.
 *   - ONE HOST THREAD drives the library's STATE in this version: open, close, load, start and
 *     stop are not synchronised against each other.
 *   - ONE THREAD USES A BUS HANDLE: its send, recv, health, load, diagnostics and error-counter calls come from
 *     one thread at a time — which may be an attached thread of its own, not the driver's. The backends are not
 *     safe for more (Kvaser's canlib forbids two threads on one handle; SocketCAN's ladder state
 *     is written by recv and read by health), so open a handle per thread instead. The one
 *     call that may come from ANOTHER thread is bb_bus_close, which ends a recv in progress
 *     (and bb_bus_latest / bb_bus_latest_clear, which read the handle's newest-frame view).
 *   - A frame received is copied into the caller's bb_frame; nothing handed out points into the
 *     library except the strings: bb_channel_name / bb_channel_iface's stay valid until the next
 *     bb_load, bb_start or bb_stop, bb_last_error's until the calling thread's next call. A
 *     database's strings are copied into the caller's buffer instead (see "A row's databases").
 *   - the engine's progress and warnings go to the process's stdout and stderr, as the headless
 *     runner's do.
 */
#ifndef BLOBLY_BB_H
#define BLOBLY_BB_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A CAN frame on the wire. `len` is the payload length (0..8 classic, up to 64 with fd); `ext`
 * a 29-bit identifier; `fd`/`brs` CAN-FD and its bit-rate switch; `rtr` a remote frame (its
 * `len` the requested DLC, no payload); `esi` CAN-FD's error-state indicator. On a send, `format`
 * (an enum bb_format) states the frame's format as the Lua bus.send's `format =` does:
 * BB_FORMAT_WIRE (0, what a zero-initialised frame says) states nothing, and fd and brs unset then
 * mean "not stated": the frame takes the wire's declared format; a stated one goes out as stated
 * whatever the wire declares (see enum bb_format). A frame no controller
 * could send (brs or esi without fd, an id past its width) and a remote frame are refused by the
 * transport, as for every sender in this app. A received frame that does not fit is refused, not
 * truncated. `t_ns` is when a received frame arrived, on the host's monotonic clock (bb_now_ns), in
 * nanoseconds: the frame's own receive stamp where the backend reads one (SocketCAN's kernel stamp;
 * a foreign device clock mapped onto the host's) — the time the GUI's trace gives that frame —
 * else its receipt, when this call read it. Ignored on a send; 0 from bb_encode. `e2e` is a
 * received frame's E2E verdict, an enum bb_e2e: BB_E2E_NONE (0) unless the handle that read it was
 * bound to a row by bb_e2e_attach and the frame's message has E2E there; ignored on a send. The
 * layout may grow between versions until the ABI has a stability policy (#507 Phase 3): a host is
 * built against the bb.h of the library it loads, as the Python package ships with its own. */
typedef struct bb_frame {
	uint32_t id;
	uint8_t  len;
	uint8_t  ext;
	uint8_t  fd;
	uint8_t  brs;
	uint8_t  rtr;
	uint8_t  esi;
	uint8_t  data[64];
	uint8_t  e2e;
	uint8_t  format;   /* an enum bb_format, on a send; 0 on a received or encoded frame */
	int64_t  t_ns;
} bb_frame;

/* A frame's stated format (bb_frame.format, transport.FrameFormat, #203): what a frame sent on a
 * CAN-FD wire goes out as, where "fd and brs unset" can only say "as declared". A stated format is
 * the host's decision and no declaration raises it; a flag it contradicts (fd or brs on a classic
 * frame, brs on BB_FORMAT_FD) is refused, and so is a classic frame of more than 8 bytes, at the
 * send rather than by the backend. */
enum bb_format {
	BB_FORMAT_WIRE = 0,     /* not stated: the row's or wire's declared format (fd/brs raise it) */
	BB_FORMAT_CLASSIC = 1,  /* classic CAN, at most 8 bytes, on an FD wire too */
	BB_FORMAT_FD = 2,       /* CAN-FD without the bit-rate switch */
	BB_FORMAT_FD_BRS = 3    /* CAN-FD with it */
};

/* A received frame's E2E verdict (bb_frame.e2e, "E2E on a row's frames" below). */
enum bb_e2e {
	BB_E2E_NONE = 0,       /* not judged: no E2E for its message on the row, or a remote frame */
	BB_E2E_OK = 1,
	BB_E2E_BAD_CRC = 2,    /* the CRC does not match the frame's bytes */
	BB_E2E_REPEATED = 3,   /* the counter repeated the previous frame's: no new data */
	BB_E2E_SKIPPED = 4,    /* the counter jumped (frames lost, or the sender restarted), or holds a
	                          value the profile never sends (Profile 1's 15) */
	BB_E2E_TRUNCATED = 5,  /* shorter than its message: its E2E fields are not all there */
	BB_E2E_TIMEOUT = 6     /* later than its message's E2ETimeout after the last valid frame */
};

/* The controller's fault ladder (transport.BusHealth), as bb_bus_health returns it. */
enum bb_health {
	BB_HEALTH_UNKNOWN = 0,  /* the backend cannot say: a software bus, or no status seen yet */
	BB_HEALTH_OK = 1,
	BB_HEALTH_WARNING = 2,
	BB_HEALTH_ERROR_PASSIVE = 3,
	BB_HEALTH_BUS_OFF = 4
};

/* What a row of the project is (bb_channel_kind): only a CAN row is something bb_bus_open opens. */
enum bb_kind {
	BB_KIND_CAN = 0,
	BB_KIND_DOIP = 1,    /* diagnostics over Ethernet: no frames */
	BB_KIND_SOMEIP = 2,  /* a SOME/IP listener endpoint: no frames */
	BB_KIND_LIN = 3      /* a LIN bus: its frames through bb_lin_* (the LIN block) */
};

/* What a signal is read and written as (bb_signal.kind, candb.Signal.kind). */
enum bb_signal_kind {
	BB_SIGNAL_NUMBER = 0,  /* 1 .. 64 bits: a physical value, bb_encode and bb_decode */
	BB_SIGNAL_BYTES = 1,   /* wider, from a byte boundary (Intel: start_bit % 8 == 0; Motorola: % 8
	                          == 7) and whole bytes long: bytes in payload order, bb_encode_bytes
	                          and bb_decode_bytes */
	BB_SIGNAL_NONE = 2     /* wider and not whole bytes from a byte boundary: nothing is read or
	                          written */
};

/* Where a CAN row's ladder comes from (bb_channel_health_source, transport.health_source). */
enum bb_health_source {
	BB_HEALTH_SOURCE_NONE = 0,          /* no controller (a software bus, a non-CAN row): no ladder */
	BB_HEALTH_SOURCE_POLLED = 1,        /* the driver is asked: health answers without a reader */
	BB_HEALTH_SOURCE_NEEDS_READER = 2   /* the ladder moves only while a handle on the wire is read
	                                       (SocketCAN, Vector): health on a handle nobody reads stays
	                                       where it was */
};

/* A message of a row's databases (bb_message_info). Its name is bb_message_name's. */
typedef struct bb_message {
	uint32_t id;
	uint8_t  ext;      /* a 29-bit identifier */
	uint8_t  j1939;    /* the database declares it J1939 (VFrameFormat J1939PG) */
	uint8_t  format;   /* an enum bb_format: the frame format its database states (VFrameFormat,
	                      CANFD_BRS; ARXML's frame behaviour), BB_FORMAT_WIRE where it states none */
	int32_t  dlc;      /* the payload length bb_encode gives it: the DBC's DLC, 0 for a negative
	                      one (one past 64 bb_encode refuses; bb_encode_payload carries it) */
	int32_t  signals;  /* how many signals it has: bb_signal_info's s is 0 .. signals - 1 */
	/* when its database says a node sends it, each 0 where the file states none: */
	int32_t  cycle_ms;       /* GenMsgCycleTime (else its BA_DEF_DEF_) */
	int32_t  cycle_fast_ms;  /* GenMsgCycleTimeFast: the period of its repetitions */
	int32_t  repetitions;    /* GenMsgNrOfRepetition: sends after the first, on a change */
	int32_t  delay_ms;       /* GenMsgDelayTime: the least time between two sends */
	int32_t  start_delay_ms; /* GenMsgStartDelayTime: from the node's start to its first send */
	uint8_t  send_type;      /* GenMsgSendType, an enum bb_send_type */
} bb_message;

/* A message's GenMsgSendType as the database reads it: the choice's own spelling is the file's
 * (cyclicIfActive is cyclic, cyclicAndSpontaneous mixed, NoMsgSendType none). */
enum bb_send_type {
	BB_SEND_UNSTATED = 0, /* the file states none */
	BB_SEND_CYCLIC = 1,   /* on its cycle */
	BB_SEND_EVENT = 2,    /* when a signal changes */
	BB_SEND_MIXED = 3,    /* on its cycle and when a signal changes */
	BB_SEND_NONE = 4,     /* not sent (NoMsgSendType) */
	BB_SEND_OTHER = 5     /* a choice the reader does not recognise */
};

/* A signal's GenSigSendType as the database reads it (bb_signal.send_type): the signal's own
 * word. Whether a change of it sends its message is bb_signal.sends_message, since an event or
 * mixed message none of whose signals says on write or on change is sent on a change of any. */
enum bb_sig_send {
	BB_SIG_SEND_UNSTATED = 0,  /* the file states none */
	BB_SIG_SEND_CYCLIC = 1,    /* with its message's cycle: by its own word no send on a change */
	BB_SIG_SEND_ON_WRITE = 2,  /* its message is sent when it is written, read as: when it changes */
	BB_SIG_SEND_ON_CHANGE = 3, /* its message is sent when it changes */
	BB_SIG_SEND_IF_ACTIVE = 4, /* sent while it is not at its inactive value: not acted on */
	BB_SIG_SEND_NONE = 5,      /* NoSigSendType: by its own word no send on a change */
	BB_SIG_SEND_OTHER = 6      /* a choice the reader does not recognise */
};

/* A signal of a message (bb_signal_info). Its name and unit are bb_signal_name's and
 * bb_signal_unit's, its value table bb_signal_label's. physical = raw * factor + offset, the raw
 * value read as two's complement where is_signed. */
typedef struct bb_signal {
	int32_t start_bit;    /* as the DBC numbers it: Intel's least significant bit, Motorola's most */
	int32_t length;       /* in bits */
	uint8_t big_endian;   /* Motorola (@0); 0 is Intel (@1) */
	uint8_t is_signed;
	uint8_t multiplexor;  /* the message's switch: which multiplexed signals the frame carries */
	uint8_t multiplexed;  /* present only where the switch reads mux_value */
	int32_t mux_value;
	int32_t labels;       /* value-table entries: bb_signal_label's k is 0 .. labels - 1 */
	uint8_t kind;         /* an enum bb_signal_kind (in what was padding: the layout is unchanged) */
	double  factor;
	double  offset;
	double  minimum;      /* the DBC's [min|max], both 0 where it states none; NOT applied by
	                         bb_encode, which only keeps a value within the signal's width */
	double  maximum;
	uint64_t start_raw;   /* GenSigStartValue (else its BA_DEF_DEF_): the raw value a node sends
	                         before anything sets the signal, as the field's bits (two's complement
	                         for a signed signal); 0 unless has_start */
	double  start;        /* the same, physical */
	uint8_t has_start;    /* the database states a start value (0 is one) */
	/* the three below in what was padding: the layout is unchanged */
	uint8_t send_type;    /* GenSigSendType, an enum bb_sig_send */
	uint8_t send_repeats; /* the send a change of it starts is repeated (…WithRepetition) */
	uint8_t sends_message; /* a change of it sends its message in the simulation: it says so
	                          itself, or no signal of an event or mixed message does */
} bb_signal;

/* What bb_uds_open opened: on a CAN row the ids a request goes out and its answer comes back on,
 * as resolved from what was asked (an omitted one is the default, 0x7E0 / 0x7E8); on a DoIP row the
 * logical addresses, tx the tester's (the requests' source) and rx the ECU's (their target), ext 0. */
typedef struct bb_uds_target {
	uint32_t tx;
	uint32_t rx;
	uint8_t  ext;   /* 29-bit: stated so (bb_uds_open_ext), or either id is past 0x7FF */
} bb_uds_target;

/* One request a UDS handle put through (bb_uds_last), answered or not. */
typedef struct bb_uds_exchange {
	uint8_t sent;         /* the request went out whole; 0: it failed before or during its send,
	                         so the ECU never had all of it, and repeating it does not ask twice */
	uint8_t negative;     /* the answer was a negative response, ... */
	uint8_t nrc;          /* ... with this code (0 otherwise) */
	int32_t pending;      /* how many responsePending (0x78) came before the answer */
	int64_t rtt_us;       /* from the send to the final answer, or to the failure */
	int64_t pending_us;   /* from the first 0x78 to the end; 0 without one */
	int32_t request_len;  /* the request as it went out (a suppressed one with its bit set) */
	int32_t answer_len;   /* the positive answer, a negative one's 7F <sid> <nrc>, an undecodable
	                         one as it came; 0: none came */
} bb_uds_exchange;

/* A DTC as the ECU reported it (bb_uds_dtc, bb_uds_snapshot, bb_uds_extended). Its status bits
 * are named by bb_dtc_status_bit; its display name (U0121-00) is bb_dtc_name's. */
typedef struct bb_dtc {
	uint32_t code;          /* 24 bits: the DTC and its failure-type byte */
	uint8_t  status;        /* ISO 14229-1's status byte */
	uint8_t  availability;  /* the status bits the ECU reports: the 0x19 02 / 0A answer's mask,
	                           0xFF where an answer carries none (0x19 04 / 06) */
} bb_dtc;

/* blobly_emb's extended data records as what they count (bb_uds_extended): record 0x01 the
 * occurrences, 0x02 the aging counter, 0x03 the failed operation cycles. */
typedef struct bb_counters {
	uint64_t occurrences;
	uint64_t aging;
	uint64_t failed_cycles;
	uint8_t  has;  /* which the answer carried: bit 0 occurrences, bit 1 aging, bit 2 failed
	                  cycles (absent is not zero) */
} bb_counters;

/* What one target answered a functional request (bb_uds_functional). */
enum bb_functional_outcome {
	BB_FUNCTIONAL_POSITIVE = 0,
	BB_FUNCTIONAL_NEGATIVE = 1,  /* nrc says which */
	BB_FUNCTIONAL_SILENT = 2,    /* nothing within the window: normal for a functional request,
	                                which ISO 14229-1 has a server not refuse with 0x11, 0x12,
	                                0x31, 0x7E or 0x7F, and what a suppressed positive response is */
	BB_FUNCTIONAL_PENDING = 3,   /* responsePending (0x78), then nothing within its P2* */
	BB_FUNCTIONAL_FAILED = 4     /* an answer that cannot be read, or the channel failing while
	                                reading one: bb_uds_reply_error says which */
};
typedef struct bb_functional_reply {
	int32_t outcome;     /* an enum bb_functional_outcome */
	uint8_t nrc;         /* a negative answer's code */
	uint8_t pended;      /* responsePending (0x78) came on the way */
	int32_t answer_len;  /* the answer (positive, or 7F <sid> <nrc>): the target handle's
	                        bb_uds_data */
} bb_functional_reply;

/* What a DoIP entity says about itself (bb_doip_discover, bb_doip_listen): a vehicle
 * identification response, or an announcement it sent unasked — the same message (ISO 13400-2). */
#define BB_DOIP_SOURCE_MAX 96
typedef struct bb_doip_announcement {
	char     vin[18];          /* the VIN as text; "" when the entity has none (ISO 13400 fills an
	                              unconfigured one with 0x00 or 0xFF) or it is not printable ASCII */
	uint16_t logical_address;
	uint8_t  eid[6];           /* the entity id (often its MAC address) */
	uint8_t  gid[6];           /* the group id */
	char     source[BB_DOIP_SOURCE_MAX]; /* where it came from, "host:port" ("[v6]:port"); a
	                                        longer one is cut at a byte */
} bb_doip_announcement;

/* A SOME/IP message to send (bb_someip_send, bb_someip_call). A field of -1 takes its default:
 * `msg_type` a notification (0x02) for an event id (bit 15 of `method`), a request (0x00)
 * otherwise — only those two are sent; `iface` (the interface version) 1; `client` 0x1234 for a
 * request (a blobly_emb node refuses client 0), 0 for a notification; `session` the run's next for
 * a request (0 too), 0 for a notification. A request's session, given or not, goes out once per
 * run (bb_start begins one): a late reply to one request can never complete another. */
typedef struct bb_someip_out {
	uint16_t       service;
	uint16_t       method;
	int32_t        msg_type;
	int32_t        iface;
	int32_t        client;
	int32_t        session;
	const uint8_t *payload;
	int32_t        payload_len;
} bb_someip_out;

/* A SOME/IP message a capture holds (bb_someip_msg): heard on a port, or a call's answer. */
#define BB_SOMEIP_FROM_MAX 64
typedef struct bb_someip_msg {
	uint16_t service;
	uint16_t method;       /* an event id has bit 15 set */
	uint16_t client;
	uint16_t session;
	uint8_t  iface;        /* the interface version */
	uint8_t  msg_type;     /* 0x00 request, 0x02 notification, 0x80 response, 0x81 error */
	uint8_t  return_code;
	uint8_t  protocol;     /* the protocol version (0x01 is the only one SOME/IP defines) */
	int32_t  payload_len;
	int64_t  at_ms;        /* ms into the window it was heard in; a call's answer, ms after the send */
	char     from[BB_SOMEIP_FROM_MAX]; /* where it came from, "host:port"; a longer one is cut */
} bb_someip_msg;

/* How a flash's 0x29 authentication went (bb_flash_report.auth). */
enum bb_flash_auth {
	BB_FLASH_SKIPPED = 0,        /* auth 0: no seed */
	BB_FLASH_AUTHENTICATED = 1,
	BB_FLASH_NOT_REQUIRED = 2    /* a keyless boot refused the challenge (0x22 / 0x11) */
};

/* A flash's options (bb_flash_program); bb_flash_defaults fills every field. `base` is where the
 * image goes (0x08020000, the app slot), `sw_version` the version a raw image's header states
 * (1). With `auth` (1) the session signs the bootloader's 0x29 challenge with the tester seed:
 * `seed` (64 hex characters), else the file `seed_file` names, else $BLOBLY_FLASH_SEED, else the
 * dev tester seed; both, or either with auth 0, is refused. `note` is called with each milestone
 * line, and — without `progress` — a line per tenth of the transfer; `progress` with the blocks
 * done and the total, at each whole percent and the last block; `quiet` 1 calls `note` never.
 * Either may be NULL; both are called on the thread calling bb_flash_program, with `ctx`. */
typedef struct bb_flash_opts {
	uint32_t    base;
	uint32_t    sw_version;
	int32_t     auth;
	const char *seed;
	const char *seed_file;
	int32_t     quiet;
	void (*note)(void *ctx, const char *line);
	void (*progress)(void *ctx, int32_t done, int32_t total);
	void       *ctx;
} bb_flash_opts;

/* What a completed flash did (bb_flash_program). */
typedef struct bb_flash_report {
	int32_t bytes;               /* header + image, as transferred */
	int32_t blocks;              /* 0x36 requests */
	uint8_t wrapped;             /* the image was a pre-wrapped BLBT .img, transferred as is */
	uint8_t reset_acknowledged;  /* the 0x11 reset was answered (0: its answer lost to the reset) */
	int32_t auth;                /* an enum bb_flash_auth */
} bb_flash_report;

/* What a simulated bootloader was asked to do (bb_boot_sim_stop). */
typedef struct bb_boot_report {
	uint8_t authenticated;  /* the last 0x29 proof verified against the dev tester key */
	uint8_t verified;       /* the last check routine passed: the CRC the image header states */
	int32_t erases;         /* 0x31 FF00 answered */
	int32_t blocks;         /* 0x36 blocks taken */
	int32_t bytes;          /* what the last download was sent, header included */
	int32_t checks;         /* 0x31 FF01 answered */
	int32_t resets;         /* 0x11 answered */
} bb_boot_report;

/* Bus metrics of a bus handle (bb_bus_load, bb_bus_diagnostics), from the call on the handle's
 * thread. The load is of DECODED frames only, both directions: what the handle receives (counted
 * when it is read, so a frame left queued lands in the second it is read) and what it sends once
 * the driver accepted it. Error frames, retransmissions and overrun drops occupied the wire and
 * are not in it: in an error storm it under-reads, and the health ladder and the diagnostics
 * counts are what say so. A frame costs its bit-times with worst-case stuffing (the GUI's bus
 * load), priced at the rates of the wire's first enabled row (`nominal`); an interface no row
 * names at the rate its address states (`pcan:...@250000`), else 500 kbit/s classic. */
typedef struct bb_busload {
	double   percent;   /* over the last whole second; < 0 until one second has passed */
	double   average;   /* since the handle opened; < 0 until one second has passed */
	double   bits;      /* nominal bit-times counted since open */
	uint64_t frames;    /* frames counted since open */
	int32_t  nominal;   /* the arbitration rate they are priced at, bit/s */
} bb_busload;

/* What the backend counted since the handle opened that no frame carried (transport.BusDiagnostics):
 * records dropped before delivery (a receiver that fell behind, a driver overrun, a shared ring
 * overwritten), controller error records, records it could not decode. On a wire shared through
 * one driver handle (PCAN, CANsub, the CAN bridge) they are the wire's since it opened, its other
 * handles' ring gaps included. */
typedef struct bb_diagnostics {
	uint64_t dropped;
	uint64_t bus_errors;
	uint64_t decode_errors;
} bb_diagnostics;

/* Where the CAN bridge of a WSL distribution stands (bb_bridge_state). */
enum bb_bridge_state {
	BB_BRIDGE_IDLE = 0,       /* not connected, not starting */
	BB_BRIDGE_STARTING = 1,   /* started; not dialled in yet */
	BB_BRIDGE_CONNECTED = 2,  /* dialled in: its channels open (bb_bridge_rows) */
	BB_BRIDGE_FAILED = 3      /* could not start, or did not dial in within 20 s: the reason says why */
};

/* A generator of the run (bb_gen_info); its name and the rest are bb_gen_text's. */
typedef struct bb_generator {
	uint32_t id;        /* the frame's id: its message's, for one with a message */
	uint8_t  ext;       /* a 29-bit identifier */
	uint8_t  running;   /* sending on its cycle now */
	uint8_t  sendable;  /* it has a bus to send on; BB_GEN_NOTE says why not */
	uint8_t  applied;   /* the last frame its bus took was built after the last edit of what it
	                       sends (bb_gen_set, bb_gen_source, bb_gen_unset, bb_gen_set_data); 1
	                       before any edit */
	int32_t  cycle_ms;  /* its cycle, 0 for none */
	int32_t  skipped;   /* slots of its cycle it left out because its sending loop, or its last
	                       send, was late (at most INT32_MAX; in what was padding: the layout is
	                       unchanged) */
	int64_t  sent;      /* frames its bus took, fired and cyclic alike */
} bb_generator;

/* What bb_gen_text copies out. */
enum bb_gen_text {
	BB_GEN_NAME = 0,
	BB_GEN_CHANNEL = 1,  /* the channel it is written under (a disabled row's too) */
	BB_GEN_MESSAGE = 2,  /* its DBC message, "" for a raw frame */
	BB_GEN_TRIGGER = 3,  /* as the project writes it: "manual", "key" or "cyclic" */
	BB_GEN_TARGET = 4,   /* the interface it sends on, "" for none */
	BB_GEN_NOTE = 5      /* why it cannot send, "" when it can */
};

/* A signal's value source (bb_gen_source), the parameters a project's `senders:` signal writes:
 * `kind` is "const", "sine", "sawtooth", "counter" or "stepmod", and each reads its own (const:
 * value; sine: offset, amplitude, freq, phase; sawtooth: min, max, period; counter: start, step,
 * modulo; stepmod: period, count, base). */
typedef struct bb_wave {
	const char *kind;
	double value, offset, amplitude, freq, phase, min, max, period, start, step, modulo, count, base;
} bb_wave;

/* One signal of a generator (bb_gen_signal_info), as its next frame takes it. */
typedef struct bb_gen_signal {
	double   value;    /* its static value: sent with no source, the fallback beside one */
	uint8_t  sourced;  /* it is on a value source, which `source` holds */
	uint16_t reads;    /* the parameters the source's kind reads: bit i is bb_wave's i-th after
	                      `kind` (value bit 0 .. base bit 12) */
	bb_wave  source;   /* its kind NULL: BB_GEN_SIGNAL_KIND names it */
} bb_gen_signal;

/* What bb_gen_signal_text copies out. */
enum bb_gen_signal_text {
	BB_GEN_SIGNAL_NAME = 0,
	BB_GEN_SIGNAL_KIND = 1   /* its source's kind, "" for none */
};

/* Replay and recording (bb_replay_*, bb_record_*). */
enum bb_replay_state {   /* player.State */
	BB_REPLAY_STOPPED = 0,   /* not reported: a replay starts playing or paused, and `ended` says it was stopped */
	BB_REPLAY_PLAYING = 1,
	BB_REPLAY_PAUSED = 2,
	BB_REPLAY_FINISHED = 3   /* a non-looping replay ran out; resuming starts it again */
};

/* How a replay starts (bb_replay_start); bb_replay_defaults fills every field with "the rows'". */
typedef struct bb_replay_opts {
	const char *source;   /* the recording (.log or .mf4); NULL or "": the rows' replay: source */
	double      speed;    /* the rate; 0 or less: the rows' (1 for a row without a replay: block) */
	int32_t     loop;     /* 1 loop, 0 play once, -1 the rows' */
	int32_t     paused;   /* 1: start paused at the beginning */
	const char *exclude;  /* the nodes subtracted by DBC sender, one per line, in place of each
	                         row's own; NULL: the rows' */
	const char *bus;      /* the recorded bus, for one row; NULL or "": the row's */
} bb_replay_opts;

/* What a replay is doing (bb_replay_status, bb_replay_stop). */
typedef struct bb_replay_info {
	int32_t state;       /* an enum bb_replay_state */
	uint8_t loop;
	uint8_t ended;       /* stopped: its buses are let go */
	int32_t passes;      /* complete passes, the last of a non-looping replay included */
	double  position_s;  /* seconds into the recording */
	double  duration_s;
	double  speed;
	int64_t sent;        /* frames the drivers took since the replay (re)started */
	int64_t failed;      /* frames a driver refused: bb_replay_error names the first */
} bb_replay_info;

/* What a recording holds (bb_record_counts, bb_record_stop). */
typedef struct bb_record_report {
	int64_t frames;  /* lines written */
	int64_t ours;    /* frames this process sent (the tester, a simulated ECU, a replay): " T" */
	int64_t theirs;  /* frames nobody here sent: " R" */
	int64_t missed;  /* frames this process sent that never came back to the recorder (not written) */
	int64_t dropped; /* frames the recorder's own handles lost before it read them (Bus.diagnostics) */
} bb_record_report;
/* The system model: a node of the run's system.toml, or one a row names by ODX (bb_node_info). Its
 * name is bb_node_name's. */
typedef struct bb_node {
	int32_t dids;           /* the DIDs it lists, bb_did_*'s d 0 .. dids - 1: its description's own,
	                           then the ISO identification DIDs it does not declare */
	int32_t faults;         /* its ecu.toml's [[fault]]s: bb_node_fault's k */
	int32_t targets;        /* the run's rows it is reached on: bb_node_target's k */
	uint8_t described;      /* its ecu.toml was read; else bb_node_problem says why, and it lists
	                           only the ISO DIDs */
	uint8_t server;         /* its ecu.toml declares a diagnostic server ([uds], [isotp] or [doip]) */
	uint8_t reference_key;  /* [uds] security_key = "reference": blobly_net's reference key
	                           (bb_reference_key) unlocks it */
	uint8_t authenticates;  /* [uds] access = "authentication": it unlocks its levels with 0x29
	                           (bb_uds_authenticate) and answers 0x27 serviceNotSupported */
} bb_node;

/* Where a node is reached on a row of the run (bb_node_target, bb_node_reach): a CAN row named
 * after a bus its server is on, at its diagnostic ids — what bb_uds_open's tx and rx are — or a
 * DoIP row whose entity is the node, opened with NULL ids. */
typedef struct bb_reach {
	int32_t  row;   /* a bb_channel_* index */
	uint8_t  doip;  /* the DoIP row's own connection: tx and rx 0 */
	uint8_t  ext;   /* 29-bit ids: as the node declares them (system.toml's diag, else its ecu.toml's
	                   [isotp]: ext = true, or normal fixed addressing), or either past 0x7FF — so 1
	                   for ids at or below 0x7FF too: open them with bb_uds_open_ext and this ext */
	uint32_t tx;    /* the node's request id */
	uint32_t rx;    /* its response id */
} bb_reach;

/* Where a DID's value comes from (bb_did.kind), as the ecu.toml (or a row's ODX) declares it. */
enum bb_did_kind {
	BB_DID_ASCII = 0,           /* a fixed text */
	BB_DID_BYTES = 1,           /* fixed bytes */
	BB_DID_SIGNAL = 2,          /* a live signal's value */
	BB_DID_PARAM = 3,           /* a coded parameter */
	BB_DID_PARAM_STATUS = 4,    /* one status byte per parameter: 0 default, 1 coded, 2 reverted */
	BB_DID_TX_SATURATIONS = 5,  /* how many sent values were held to their DBC range */
	BB_DID_UNKNOWN = 6,         /* none of these, or not declared: its bytes, of no known layout */
	BB_DID_FIELDS = 7,          /* the ECU's values, laid out by an ODX description, or a crash record */
	BB_DID_TEXT = 8,            /* the ECU's text, of the size an ODX description gives */
	BB_DID_DATA = 9             /* the ECU's bytes, of the size an ODX description gives, if any */
};

/* A DID a node lists (bb_did_info). Its name is bb_did_name's, a gate's sessions bb_did_session's. */
typedef struct bb_did {
	uint16_t id;
	int32_t  kind;            /* an enum bb_did_kind */
	int32_t  size;            /* its value's bytes; -1: the description does not say */
	int32_t  parts;           /* what its value is read and written as: bb_did_part's p */
	uint8_t  by_label;        /* its value is its parts by label (several, or a parameter
	                             status, whose parts are its parameters); else its one part's */
	uint8_t  read_gated;      /* a read gate is declared (else it reads in any session, unlocked) */
	int32_t  read_sessions;   /* the sessions it reads in, by name: none = any */
	int32_t  read_level;      /* the security level it reads at; 0 = none */
	uint8_t  writable;        /* a write gate is declared; without one it is not writable */
	int32_t  write_sessions;
	int32_t  write_level;
} bb_did;

/* What one part of a DID's value holds (bb_did_part): its text is an integer in decimal, true or
 * false, a text, bytes in hex, a physical number in decimal (a value the description scales), or a
 * label of the description's text table. */
enum bb_part_kind {
	BB_PART_INTEGER = 0,
	BB_PART_BOOLEAN = 1,
	BB_PART_TEXT = 2,
	BB_PART_BYTES = 3,
	BB_PART_NUMBER = 4,
	BB_PART_LABEL = 5
};

/* A routine control a node describes (bb_routine_info): one 0x31 service of an ODX node. Its name
 * is bb_routine_name's, its gate's sessions bb_routine_session's. */
typedef struct bb_routine {
	uint16_t id;           /* the routine identifier */
	uint8_t  control;      /* 1 start, 2 stop, 3 request results */
	uint8_t  gated;        /* a gate is declared (else it runs in any session, unlocked) */
	int32_t  sessions;     /* the sessions it runs in, by name: none = any */
	int32_t  level;        /* the security level it runs at; 0 = none */
	int32_t  option_size;  /* the request's record past `31 <control> <id>`, in bytes; -1: not fixed */
	int32_t  option_parts; /* what that record is written as: bb_routine_part's p, answer 0 */
	int32_t  answer_size;  /* the positive answer's record past `71 <control> <id>`; -1: not fixed */
	int32_t  answer_parts; /* what that record is read as: bb_routine_part's p, answer 1 */
} bb_routine;

/* What a gated write or routine run needs first (bb_uds_write_described,
 * bb_uds_routine_described, BB_ERR_GATED). */
typedef struct bb_write_needs {
	uint8_t session;  /* the session to switch to (0x10); 0 = the one the connection is in */
	uint8_t level;    /* the security level to unlock (0x27 2L-1 / 2L); 0 = none */
} bb_write_needs;

/* Error codes. The message (bb_last_error) says what; the code says which kind. */
#define BB_ERR         (-1)  /* refused, with a reason in bb_last_error */
#define BB_ERR_HANDLE  (-2)  /* no such bus or UDS handle, or a closed one */
#define BB_ERR_STATE   (-3)  /* nothing loaded / not started / already started / still releasing */
/* how a UDS call failed (bb_uds_*); BB_ERR there is a refusal: the request did not go out whole
 * (an argument out of range, a request longer than ISO-TP carries, a listen-only wire), or a
 * reason the message gives */
#define BB_ERR_NEGATIVE     (-4)  /* the ECU answered with a negative response: bb_uds_last's nrc */
#define BB_ERR_TIMEOUT      (-5)  /* nothing answered the request within the wait */
#define BB_ERR_PENDING      (-6)  /* responsePending (0x78), then nothing within the ECU's P2* */
#define BB_ERR_UNDECODABLE  (-7)  /* an answer arrived that cannot be read as one */
#define BB_ERR_CARRIER      (-8)  /* the carrier failed under the request: the bus, or the ISO-TP
                                     channel (a frame lost mid-transfer); on a DoIP row a
                                     negative acknowledgement, or a connection that could not be
                                     opened (refused, no routing activation answer) */
#define BB_ERR_ROUTING      (-9)  /* bb_uds_open on a DoIP row: the entity denied the routing
                                     activation; bb_last_routing says with which code */
#define BB_ERR_LOST         (-10) /* the DoIP connection is gone (closed by the entity, reset, or
                                     stalled inside a message): nothing more goes over it — close
                                     the handle, and a new one opens a new connection */
#define BB_ERR_FLASH        (-11) /* bb_flash_program: the session ran and the bootloader's own
                                     answers say the flash did not happen (an erase or check
                                     routine's result, a malformed download answer), or it was
                                     cancelled; a step the bootloader refused or did not answer is
                                     that step's UDS failure (BB_ERR_NEGATIVE, BB_ERR_TIMEOUT ...) */
#define BB_ERR_E2E          (-12) /* returned by no call: the code a host gives a received frame
                                     that failed its E2E check (bb_frame.e2e) where it required it to
                                     pass, so every host's codes are one list */
#define BB_ERR_GATED        (-13) /* bb_uds_write_described: not sent, since the connection has not
                                     established the session or the security level the DID's
                                     write gate needs (bb_uds_routine_described: the routine's
                                     gate); bb_write_needs says which */
#define BB_ERR_CANCELLED    (-14) /* a UDS call ended by bb_uds_cancel from another thread: the
                                     request may have gone out, and its answer is not waited for;
                                     on DoIP the connection is let go (the next call opens another);
                                     a bb_message_send ended by bb_message_cancel; a
                                     bb_restbus_create ended by bb_restbus_cancel */

/* Answers that are neither success nor an error. */
#define BB_NONE        1     /* bb_bus_recv: no frame in time; bb_decode: no message */
#define BB_SPENT       2     /* bb_bus_recv with timeout 0: no frame yet, but the look stopped at
                                its bound with records still queued — look again at once rather
                                than sleeping (transport.look_was_spent) */
#define BB_RELEASING   3     /* bb_stop: the run is stopped, but a loop outlived the stop's bound
                                and is still letting go of its wires; bb_start refuses with
                                BB_ERR_STATE until bb_wait_released says it is done */
#define BB_ANSWERED    4     /* bb_uds_raw_suppressed: a positive answer came although none was
                                asked for (the ECU ignored the suppress bit) */

#define BB_ERROR_MAX   4095  /* the longest bb_last_error message, in bytes */
#define BB_LOAD_STRICT 1      /* bb_load_flags: refuse what this build does not read */

/* The prototypes are for hosts. V compiles the types and codes above and declares the
 * functions itself (there is no const in V, so its `char *` would clash with these). */
#ifndef BB_FROM_V
const char *bb_version(void);      /* the library's version, v.mod's */
int         bb_init(void);
const char *bb_last_error(void);   /* "" when the last call succeeded */
int         bb_thread_attach(void); /* on a host-created thread, before its first other call */
int         bb_thread_detach(void); /* on that thread, before it ends */
int64_t     bb_now_ns(void);       /* the host's monotonic clock, in ns: a received frame's t_ns */

/* A project (.blobnet): load reads it; start brings its enabled rows up — simulated ECUs, UDS
 * servers, generators, DoIP entities — through blobly.headless, one run per process; stop ends
 * the run and frees the process for the next start (0), or answers BB_RELEASING when a loop
 * outlived the stop's bound (a driver call that will not return): then bb_wait_released waits
 * for it, and bb_start refuses with BB_ERR_STATE until it has. bb_load publishes the project's
 * wire policy (listen-only rows, CAN-FD framing), which every send — a bus handle's, a UDS
 * handle's — is checked against from then on, on a handle opened before the load, before bb_start
 * or across a stop too (a send refused on a listen-only row; the controller's own silence, where
 * the adapter has one, is set when a handle opens, and Vector and CANsub keep it); it refuses with BB_ERR_STATE while a stopped run is still releasing, whose
 * loops send under their own. Before the first load nothing is published, and a bus sends as its
 * backend has it. */
int bb_load(const char *project_path);
/* bb_load with rows attached elsewhere than the file says: `interfaces` is one NAME=IFACE a line
 * (an interface string without a rate or a mode, which bb_channel_iface carries), applied before
 * anything is checked or opened; the row keeps its bitrate, framing and listen-only flag. Refused
 * (BB_ERR) for a name no row has, naming the rows, a name two rows share or given twice, or an
 * interface of another kind than the row's. NULL or "" is bb_load. */
int bb_load_with(const char *project_path, const char *interfaces);
/* bb_load_with with flags. BB_LOAD_STRICT refuses (BB_ERR) a project carrying what this build does
 * not read — a key of the .blobnet no section lists or a word a key does not take (noted, not
 * refused, in a file of a newer schema), a record of one of its DBCs the reader does not take — and bb_note then holds every
 * line it refused, whole (bb_last_error may be cut at BB_ERROR_MAX). */
int bb_load_flags(const char *project_path, const char *interfaces, int flags);
/* What the last bb_load said about the file, one line each: its unknown keys and words, references
 * that resolve only from the working directory, the DBC records it did not read
 * ("u.dbc: not read: SIG_VALTYPE_ × 3"). After a strict load's refusal, the lines it refused;
 * after any other refusal, none. The strings stay valid until the next bb_load. */
int         bb_note_count(void);
const char *bb_note(int i);
int bb_start(void);
int bb_stop(void);
int bb_wait_released(int timeout_ms);  /* 0: free for a start; BB_RELEASING: not within the
                                          timeout (< 0 waits until it is) */
/* bb_wait_ready waits for the run's loops that open a bus — a row's simulated nodes, each UDS
 * node, the default UDS server, each cyclic generator (up once the bus took its first frame; a
 * generator that opens at its first fire is not waited for) — to stop opening: 0 every one is up;
 * BB_ERR none is opening and some failed; BB_ERR_TIMEOUT some are still opening when timeout_ms
 * passed (< 0 waits until none is). bb_last_error names each loop not up, a line apiece
 * ("2 of 6 not up:" then "  CAN1: simulated nodes: cannot open ..."). BB_ERR_STATE before
 * bb_start, or when a bb_stop from another thread ended the wait. bb_start returns before the
 * loops have opened. Reads no state a host serialises: it may wait on any attached thread. */
int bb_wait_ready(int timeout_ms);

/* The loaded project's ENABLED rows, in project order. */
int         bb_channel_count(void);
const char *bb_channel_name(int i);
const char *bb_channel_iface(int i);   /* while started, as the run has it (a hosted DoIP row
                                          moves onto a port this process could bind); otherwise
                                          as the project says */
int         bb_channel_kind(int i);    /* >= 0: an enum bb_kind; only BB_KIND_CAN opens */
int         bb_channel_health_source(int i); /* >= 0: an enum bb_health_source */

/* A bus handle of the host's own on a CAN interface ("inproc:CAN1", "vcan0",
 * "pcan:PCAN_USBBUS1@500000"); a DoIP or SOME/IP endpoint is refused by name. */
int bb_bus_open(const char *iface);                          /* >= 0: the handle */
int bb_bus_send(int h, const bb_frame *f);
int bb_bus_recv(int h, int timeout_ms, bb_frame *out);       /* 0: a frame; BB_NONE: none in
                                                                time; BB_SPENT: see above (only
                                                                with timeout 0); timeout < 0
                                                                waits for a frame */
int bb_bus_health(int h);                                    /* >= 0: an enum bb_health */
int bb_bus_close(int h);  /* a send or recv on another thread ends first (a recv within 20 ms,
                             with BB_ERR_HANDLE); the handle is then closed and its index never
                             reused */

/* The newest frame. bb_bus_watch gives handle h a newest-frame view: a second handle on h's
 * address, opened by the library and read by a thread of its own, keeping the newest frame per id
 * and kind — so it stays current while nothing reads h (a UDS exchange, a flash, a sleep) and
 * whatever h's own queue drops. What h sends is not kept (the view holds what h would read), nor
 * is a remote frame. Watching twice is nothing; bb_bus_close ends the view with the handle.
 * bb_bus_latest copies the newest frame of `id` and kind `ext` (-1: the newer of either kind, 0:
 * 11-bit, 1: 29-bit) into *out — its t_ns when it arrived, its e2e BB_E2E_NONE — reading nothing
 * off h, as of the call (what the view's handle holds queued is kept first, waited for at most
 * 100 ms; on a quiet wire 2 ms at most, a 15.6 ms timer tick on Windows); BB_NONE before the
 * first; BB_ERR_STATE on a handle not watched, BB_ERR once the view's handle failed (its reason);
 * BB_ERR_TIMEOUT when the view's reader had not taken what its handle held queued within those
 * 100 ms (a loaded machine, or a wire faster than the reader) — nothing copied, since the answer
 * would be older than the call: ask again. bb_bus_latest_clear forgets what the view kept, what
 * its handle held queued at the call included (BB_ERR_TIMEOUT likewise, nothing forgotten). Both
 * may come from any thread. */
int bb_bus_watch(int h);
int bb_bus_latest(int h, uint32_t id, int ext, bb_frame *out); /* 0: a frame; BB_NONE: none yet;
                                                                  BB_ERR_TIMEOUT: not as of the
                                                                  call */
int bb_bus_latest_clear(int h);

/* A row's databases: the merge of its `databases:` that the RUN loaded — the one its simulated
 * ECUs encode by and a Lua script's bus.send_message and decode read — from bb_start until
 * bb_stop (BB_ERR_STATE otherwise). `row` is a bb_channel_* index; m is 0 .. bb_message_count - 1,
 * s 0 .. that message's signals - 1. Every call here only reads, and may come from any thread
 * (attached, as ever): one racing bb_stop answers from the run's databases or BB_ERR_STATE.
 *
 * A string goes into the caller's buffer, `cap` bytes with its NUL: the answer is the string's
 * whole length in bytes, so one at or past cap was cut (at a byte) and wants a buffer of the
 * answer + 1. cap 0 (buf may be NULL) asks for the length alone. */
int bb_message_count(int row);                                  /* >= 0: how many */
int bb_message_info(int row, int m, bb_message *out);
int bb_message_name(int row, int m, char *buf, int cap);        /* >= 0: the length */
int bb_signal_info(int row, int m, int s, bb_signal *out);
int bb_signal_name(int row, int m, int s, char *buf, int cap);  /* >= 0: the length */
int bb_signal_unit(int row, int m, int s, char *buf, int cap);  /* >= 0: the length */
int bb_signal_label(int row, int m, int s, int k, uint64_t *raw, double *value, char *buf,
                    int cap);                                   /* >= 0: the label's length;
                                                                   *raw (unless NULL) the key the
                                                                   table gives it — the field's
                                                                   bits, two's complement for a
                                                                   signed signal — and *value
                                                                   (unless NULL) the physical
                                                                   value it names, which a double
                                                                   may not tell from another's
                                                                   past 2^53 */

/* The frame message m sends with signals[i] at the physical values[i] (i < n) and every other
 * signal at raw 0, as bus.send_message encodes it: a name the message does not have is refused,
 * and so is a signal wider than 64 bits, which carries no number (a byte signal's bytes go in
 * through bb_encode_bytes); a value past what the signal's width holds is clamped to the nearer
 * end, NaN encodes as raw 0.
 * out gets the message's id, ext and dlc as len, and in `format` the format its database states
 * (bb_message.format) — fd and brs unset —, so bb_bus_send sends it in that format; where the
 * database states none, the row's or wire's declared one. A host sending it in another sets
 * `format` itself. */
int bb_encode(int row, int m, int n, const char *const *signals, const double *values,
              bb_frame *out);

/* Writes the n bytes b, in payload order, into byte signal `signal` (BB_SIGNAL_BYTES) of message
 * m in f — a frame bb_encode made for m —, leaving every other byte as it is: refused for a name
 * the message does not have, a signal that is not a byte signal, n not its length / 8, or a
 * payload f->len does not hold it in. */
int bb_encode_bytes(int row, int m, const char *signal, const uint8_t *b, int n, bb_frame *f);

/* What a frame says in the row's databases: 0 with *message the message it decodes as (its id and
 * kind, else for an extended frame one of its J1939 PGN), and for each of its signals s < cap
 * values[s] its physical value and active[s] whether the frame carries it (1), or not (0,
 * values[s] 0): a multiplexed signal its switch does not select, a signal whose bits a short
 * payload does not all hold (nor its multiplexor's), or one wider than 64 bits that is not a byte
 * signal. A byte signal the frame carries is active with values[s] 0: its bytes are
 * bb_decode_bytes'. BB_NONE for no message, or a remote frame (no data). The arrays hold `cap`: a
 * message of more signals is refused, with *message set so the host can ask again with arrays of
 * its bb_message.signals. */
int bb_decode(int row, const bb_frame *f, int *message, double *values, uint8_t *active, int cap);

/* Byte signal s (BB_SIGNAL_BYTES) of message m — the message bb_decode answered — in frame f, its
 * bytes in payload order into buf as bb_uds_data's (the answer their whole length, length / 8;
 * past cap they were cut; cap 0 asks for the length alone): refused for a signal that is not a
 * byte signal, or one f does not carry (its payload does not hold it, or its switch does not
 * select it). */
int bb_decode_bytes(int row, const bb_frame *f, int m, int s, uint8_t *buf, int cap);

/* UDS (ISO 14229) on a row: a client over ISO-TP on a CAN row's bus, or over a DoIP row's
 * connection to its entity (ISO 13400: TCP, then routing activation), opened by the rule a Lua
 * script's uds.open opens by (blobly/udsconn), each call one of its helpers — so a host reads
 * answers decoded and failures typed, and never a UDS payload of its own. `row` is a bb_channel_*
 * index. On a CAN row tx / rx point at the ids to use, NULL for the default (0x7E0 / 0x7E8): an
 * id that is not a CAN identifier is refused, and either past 0x7FF makes both 29-bit —
 * bb_uds_open_ext states the width instead (ext 1: 29-bit whatever the ids' numbers, as a node
 * declared 29-bit on small ids is, bb_reach.ext; 0: 11-bit, an id past 0x7FF refused; -1: as
 * bb_uds_open). On a DoIP row the addressing is the row's (tester_address / ecu_address), so tx / rx
 * must be NULL, and ext -1; a
 * denied routing activation is BB_ERR_ROUTING, and a second handle on a row that has one open in
 * this run is refused — one tester address holds one connection to its entity (ISO 13400-2), so
 * the second's routing activation would be denied. The open is bounded: the TCP connect and the
 * routing activation within 7 s in all, the activation answer within 2 s of the connect; a write
 * on the connection within 2 s, after which it is lost. `out` (unless NULL) gets what was opened
 * on (bb_uds_target).
 *
 * ONE THREAD USES A UDS HANDLE at a time, as a bus handle; bb_uds_close may come from another,
 * and ends a call in progress there (BB_ERR_HANDLE) within 20 ms of the wait it is in — a frame
 * already handed to the driver is written first, which the backend's own send timeout bounds. A
 * handle outlives bb_stop (with nothing to answer it, once the run's simulated ECUs are gone):
 * close it.
 *
 * EVERY CALL IS BOUNDED by the client's timing (blobly/uds): the first answer within 1000 ms (a
 * 0x10 answer's P2 can lengthen that, never shorten it), each responsePending (0x78) then waited
 * for the ECU's P2* + 1000 ms, and one request never longer than 120 s from its send. A failure
 * is one of the BB_ERR_* above, its words in bb_last_error; a negative response's NRC is
 * bb_last_nrc's, per thread as the words are.
 *
 * Bytes a call answers (a DID's value, a seed, an answer) go into the caller's buffer, `cap`
 * bytes, and the answer is their whole length: past cap they were cut, and bb_uds_data copies
 * them again, whole, until the handle's next call. cap 0 (buf may be NULL) asks for the length
 * alone. */
int bb_uds_open(int row, const int64_t *tx, const int64_t *rx, bb_uds_target *out);
                                       /* >= 0: the handle; BB_ERR_STATE outside a run, whose
                                          rows it opens on (a hosted DoIP row's moved port);
                                          a DoIP handle's calls refuse with it once its run has
                                          stopped */
int bb_uds_open_ext(int row, const int64_t *tx, const int64_t *rx, int ext, bb_uds_target *out);
                                       /* bb_uds_open with the ids' width stated: ext -1, 0 or 1,
                                          anything else BB_ERR */
int bb_last_nrc(uint8_t *nrc);  /* 0 with *nrc the NRC when the calling thread's last call failed
                                   with BB_ERR_NEGATIVE, BB_NONE otherwise; like bb_last_error it
                                   changes nothing, so it answers after the handle is gone */
int bb_last_routing(uint8_t *code, uint16_t *tester); /* 0 with the routing activation response
                                   code and the tester address it was asked for, when the calling
                                   thread's last call failed with BB_ERR_ROUTING; BB_NONE
                                   otherwise. Per thread, as bb_last_nrc */
int bb_doip_routing_name(int code, char *buf, int cap);  /* ISO 13400-2's meaning of a routing
                                                            activation response code */
int bb_doip_routing_hint(int code, int tester, char *buf, int cap); /* what a tester asking as
                                   `tester` can do about a denial with `code`; "" where there is
                                   nothing to add to its name */
int bb_uds_close(int u);
int bb_uds_cancel(int u);  /* from any thread: the call in progress on u ends within 20 ms of the
                              wait it is in — a frame already handed to the driver is written first —
                              with BB_ERR_CANCELLED (bb_flash_program: BB_ERR_FLASH, as
                              bb_flash_cancel's). Nothing when no call is in progress: a cancel asked
                              just before a call begins is not seen by it, so a host asks again until
                              the call has returned — and starts no other call on u meanwhile, which
                              a cancel still being asked would end too */
int bb_uds_replaces(int u);  /* u's connection replaces an earlier one the host had (a client
                                reopened after a stop): on DoIP a 0x27 key is then refused until
                                its level's seed is answered on this connection, as after the
                                library reopens a lost one itself; nothing on CAN */
int bb_uds_last(int u, bb_uds_exchange *out, uint8_t *request, int request_cap, uint8_t *answer,
                int answer_cap);                            /* 0, with the handle's last exchange
                                                               (its bytes cut at the caps, the
                                                               struct saying their lengths), or
                                                               BB_NONE before its first */
int bb_uds_data(int u, uint8_t *buf, int cap);             /* the last call's bytes, again
                                                               (none after a call that failed or
                                                               answers none) */
int bb_uds_raw(int u, const uint8_t *req, int n, uint8_t *buf, int cap); /* the positive answer,
                                                                            its SID included */
int bb_uds_raw_suppressed(int u, const uint8_t *req, int n); /* req's sub-function sent with
                                                                suppress-positive-response: 0 when
                                                                no positive answer came (a quiet P2
                                                                is success), BB_ANSWERED when one
                                                                did; a refusal is an error */
int bb_uds_session(int u, int session, uint8_t *buf, int cap); /* 0x10: the answer after its SID —
                                                                  the session, then its timing.
                                                                  A sub-function with the
                                                                  suppress bit (0x80) is refused
                                                                  here and by reset and
                                                                  comm_control: no answer would
                                                                  come (bb_uds_raw_suppressed) */
int bb_uds_tester_present(int u);                           /* 0x3E 00 */
int bb_uds_read_did(int u, int did, uint8_t *buf, int cap); /* 0x22: the DID's value */
int bb_uds_write_did(int u, int did, const uint8_t *data, int n); /* 0x2E */
int bb_uds_reset(int u, int kind, uint8_t *buf, int cap);   /* 0x11: the answer after its SID */
int bb_uds_comm_control(int u, int control, int comm_type); /* 0x28 */
int bb_uds_dtc_setting(int u, int on);                      /* 0x85: on (1) or off (0) */
int bb_uds_clear_dtcs(int u, int group);                    /* 0x14: a DTC or a group, 24 bits
                                                               (0xFFFFFF: all) */
int bb_uds_routine(int u, int rid, const uint8_t *option, int n, int control, uint8_t *buf,
                   int cap);         /* 0x31: control 1 start, 2 stop, 3 results (any other
                                        refused), option the record after the identifier; the
                                        answer after the echoed control and identifier — the
                                        routine's info and status record */
int bb_uds_io_control(int u, int did, int parameter, const uint8_t *state, int sn,
                      const uint8_t *mask, int mn, uint8_t *buf, int cap);
                                     /* 0x2F: parameter 0 return control, 1 reset to default,
                                        2 freeze, 3 short-term adjustment (any other refused),
                                        then the control state and enable mask; the answer after
                                        the echoed DID and parameter (BB_ERR_UNDECODABLE when the
                                        parameter is not echoed) */
int bb_uds_read_memory(int u, uint64_t address, uint64_t size, int address_bytes, int size_bytes,
                       uint8_t *buf, int cap);
                                     /* 0x23: size bytes at address, the two as wide as
                                        address_bytes and size_bytes (1..8 each; a value its
                                        width cannot hold, or a size of 0, refused); the bytes
                                        read — BB_ERR_UNDECODABLE when the answer is not size
                                        bytes */
int bb_uds_write_memory(int u, uint64_t address, const uint8_t *data, int n, int address_bytes,
                        int size_bytes); /* 0x3D: data at address, as wide as 0x23's */
int bb_uds_security_seed(int u, int level, uint8_t *unlocked, uint8_t *buf, int cap);
                                       /* 0x27 at an odd level (an even one is refused): the
                                          seed; *unlocked (unless NULL) 1 when it is all zeros,
                                          ISO 14229-1's "already unlocked", for which no key is
                                          to be sent */
int bb_uds_security_key(int u, int level, const uint8_t *key, int n); /* 0x27 at an even level
                                                                         (the seed's + 1; odd
                                                                         refused) */
int bb_uds_authenticate(int u, int level, const uint8_t *seed, int n);
                                       /* 0x29 Authentication (ACR, Ed25519) on an ECU that unlocks
                                          that way (blobly_emb [uds] access = "authentication"):
                                          0x29 05 naming `level` (1..8), then 0x29 06 carrying the
                                          tester's Ed25519 signature, with `seed` (32 bytes; NULL and
                                          0 = the dev tester key, the one auth_keys "reference"
                                          trusts), over the application message: a context, the
                                          level and the challenge, never the bare challenge.
                                          A refusal is BB_ERR_NEGATIVE (NRC 0x58 a wrong key, 0x36
                                          the last one, 0x37 the lockout) */
int bb_tester_seed(const char *spec, uint8_t *buf, int cap); /* a tester seed as a key spec names
                                       it: NULL or "reference" the dev tester seed, 64 hex
                                       characters, or a seed file's path; the 32 bytes, refused
                                       with the reason (a hex spec of another length names it;
                                       "" names no key and is refused) */
int bb_reference_key(const uint8_t *seed, int n, uint8_t *buf, int cap); /* blobly_net's
                                       reference key for a seed (each byte XOR 0xFF): the key the
                                       simulated ECUs accept */
int bb_nrc_name(int nrc, char *buf, int cap);  /* ISO 14229-1's name for a negative response
                                                  code, a string into the buffer as
                                                  bb_message_name's */

/* DTCs (0x19) as a model: a call answers how many entries the ECU gave, and its accessors read
 * them from the handle until its next call that asks the ECU anything (a failed one included).
 * `mask` is a status mask (0xFF: any bit), `code` a 24-bit DTC (bb_dtc_code from a name),
 * `record` a record number (0xFF: all). A
 * snapshot DID's size, which the answer does not carry, is learned by reading the DID (0x22)
 * once; bb_uds_did_size states it for one that cannot be read. */
int bb_uds_dtcs(int u, int mask);            /* 0x19 02: >= 0, how many DTCs have a bit of mask */
int bb_uds_supported_dtcs(int u);            /* 0x19 0A: >= 0, how many the ECU supports */
int bb_uds_dtc(int u, int i, bb_dtc *out);   /* DTC i of the last 0x19 02 / 0A */
int bb_uds_dtc_count(int u, int mask, uint8_t *availability); /* 0x19 01: >= 0, the count */
int bb_uds_snapshot_ids(int u);              /* 0x19 03: >= 0, how many (DTC, record) */
int bb_uds_snapshot_id(int u, int i, uint32_t *code, uint8_t *record);
int bb_uds_snapshot(int u, int code, int record, bb_dtc *dtc); /* 0x19 04: >= 0, how many
                                                                  records; *dtc its status */
int bb_uds_snapshot_record(int u, int r, uint8_t *number);     /* >= 0, how many DIDs */
int bb_uds_snapshot_did(int u, int r, int d, uint16_t *id, uint8_t *buf, int cap); /* the value */
int bb_uds_extended(int u, int code, int record, bb_dtc *dtc, bb_counters *counters);
                                             /* 0x19 06: >= 0, how many records */
int bb_uds_extended_record(int u, int k, uint8_t *number, uint8_t *buf, int cap); /* its bytes */
int bb_uds_did_size(int u, int did, int n);  /* a snapshot DID is n bytes */
int bb_uds_ext_record_size(int u, int record, int n); /* an extended record is n bytes (blobly_emb's
                                                         0x01..0x03 are known) */
int bb_dtc_name(int code, char *buf, int cap);         /* SAE J2012's display: U0121-00 */
int bb_dtc_code(const char *name, int *code);           /* 0, *code the name's ("U0121-00", or
                                                           "U0121" for failure type 00, either
                                                           case); BB_NONE for no DTC name */
int bb_dtc_status_bit(int k, uint8_t *mask, char *buf, int cap); /* ISO 14229-1's status bit k
                                                                    of the byte (0 testFailed ..
                                                                    7), its mask and name */

/* Functional addressing on a CAN row (ISO 14229-2 / 15765-2): `req` goes out ONCE, a Single
 * Frame (7 bytes at most) on id `id`, and each of the n handles (one at least) — opened on this
 * row in this run (BB_ERR_STATE before bb_start, or for a handle of an earlier run) — answers on
 * its own response id, a multi-frame answer included. out[i] is handles[i]'s reply; window_ms
 * bounds each target's first answer (0: 1000), a responsePending its P2* after. One thread uses
 * those handles for the call, and a close of any of them ends it. A DoIP row is
 * bb_uds_functional_doip's. */
int bb_uds_functional(int row, int64_t id, const int *handles, int n, const uint8_t *req, int len,
                      int window_ms, bb_functional_reply *out);
/* Functional addressing on a DoIP row (ISO 13400-2): `req` goes out on handle u's connection to
 * the functional logical address *address (NULL: 0xE400), and the entity the connection reaches
 * answers from its own address — one connection is one entity, so one reply, *out, its answer the
 * handle's bb_uds_data. window_ms bounds the first answer (0: 1000), a responsePending its P2*
 * after; a close of the handle ends it. BB_ERR_STATE for a handle of an earlier run, or after
 * bb_stop. */
int bb_uds_functional_doip(int u, const int64_t *address, const uint8_t *req, int len,
                           int window_ms, bb_functional_reply *out);
int bb_uds_reply_error(int u, char *buf, int cap);  /* why the handle's last functional reply
                                                      failed; "" when it did not. A functional
                                                      request leaves each target's bb_uds_last
                                                      BB_NONE: its reply is out[i] */

/* DoIP discovery (ISO 13400-2 vehicle identification), as the Lua doip.discover and doip.listen.
 *
 * bb_doip_endpoint is DoIP row `row`'s endpoint as the run has it (a hosted entity's port is the
 * run's): its host into the buffer, as bb_message_name's, its port into *port; BB_ERR_STATE before
 * bb_start, BB_ERR for a row that is not DoIP. bb_doip_listener is where to listen for that row's
 * announcements: on its port (a `port` other than 0 that contradicts it is refused) and, when its
 * address is IPv6 or ip6 is 1, over IPv6. A host resolving a row reads these under its own state
 * serialisation, then does the waiting below, which touches no state, from any (attached) thread.
 *
 * bb_doip_discover asks the entity at host:port who it is and waits at most timeout_ms: 0 with
 * *out filled (its source the answer's sender), BB_ERR_TIMEOUT when none came, BB_ERR for an
 * endpoint that cannot be asked.
 *
 * bb_doip_listen hears the announcements entities send unasked, for window_ms, on port `port`
 * (0: 13400) over IPv4, or over IPv6 (joining ff02::1) when ip6 is 1. Nothing is queued for a
 * listener that is not there, so it hears only what is sent within its window. Answers how many
 * it heard (>= 0), every one, in the order heard, the first `cap` of them in out[]. A listener in
 * this process holding the port exclusively (a SOME/IP row) is a refusal; ISO 13400 puts every
 * tester and entity on one discovery port, so DoIP listeners share it. */
int bb_doip_endpoint(int row, char *host, int cap, int *port);    /* >= 0: the host's length */
int bb_doip_listener(int row, int port, int ip6, int *use_port, int *use_ip6);
int bb_doip_discover(const char *host, int port, int timeout_ms, bb_doip_announcement *out);
int bb_doip_listen(int port, int window_ms, int ip6, bb_doip_announcement *out, int cap);

/* Faults, signal values and E2E: the rules the Lua prelude's sim.* and e2e.* ask
 * (cmd/libblobly/sim.v).
 *
 * bb_sim_fault arms a fault on a simulated node's message on row `row` of the run (from bb_start
 * until bb_stop, BB_ERR_STATE otherwise; any thread). `kind` is "drop", "bad_crc",
 * "freeze_counter" or "out_of_range"; "clear" lifts the message's fault. `ms` > 0 ends it after
 * that long, 0 or less leaves it until cleared. `signal` (NULL or "": one is chosen) is the one
 * out_of_range forces past its declared range; for bad_crc and freeze_counter it names the E2E
 * window the fault acts on (bb_e2e_group_name's name; NULL or "": every window). A fault that could not take effect is refused with
 * BB_ERR, as Lua refuses it: a DoIP or SOME/IP row, an unknown kind, a node not simulated on
 * the row, a message `node` does not send, bad_crc where it stamps no checksum, freeze_counter where it stamps no E2E counter,
 * out_of_range where no signal can carry a value outside its range. The faults are the process's,
 * and a bb_start clears them. bb_sim_clear_faults lifts every one. */
int bb_sim_fault(int row, const char *node, const char *message, const char *kind, int ms,
                 const char *signal);
int bb_sim_clear_faults(void);
/* bb_sim_set holds `signal` of a simulated node's `message` on row `row` of the run at the physical
 * `value` from its next frame, until changed or cleared (from bb_start until bb_stop, BB_ERR_STATE
 * otherwise; any thread). It goes over the node's own source for that signal and under its E2E
 * protection, so the checksum covers it; the other signals, the cycle and the alive counter stay
 * as they are. Refused with BB_ERR, nothing set: a DoIP or SOME/IP row, a node not simulated on
 * the row, a message `node` does not send, a signal the message does not have, the E2E counter or
 * checksum (protection overwrites it), a signal past the payload, a value that is not finite or
 * past what the signal's width holds (past its declared range is not refused). bb_sim_clear lets
 * go of `signal` (NULL or "": every signal of the message), refused as bb_sim_set refuses a node,
 * message or signal; bb_sim_clear_signals lets go of every one. The values are the process's, and
 * a bb_start clears them; bb_sim_clear_faults leaves them. */
int bb_sim_set(int row, const char *node, const char *message, const char *signal, double value);
int bb_sim_clear(int row, const char *node, const char *message, const char *signal);
int bb_sim_clear_signals(void);

/* AUTOSAR E2E Profile 1 for a frame of n bytes the host built, computed as the simulation stamps
 * it: CRC-8 poly 0x1D, start 0, no final XOR, over the Data ID bytes `mode` names (NULL or "" is
 * "both": low then high; "low"; "alt": low for an even counter, high for an odd one), then every
 * byte but the CRC's. `data_id` is 0..0xFFFF; crc_pos and counter_pos are distinct bytes of the
 * frame, the counter in counter_pos's low nibble. Anything else is refused with BB_ERR. */
int bb_e2e_p01_crc(const uint8_t *data, int n, int data_id, int crc_pos, int counter_pos,
                   const char *mode);                            /* >= 0: the CRC byte */
int bb_e2e_p01_protect(uint8_t *data, int n, int data_id, int crc_pos, int counter_pos,
                       int counter, const char *mode);           /* in place: `counter` (0..14)
                                                                    into counter_pos's low nibble,
                                                                    then the CRC at crc_pos */
/* AUTOSAR E2E Profile 5 for a frame of n bytes the host built, computed as the simulation stamps
 * it: CRC-16/CCITT-FALSE (poly 0x1021, start 0xFFFF, no final XOR) over every byte but the CRC's
 * own two, then the Data ID low byte and high byte. The header is 3 bytes at `offset`: the CRC
 * low byte, its high byte, the 8-bit counter. `data_id` is 0..0xFFFF and the header lies in the
 * frame; anything else is refused with BB_ERR. */
int bb_e2e_p05_crc(const uint8_t *data, int n, int data_id, int offset); /* >= 0: the CRC */
int bb_e2e_p05_protect(uint8_t *data, int n, int data_id, int counter,
                       int offset);                              /* in place: `counter` (0..255)
                                                                    at offset + 2, then the CRC at
                                                                    offset, low byte first */
/* E2E on a row's frames (cmd/libblobly/e2e.v), the rules the Lua prelude's frame.e2e and
 * bus.send_message follow (blobly/sim e2e_script.v). From bb_start until bb_stop (BB_ERR_STATE
 * otherwise).
 *
 * bb_e2e_attach binds handle h to row `row` of the run: each frame bb_bus_recv reads on it from then
 * on carries its verdict in bb_frame.e2e, by its message's E2E on the row — the row's verify: entry
 * for it, else what its database declares (E2ECounterSignal, E2ECrcSignal, E2EProfile, E2EDataId);
 * a simulated node's protect: entry is its own word as a sender, not a receiver's contract. The
 * CRC; the counter against the frame of that id the handle read before it (so one it missed makes
 * the next a skip); and the time since the last valid frame (its CRC right, its counter new: not a
 * repeat, nor Profile 1's 15) against the message's E2ETimeout, measured between the frames' own
 * receive stamps in one clock domain (SocketCAN's kernel stamp, the CAN bridge's clock), never
 * their placement on the host's clock — a frame with no stamp (a software bus, an adapter that
 * reads none) is never late, and a valid one ends the gap being measured. Answers how many of the
 * row's messages are judged; 0 binds nothing. On the thread that uses the handle; the binding is
 * the run's, and a handle kept past bb_stop reads BB_E2E_NONE until it is attached again.
 *
 * bb_e2e_stamp writes message m's DECLARED E2E (its database's, as a simulated sender stamps it)
 * into f, m's frame from bb_encode: the counter the next of the run's sends of m by name on the row,
 * from 0, then the CRC over f's bytes; BB_NONE, f unchanged, where m declares none. A declaration
 * that cannot be applied (an unknown profile, a CRC signal that is not one byte ...) is refused with
 * BB_ERR rather than left unstamped, and so is a frame shorter than m's payload. A send that fails
 * after its stamp has still used its counter, as AUTOSAR's protect counts each frame it protects.
 * Any thread. */
int bb_e2e_attach(int h, int row);               /* >= 0: how many messages are judged */
/* A message may be protected in several WINDOWS, a signal group's bytes each with its own CRC,
 * counter and Data ID (a DBC's E2E attributes at SG_ scope, or protect:/verify: entries naming
 * offset: and length:); bb_frame.e2e is then the worst of their verdicts (truncated, then bad_crc,
 * timeout, skipped, repeated). bb_e2e_groups is how many windows the last frame bb_bus_recv read on
 * h was judged in (0 where it was not judged), bb_e2e_group_name window i's name (its signal
 * group's, else the message's; into the caller's buffer as bb_message_name's) and
 * bb_e2e_group_verdict its verdict, an enum bb_e2e. On the handle's own thread. */
int bb_e2e_groups(int h);                        /* >= 0: how many windows */
int bb_e2e_group_name(int h, int i, char *buf, int cap); /* >= 0: the length */
int bb_e2e_group_verdict(int h, int i);          /* >= 0: an enum bb_e2e */
/* bb_framing_attach binds handle h to row `row` of the run (BB_ERR_STATE before bb_start; BB_ERR
 * for a row of another wire than the handle's): a frame bb_bus_send sends on it from then on with
 * fd 0 and no format stated goes out in that row's format, as the loaded project declares it at
 * the send — FD (BRS where its data rate differs) for an enabled `canfd` row, which on a wire an
 * enabled `can` row also names is the only declaration it has; one with fd set, or a format
 * stated, is sent as it says. 1: the row
 * raises frames to FD now, 0: it is classic. On the handle's own thread. */
int bb_framing_attach(int h, int row);
int bb_e2e_stamp(int row, int m, bb_frame *f);

/* SOME/IP, as the Lua someip.send, someip.call and someip.listen (blobly/someip). None needs a
 * started project but listening on a row's endpoint; each blocks for its window or wait, touches
 * no state, and may come from any (attached) thread. A destination is an IPv4 "host:port"; the
 * local `port` is bound on the IPv4 wildcard, claimed like every listener of this process (one
 * held by a SOME/IP row, a script or another call is refused, since two sockets on one UDP port
 * split its stream).
 *
 * bb_someip_send sends msgs[0..n-1] to `to` FROM local `port` (0: 30491, for a call too; one
 * socket both ways: a node with a static peer endpoint answers only the port it was addressed
 * from), then hears that port for window_ms. bb_someip_call sends one request and waits at most
 * timeout_ms (more than 0) for the RESPONSE or ERROR mirroring its Request ID from `to` — an ERROR
 * is an answer, its return code in the message; events, other senders and stale replies are
 * skipped; BB_ERR_TIMEOUT when none came.
 * A call refuses an event id, client 0 and any type but a request. bb_someip_listen hears for
 * window_ms what the network already carries on `host` (NULL or "": the wildcard) and `port` (0:
 * 30490), joining `group` (NULL or "": none) on the interface `group_iface` names — an interface
 * name or an address it holds (NULL or "": the default interface; one this host does not have is
 * refused, naming the ones it has). Nothing is sent or subscribed to. bb_someip_listener is where
 * SOME/IP row `row` of the run listens: its bind host into `host` (as bb_message_name's), its port
 * into *use_port, its group into `use_group` (refused when it does not fit gcap) and the interface
 * it joins on into `use_iface` (likewise, icap; "" the default) — a `port` (0: the row's), `group`
 * or `group_iface` (NULL or "": the row's) that contradicts the row is refused; BB_ERR_STATE
 * before bb_start. A host resolves a row under its own state serialisation, then
 * listens outside it, as for DoIP.
 *
 * Each answers a CAPTURE (>= 0): bb_someip_count says how many messages it holds (and, into
 * *malformed, how many datagrams could not be read to the end), bb_someip_message copies message
 * i out (its payload into buf, as bb_uds_data's: answers its length), and bb_someip_free lets it
 * go. A call's capture holds its answer. */
int bb_someip_send(int port, const char *to, const bb_someip_out *msgs, int n, int window_ms);
int bb_someip_call(int port, const char *to, const bb_someip_out *req, int timeout_ms);
int bb_someip_listener(int row, int port, const char *group, const char *group_iface, char *host,
                       int hcap, int *use_port, char *use_group, int gcap, char *use_iface,
                       int icap);                                 /* >= 0: the host's length */
int bb_someip_listen(const char *host, int port, const char *group, const char *group_iface,
                     int window_ms);
int bb_someip_count(int capture, int *malformed);                 /* >= 0: the messages */
int bb_someip_message(int capture, int i, bb_someip_msg *out, uint8_t *buf, int cap);
int bb_someip_free(int capture);

/* Flashing a blobly_emb bootloader (blobly/flash: 0x10 02, 0x29, erase, 0x34/0x36/0x37, check,
 * 0x11 — the session cmd/flash and the Lua flash.program run), on a UDS handle.
 *
 * bb_flash_open is bb_uds_open with the bootloader's default ids, 0x7B0 / 0x7B8. bb_flash_program
 * runs the session over handle `u` — the image's `n` bytes (a raw image gets its header here, a
 * BLBT .img goes as it is) — and fills *out; a failed step answers its UDS failure, named, and the
 * session's own verdicts BB_ERR_FLASH. It holds the handle for the whole transfer: another call
 * on it waits. bb_flash_cancel, from another thread, stops a flash in progress on `u` before its
 * next block, its waits ended within 20 ms, and the image is never checked or marked valid.
 *
 * bb_boot_sim starts a simulated blobly_emb bootloader on CAN row `row` of the run, to rehearse a
 * flash with no board: it hears requests on `tx` and answers on `rx` (the tester's ids, NULL for
 * 0x7B0 / 0x7B8), strict where a real one is — 0x29 verifies the proof against the dev tester key,
 * erase is refused before it, the check routine answers from the CRC the image header states.
 * Answers a handle; bb_boot_sim_stop stops it and says what it was asked. bb_stop stops it too (its
 * report is still bb_boot_sim_stop's), so none answers into the next run. */
int bb_flash_defaults(bb_flash_opts *opts);
int bb_flash_open(int row, const int64_t *tx, const int64_t *rx, bb_uds_target *out);
int bb_flash_program(int u, const uint8_t *image, int n, const bb_flash_opts *opts,
                     bb_flash_report *out);
int bb_flash_cancel(int u);
int bb_boot_sim(int row, const int64_t *tx, const int64_t *rx);
int bb_boot_sim_stop(int sim, bb_boot_report *out);
/* The CAN bridge (docs/wsl_bridge.md): on Windows, `canbridge` run inside a WSL distribution
 * carries that distribution's CAN interfaces to this process, as `bridge:<distribution>/<interface>`
 * rows. Opening such a row (bb_bus_open, bb_start) starts its bridge and waits for it; these calls
 * do it explicitly, as the GUI's Discover dialog does. A bridge on another machine dials in to the
 * listener BLOBLY_BRIDGE_LISTEN asks for at bb_init (docs/wsl_bridge.md, "A bridge on the LAN"),
 * as `bridge:<its name>/<interface>`, on any platform; opening one waits up to 20 s for it to dial
 * in. STARTING a bridge is Windows-to-WSL: elsewhere there are no distributions and
 * bb_bridge_start is refused, saying so. Lists are one string, an entry per
 * line, into the caller's buffer as bb_message_name's. Every call but bb_bridge_stop may come from
 * any (attached) thread.
 *
 * bb_bridge_start launches the bridge (as root, so it can create vcan0/vcan1) unless it is
 * connected or starting, and returns once it is launched: bb_bridge_state follows it from there.
 * The `canbridge` it runs is bb_bridge_program's, else one on the distribution's PATH.
 * bb_bridge_stop disconnects a connected bridge, which ends it, and returns once it has gone (every
 * handle open on it fails); a bridge that is not connected, or a run that is started, is
 * BB_ERR_STATE, and a bridge whose connection was cut but did not end within 2 s BB_ERR_TIMEOUT. A bridge still starting cannot be stopped: it is reachable only once it dials in. */
int bb_wsl_distros(char *buf, int cap);           /* >= 0: the length; the installed distributions */
int bb_bridge_program(char *buf, int cap);        /* >= 0: the length of the path of the canbridge a
                                                     start runs (beside the library, then beside the
                                                     executable); "" when there is none */
int bb_bridge_start(const char *distro);
int bb_bridge_state(const char *distro, int *state, char *why, int cap); /* >= 0: the length of
                                                     the reason (failed only, "" otherwise);
                                                     *state an enum bb_bridge_state */
int bb_bridge_rows(const char *distro, char *buf, int cap); /* >= 0: the length; the connected
                                                     bridge's interfaces, "bridge:<distro>/vcan0" */
int bb_bridge_stop(const char *distro);
/* Bus metrics (bb_busload, bb_diagnostics above): from the thread that uses the handle. */
int bb_bus_load(int h, bb_busload *out);
int bb_bus_diagnostics(int h, bb_diagnostics *out);
/* The controller's transmit and receive error counters (TEC, REC) as it last reported them
 * (transport.ErrorCounters): 0 with *tx and *rx set, BB_NONE where the backend cannot say (a
 * software bus, PCAN, the CAN bridge, or a SocketCAN or Vector wire that has carried no error
 * frame or chip state yet; like bb_bus_health, those two move only while the handle is read). */
int bb_bus_error_counters(int h, int *tx, int *rx);
/* Generators: the project's `senders:` in the run (blobly/headless generators.v), as the Lua
 * gen.* has them — every CAN row's, a disabled row's included, in project order, `g` 0 ..
 * bb_gen_count - 1. From bb_start until bb_stop (BB_ERR_STATE otherwise, and for a call a stop
 * overtook); any (attached) thread. The run sends every generator and background sender on a wire
 * from ONE loop and one send-only handle for that wire; a generator joins it with the run if it
 * is cyclic, else at its first fire or start.
 *
 * bb_gen_fire sends its current frame once and returns once the bus took it — generator g of run
 * `run` (bb_gen_run's number, 0 for whichever is started: BB_ERR_STATE when another run is, so a
 * host need hold no lock of its own across the wait for a stop and start not to move the index):
 * BB_ERR for a bus
 * that refused it (a listen-only row) or a generator with nothing to send on, BB_ERR_TIMEOUT when
 * its bus did not take it by until_ns (bb_now_ns's clock: an absolute deadline, so time spent
 * reaching the call counts; 0 or less, or past 5 s from now: 5 s from now; a first fire opens the
 * bus) — the message says whether it went out: a fire its loop had not taken by the deadline is
 * never sent, one it answered past it did go out. A stop that overtakes a fire is BB_ERR_STATE,
 * whatever became of the frame. bb_gen_start sends it on its
 * cycle from now — `cycle_ms`, or its own when 0 (refused when it has none) — and bb_gen_stop ends
 * that. bb_gen_cycle sets the cycle (1 .. 3600000 ms), from its next frame. bb_gen_set sends
 * `signal` at the static `value` from its next frame (its value source dropped), bb_gen_source
 * from the value source *w; a signal its message does not have (or whose payload does not hold
 * it), a raw frame's, a non-finite value
 * and a source that cannot be evaluated (an unknown type, a zero period or count) are refused. A
 * signal the generator did not list is added.
 *
 * bb_gen_signals answers a LISTING (>= 0, the Interfaces block's: bb_listing_count, then
 * bb_listing_free) of the signals generator g lists, each once, as its next frame takes them
 * (none for a raw frame), read row by row with bb_gen_signal_info and bb_gen_signal_text.
 * bb_gen_unset takes `signal` off its list (refused when it lists none of that name, or sends a
 * raw frame), so from its next frame the message's template holds it. bb_gen_data copies a raw
 * generator's payload into buf (nothing for a message's) and answers its whole length;
 * bb_gen_set_data sends `len` bytes of `data` from its next frame — refused for a message's
 * generator, past what a frame on its wire carries (8 bytes, 64 where the row or the wire is
 * CAN-FD), and past 8 bytes for a length no CAN-FD DLC expresses. A host that waits for an edit to reach the wire reads bb_generator.applied until it is
 * 1. */
int bb_gen_count(void);                                  /* >= 0: how many */
int bb_gen_find(const char *name);                       /* >= 0: the generator `name` names —
                                                            its name or "channel/name"; BB_ERR for
                                                            none, or one two answer to (then by
                                                            index) */
int bb_gen_info(int g, bb_generator *out);
int bb_gen_text(int g, int which, char *buf, int cap);   /* >= 0: the length; which is an enum
                                                            bb_gen_text */
int bb_gen_run(int64_t *run);                            /* the run's number: a fire names it */
int bb_gen_fire(int g, int64_t run, int64_t until_ns);
int bb_gen_start(int g, int cycle_ms);
int bb_gen_stop(int g);
int bb_gen_cycle(int g, int cycle_ms);
int bb_gen_set(int g, const char *signal, double value);
int bb_gen_source(int g, const char *signal, const bb_wave *w);
int bb_gen_signals(int g);                               /* >= 0: a listing */
int bb_gen_signal_info(int list, int i, bb_gen_signal *out);
int bb_gen_signal_text(int list, int i, int which, char *buf, int cap);  /* >= 0: the length;
                                                            which is an enum bb_gen_signal_text */
int bb_gen_unset(int g, const char *signal);
int bb_gen_data(int g, uint8_t *buf, int cap);           /* >= 0: the payload's whole length */
int bb_gen_set_data(int g, const uint8_t *data, int len);

/* Replay and recording to a file (blobly/replay), as the Lua replay.start and record.start.
 *
 * bb_replay_start plays a recording onto CAN rows rows[0..n-1] of the run, on one clock, by
 * blobly/player: the ECU under test subtracted by DBC sender as each row's replay: block (or
 * opts->exclude) says, what *opts leaves to the rows their replay: blocks deciding. Refused with
 * BB_ERR where it would play something else than asked (no source, a recorded bus that does not
 * resolve, an exclusion no row's database declares, two rows on one recorded or live bus, nothing
 * left to play, rows disagreeing about a source, speed or loop *opts does not settle);
 * BB_ERR_STATE before bb_start. Answers a handle. bb_replay_pause, _seek, _speed and _loop are
 * applied before they return (bb_replay_status then says so); bb_replay_wait waits at most
 * timeout_ms (negative: for ever) for a non-looping replay to run out or the replay to be stopped:
 * 0 when it did, BB_NONE when not. bb_replay_stop stops it, lets its buses go and reads its last
 * status; the handle stays readable (status, error, notes) and refuses a control. bb_stop stops
 * every replay too, so none plays into the next run. Start and stop are state calls; the rest may
 * come from any (attached) thread.
 *
 * bb_record_start writes what rows rows[0..n-1] carry to the candump .log at `path` (created or
 * truncated), a line per frame as it is read: `(t) <row name> <id>#<data> T` for a frame this
 * process sent, R for the rest, t the host's monotonic clock in seconds. Two rows on one wire are
 * refused (each frame would be written twice), and so are two rows of one name (their lines could
 * not be told apart); an existing file is truncated only once the rows' buses are open.
 * bb_record_stop ends it and fills *out, the handle staying readable; BB_ERR when a write or a
 * receive failed on the way, or a reader or a send did not finish within 2 s (the file keeps what
 * was written before), *out still filled. bb_stop stops every recording too (what went wrong with
 * one is then its bb_record_stop's to say: the error is kept on its handle), and a replay or a
 * recording still letting go of its buses holds the process as a run's loop does (BB_RELEASING,
 * bb_wait_released). */
int bb_replay_defaults(bb_replay_opts *opts);
int bb_replay_start(const int *rows, int n, const bb_replay_opts *opts);
int bb_replay_notes(int r, char *buf, int cap);   /* >= 0: the length; what the plan kept and
                                                     withheld per row, a line each */
int bb_replay_pause(int r, int paused);           /* 1 pause, 0 resume */
int bb_replay_seek(int r, double position_s);
int bb_replay_speed(int r, double speed);
int bb_replay_loop(int r, int on);
int bb_replay_status(int r, bb_replay_info *out);
int bb_replay_error(int r, char *buf, int cap);   /* >= 0: the length; the first failed send */
int bb_replay_wait(int r, int timeout_ms);
int bb_replay_stop(int r, bb_replay_info *out);
int bb_record_start(const int *rows, int n, const char *path);
int bb_record_counts(int h, bb_record_report *out);
int bb_record_stop(int h, bb_record_report *out);
#endif /* BB_FROM_V */

/* Raw ISO-TP, UDS timing and the DoIP retarget (isotp.v, udstiming.v).
 *
 * A raw ISO-TP channel (ISO 15765-2) carries whole messages on a CAN row's request / response id
 * pair with no UDS on top — a proprietary protocol over ISO-TP, or a malformed UDS request and the
 * bytes that come back: the engine's software ISO-TP (blobly/isotp), the channel a UDS handle rides,
 * opened by the same rule (blobly/udsconn) on a CAN row of the run (BB_ERR_STATE before bb_start).
 * Both ids are given (no default pair), either past 0x7FF makes both 29-bit, and `out` (unless NULL)
 * gets them. Normal addressing, sent in 8-byte frames padded with 0x00 (FD on a row the project
 * declares CAN-FD) unless its settings say a longer TX_DL (below), and received in frames of any
 * length the sender chose (a CAN-FD Single Frame behind the escape length, a First Frame of up to 64
 * bytes and Consecutive Frames as long): a message is 1 .. 65535 bytes, past 4095 its First Frame giving the
 * 32-bit length (ISO 15765-2:2016), sent and received. As a receiver it asks for no pacing (Flow Control
 * CTS, block size 0, STmin 0) unless its settings say otherwise (below); as a sender it honours the
 * receiver's.
 * Handles as a UDS handle's: one thread uses one at a time, bb_isotp_close may come from another and
 * ends a send or receive in progress there (BB_ERR_HANDLE) within 20 ms of the wait it is in; a
 * handle outlives bb_stop. Open one handle per id pair: two on one rx (a UDS handle's included) each
 * answer a First Frame with a Flow Control of their own.
 *
 * bb_isotp_send returns once the message is on the wire: a Single Frame at once, a longer one after
 * the receiver's Flow Control, each awaited for 1000 ms (N_Bs) and the transfer 120 s for every 4095 bytes —
 * BB_ERR_TIMEOUT when none came, BB_ERR for a message it cannot carry (empty, past 65535 bytes) or a
 * listen-only row, BB_ERR_CARRIER for the bus or the transfer failing (the receiver's overflow, too
 * many waits). bb_isotp_recv waits at most timeout_ms (0: one look at what is queued; less than 0 is
 * refused) for the next whole message on rx and answers its length, its bytes into the buffer as
 * bb_uds_data's (bb_isotp_data copies them again, whole, until the next receive); BB_ERR_TIMEOUT when
 * nothing whole came — a transfer begun is kept, and the next receive goes on with it, given up after
 * 1000 ms with no Consecutive Frame (N_Cr: BB_ERR_CARRIER, as for a frame lost or not ISO-TP).
 *
 * A UDS handle's timing (blobly/uds Client) is the waits above bb_uds_open's: the first answer's
 * (timeout_ms, 1000), the ECU's P2* after each responsePending (p2_star_ms, 5000 until a 0x10 answer
 * names one) plus margin_ms (1000), and one request's whole allowance from its send
 * (pending_budget_ms, 120000). bb_uds_get_timing reads them as they stand (a 0x10 answer adopts its
 * P2*, and lengthens timeout_ms where its P2 needs more); bb_uds_set_wait states one of them, `which`
 * an enum bb_uds_wait, from the next request on — refused with BB_ERR, nothing changed, for
 * timeout_ms or pending_budget_ms outside 1 .. 3600000, or p2_star_ms or margin_ms outside
 * 0 .. 3600000; bb_uds_check_wait answers the same of no handle (any thread), so a host refuses a
 * wait before it opens a connection to state it on. They hold across the library's own reopen of a lost DoIP connection (P2* only where
 * it loosens the new one's). Every call above is then bounded by them in place of the 1000 / P2* +
 * 1000 / 120 s bb_uds_open states.
 *
 * An ISO-TP channel's settings (blobly/isotp Settings) are its own choices on the wire: `padding` the
 * byte its frames are padded to 8 bytes with (0 .. 255; 0x00 when nothing is stated), or -1 for frames
 * as long as their content; and the Flow Control it answers a First Frame with as a receiver,
 * `block_size` Consecutive Frames per block (0 .. 255; 0 the whole remainder at once, else the next
 * Flow Control after each block) and `stmin_ms` between them (a whole 0 .. 127, or 0.1 .. 0.9 for the
 * 100 .. 900 µs codes 0xF1 .. 0xF9); `tx_dl` the length of the frames it sends a message in (8,
 * 12, 16, 20, 24, 32, 48 or 64; 8 when nothing is stated): above 8 a Single Frame carries up to
 * tx_dl - 2 bytes behind the escape length, a Consecutive Frame tx_dl - 1, and a frame longer than 8
 * is padded up to the next CAN-FD length (with the padding byte, 0x00 under -1); and `format` an enum
 * bb_format stated on every frame it sends (BB_FORMAT_WIRE: the row's declared format), a classic one
 * refused with a tx_dl above 8. bb_isotp_set_settings states all five on a raw handle,
 * bb_uds_set_isotp on a CAN UDS handle's channel (BB_ERR on a DoIP handle, which has no ISO-TP
 * frames), each from the next frame on; refused with BB_ERR, nothing changed, outside those ranges,
 * and for a tx_dl above 8 on a row the project does not declare CAN-FD unless the format is FD.
 * bb_isotp_check_settings answers the same of no handle and no row (any thread), so a host refuses
 * settings before it opens a channel to state them on. A handle opened again (after bb_stop) starts
 * from the defaults.
 *
 * bb_uds_retarget moves a DoIP handle's requests, and the answers it takes, to logical address
 * *address (0 .. 0xFFFF; NULL: the row's ecu_address): a node behind the gateway the row's entity is
 * (ISO 13400-2), on the one connection, so what the tester unlocked on the gateway there holds for
 * the node. The target holds across a reopen of a lost connection, whose new routing activation
 * carries no unlock: a gateway that routes only an unlocked tester refuses the node's requests again
 * (a negative acknowledgement, BB_ERR_CARRIER) until it is unlocked on the new one. Another target is
 * another ECU: the handle's waits go back to what was stated with bb_uds_set_wait (the rest to
 * bb_uds_open's), and the snapshot DID sizes it learned are forgotten (bb_uds_did_size's are kept).
 * On a connection
 * that replaces another (bb_uds_replaces, or the library's reopen), a 0x27 key goes only to a target
 * whose seed of its level was answered on it. BB_ERR on a CAN handle, whose target is its ids. */
typedef struct bb_uds_timing {
	int32_t timeout_ms;
	int32_t p2_star_ms;
	int32_t margin_ms;
	int32_t pending_budget_ms;
} bb_uds_timing;
enum bb_uds_wait {
	BB_WAIT_TIMEOUT = 0,         /* timeout_ms */
	BB_WAIT_P2_STAR = 1,         /* p2_star_ms */
	BB_WAIT_MARGIN = 2,          /* margin_ms */
	BB_WAIT_PENDING_BUDGET = 3   /* pending_budget_ms */
};
#ifndef BB_FROM_V
int bb_isotp_open(int row, int64_t tx, int64_t rx, bb_uds_target *out); /* >= 0: the handle */
int bb_isotp_send(int h, const uint8_t *data, int n);
int bb_isotp_recv(int h, int timeout_ms, uint8_t *buf, int cap);        /* >= 0: the length */
int bb_isotp_data(int h, uint8_t *buf, int cap);
int bb_isotp_close(int h);
int bb_uds_get_timing(int u, bb_uds_timing *out);
int bb_uds_set_wait(int u, int which, int ms);
int bb_uds_check_wait(int which, int ms);
int bb_isotp_check_settings(int padding, int block_size, double stmin_ms, int tx_dl, int format);
int bb_isotp_set_settings(int h, int padding, int block_size, double stmin_ms, int tx_dl, int format);
int bb_uds_set_isotp(int u, int padding, int block_size, double stmin_ms, int tx_dl, int format);
int bb_uds_retarget(int u, const int64_t *address);
/* The system model (docs/scripting.md, "Nodes"): blobly_emb's system.toml beside the project (or
 * beside one of its databases, or in its folder's parent) and each node's ecu.toml, as the RUN read
 * them — the description its simulated diagnostic servers answer by —, then the nodes a CAN row
 * names by ODX (its `diagnostics:`, docs/odx.md), from bb_start until bb_stop
 * (BB_ERR_STATE otherwise). A tester reaches a node by its name, the model supplying the row and the
 * ids, and reads and writes its DIDs by name, through the node's layout. Every call here but
 * bb_uds_write_described only reads, and may come from any (attached) thread. Strings go into the
 * caller's buffer as bb_message_name's. `n` is 0 .. bb_node_count - 1, `d` 0 .. its dids - 1.
 *
 * bb_node_reach is the target a UDS handle opens on (bb_uds_open_ext with its tx, rx and ext; a DoIP
 * target with NULL ids and ext -1): the node's one target, or the one on `row`
 * (-1: wherever it is); refused, saying how the node is reached, when that is no row of the run,
 * and when it is several and none is named. A DID's value is its parts' texts (bb_did_part's kind:
 * an integer in decimal, true / false, a text, bytes in hex): bb_did_text reads part p of a value
 * read with bb_uds_read_did — BB_ERR_UNDECODABLE when the bytes are not the size the description
 * lays out — and bb_uds_write_described writes the k texts of every part, encoded by the same
 * layout: refused (BB_ERR, nothing sent) for a text the layout does not hold or a DID with no write
 * gate; BB_ERR_GATED, nothing sent and *needs filled, when the handle's connection has not
 * established what the write gate needs — the session (a positive 0x10 on it) and the level (a
 * granted 0x27), as its own exchanges say. It never switches or unlocks itself. */
int bb_system_path(char *buf, int cap);              /* >= 0: the length of the system.toml's path;
                                                        "" when none describes the project */
int bb_node_count(void);                             /* >= 0 */
int bb_node_info(int n, bb_node *out);
int bb_node_name(int n, char *buf, int cap);         /* >= 0: the length */
int bb_node_problem(int n, char *buf, int cap);      /* >= 0: why its ecu.toml was not read, "" */
int bb_node_target(int n, int k, bb_reach *out);
int bb_node_reach(int n, int row, bb_reach *out);
int bb_node_fault(int n, int k, uint32_t *dtc, char *buf, int cap); /* >= 0: the fault's name's
                                                        length; *dtc its 24-bit DTC */
int bb_did_info(int n, int d, bb_did *out);
int bb_did_name(int n, int d, char *buf, int cap);   /* >= 0: the length; "" for a DID of no name */
int bb_did_session(int n, int d, int write, int k, char *buf, int cap); /* the k-th session of its
                                                        read (write 0) or write gate, as named */
int bb_did_part(int n, int d, int p, int *kind, char *buf, int cap); /* >= 0: the length of its
                                                        label; *kind an enum bb_part_kind */
int bb_did_hint(int n, int d, int p, char *buf, int cap); /* what the part accepts: "u16 0..360" */
int bb_did_text(int n, int d, const uint8_t *data, int len, int p, char *buf, int cap); /* p -1:
                                                        the value checked alone, answering "" */
int bb_uds_write_described(int u, int n, int d, const char *const *texts, int k,
                           bb_write_needs *needs);
/* A node's routine controls (an ODX node's 0x31 services; an ecu.toml's [[routine]] is not read yet), `k`
 * 0 .. bb_routine_count - 1: each its routine identifier, its control, its gate and the records its
 * request carries and its positive answer returns, laid out as a DID's value (bb_routine_part's
 * kind, as bb_did_part's). bb_uds_routine_described runs routine control k with the `cnt` texts of
 * every option part, encoded and gated as bb_uds_write_described writes — BB_ERR for a text the
 * layout does not hold or a gate the description leaves unresolved, BB_ERR_GATED, nothing sent and
 * *needs filled, for one the connection has not met — and answers its record's bytes past the
 * echoed control and identifier (>= 0: the whole length, as bb_uds_routine's; bb_uds_data copies a
 * cut one), which bb_routine_text reads part p of — BB_ERR_UNDECODABLE when it is not what the
 * description lays out; p -1: the record checked alone, answering "". */
int bb_routine_count(int n);                         /* >= 0 */
int bb_routine_info(int n, int k, bb_routine *out);
int bb_routine_name(int n, int k, char *buf, int cap); /* >= 0: the length of its service's name */
int bb_routine_session(int n, int k, int j, char *buf, int cap); /* the j-th session of its gate */
int bb_routine_part(int n, int k, int answer, int p, int *kind, char *buf, int cap); /* answer 0:
                                                        the option's part p, 1: the answer's */
int bb_routine_hint(int n, int k, int answer, int p, char *buf, int cap);
int bb_routine_text(int n, int k, const uint8_t *data, int len, int p, char *buf, int cap);
int bb_uds_routine_described(int u, int n, int k, const char *const *texts, int cnt,
                             bb_write_needs *needs, uint8_t *buf, int cap);
#endif /* BB_FROM_V */

/* Interfaces (docs/scripting_python.md "Interfaces"): what is present to open, as the GUI's
 * Discover dialog lists it, and Vector application-channel assignment. None of these touches a
 * project or a run; each may come from any (attached) thread.
 *
 * bb_ifaces lists every interface known without a network wait — SocketCAN links (down ones
 * too), the vendor channels the installed drivers report, the software buses, the channels of a
 * connected CAN bridge. bb_ifaces_cansub browses mDNS for window_ms (1 to 10000; it waits the
 * whole window) for attached CANsub devices, a row per channel; BB_ERR when a browse was not
 * possible, and bb_listing_note says which network interfaces could not be asked ("" when all
 * were). bb_vector_hardware lists the physical channels the Vector driver reports, each with the
 * application channel pointing at it; empty where the driver cannot be used (bb_vector_driver
 * says why). Each answers a LISTING (>= 0), read row by row and let go with bb_listing_free;
 * strings go into the caller's buffer as bb_message_name's.
 *
 * bb_vector_slot is what the driver says of application channel `app` (1..64, vector:<app>).
 * bb_vector_assign points it at the physical channel (hw_type, hw_index, hw_channel) of a
 * bb_vector_hardware row, as the Discover dialog's Assign does, with its refusals (BB_ERR, nothing
 * written): the driver unusable (on Linux, always), the hardware not a CAN channel or already
 * assigned, the application channel taken or unreadable, or ABSENT — not registered, which
 * writing it creates — unless `create` is nonzero, the caller saying creating it is meant. The
 * mapping persists across reboots. While a run is started it is BB_ERR_STATE, nothing written:
 * the mapping is the driver's, under ports the run may hold open.
 *
 * bb_vector_release clears application channel `app` so it points at no hardware, the channel
 * staying registered ("Not assigned" in Vector Hardware Manager): 1 when a mapping was cleared,
 * 0 when it pointed at nothing already (nothing written). Refused (BB_ERR, nothing written) where
 * the driver cannot be used or `app` is unreadable or absent (clearing would register it);
 * BB_ERR_STATE while a run is started, as bb_vector_assign. */
enum bb_fd {
	BB_FD_UNKNOWN = -1,  /* nothing asked could say */
	BB_FD_NO = 0,        /* classic only (a SocketCAN link at mtu 16) */
	BB_FD_YES = 1        /* CAN-FD (mtu 72, a software bus, a Vector channel with ISO CAN-FD) */
};
typedef struct bb_iface {
	int32_t fd;          /* an enum bb_fd */
	int32_t bitrate;     /* the nominal rate it is configured for where the system says, else 0 */
	uint8_t is_virtual;  /* a software bus (a vcan too), or a vendor's virtual channel */
} bb_iface;
enum bb_iface_text {
	BB_IFACE_ADDRESS = 0,  /* what bb_bus_open takes: "vcan0", "pcan:PCAN_USBBUS1", "inproc:SIM" */
	BB_IFACE_KIND = 1,     /* socketcan, vcan, pcan, kvaser, vector, cansub, bridge, udp or inproc */
	BB_IFACE_DESC = 2,     /* for a person: "PCAN-USB Pro FD [1-1] · up" */
	BB_IFACE_STATE = 3     /* a vector: row's: "assigned" or "hardware not present"; else "" */
};
enum bb_vector_slot {
	BB_VECTOR_UNREADABLE = 0,  /* the driver would not say; never written */
	BB_VECTOR_ABSENT = 1,      /* not registered: writing creates it (bb_vector_assign's create) */
	BB_VECTOR_EMPTY = 2,       /* registered, pointing at nothing */
	BB_VECTOR_TAKEN = 3        /* pointing at hardware */
};
typedef struct bb_vector_hw {
	int32_t  hw_type;
	int32_t  hw_index;
	int32_t  hw_channel;
	uint32_t serial;
	uint32_t bitrate;      /* the rate it is configured for now */
	int32_t  app;          /* the application channel pointing at it (vector:<app>), 0 none */
	uint8_t  owner_known;  /* 0: some application channel would not answer, so app 0 is no proof */
	uint8_t  can;          /* it is a CAN channel (only those can be assigned) */
	uint8_t  fd_iso;       /* ISO CAN-FD, which this backend speaks */
	uint8_t  fd_bosch;     /* Bosch CAN-FD */
	uint8_t  on_bus;
} bb_vector_hw;
enum bb_vector_text {
	BB_VECTOR_NAME = 0,         /* "VN1630A Channel 1" */
	BB_VECTOR_TRANSCEIVER = 1   /* "On board CAN 1051cap" */
};
#ifndef BB_FROM_V
int bb_ifaces(void);                                /* >= 0: a listing */
int bb_ifaces_cansub(int window_ms);                /* >= 0: a listing */
int bb_vector_hardware(void);                       /* >= 0: a listing */
int bb_listing_count(int list);                     /* >= 0: its rows */
int bb_listing_note(int list, char *buf, int cap);  /* >= 0: the length */
int bb_iface_info(int list, int i, bb_iface *out);
int bb_iface_text(int list, int i, int which, char *buf, int cap);   /* which: enum bb_iface_text */
int bb_vector_info(int list, int i, bb_vector_hw *out);
int bb_vector_text(int list, int i, int which, char *buf, int cap);  /* which: enum bb_vector_text */
int bb_listing_free(int list);
int bb_vector_driver(char *buf, int cap);           /* >= 0: the length of why the Vector driver
                                                       cannot be used; "" when it can */
int bb_vector_slot(int app);                        /* >= 0: an enum bb_vector_slot */
int bb_vector_assign(int app, int hw_type, int hw_index, int hw_channel, int create);
int bb_vector_release(int app);                     /* >= 0: 1 cleared, 0 it pointed at nothing */
#endif /* BB_FROM_V */

/* Background cyclic senders (blobly/cyclic, cmd/libblobly/cyclic.v), as the Lua bus.send_cyclic: a
 * frame sent on a period while the host does something else, by the run's one sending loop for its
 * row's wire, beside the generators there, on that loop's send-only handle — never a host's handle,
 * which stays one thread's — so a background send never touches a handle the host reads; a wire
 * that cannot be opened is BB_ERR. From bb_start: a sender is sent by the run's loops, ended by
 * bb_stop within its bound (a handle of a stopped run
 * still answers bb_cyclic_status, until bb_cyclic_free or the next bb_start). Every send goes
 * through the wire policy (a listen-only row refuses it, counted in `failed`); a message's declared
 * E2E is stamped per frame, its counter the sender's own from 0. Its frames are counted by the
 * row's handles only as they receive them (a second handle's traffic), not as their own sends.
 *
 * bb_cyclic_start sends frame `f` (its fd/brs/format as bb_bus_send reads them) every `period_ms`
 * (1 .. 3600000), the first at once; bb_cyclic_start_message sends message m of the row's
 * databases with signals[i] at values[i] (the rest at raw 0), its E2E stamped unless `e2e` is 0,
 * in `format` (an enum bb_format) where it is not BB_FORMAT_WIRE, else the format its database
 * states (bb_message.format), else the row's.
 * bb_cyclic_data replaces a raw sender's payload, bb_cyclic_signals sets a message sender's
 * signals (the rest keep theirs), bb_cyclic_period its period — each from its next frame.
 * bb_cyclic_stop ends it: 0 once its loop is out, BB_RELEASING when it is still inside a send past
 * the bound (it sends nothing more; ask again) — answered at once for a sender of a stopped run,
 * whose stop already waited for it. Its handle stays, for bb_cyclic_status, until bb_cyclic_free.
 * Any thread may call these. */
typedef struct bb_cyclic_info {
	uint64_t sent;       /* frames the bus took */
	uint64_t failed;     /* sends refused; the last one's words are bb_cyclic_error's */
	int32_t  period_ms;
	uint8_t  running;    /* its loop runs: not stopped, and its run not stopped */
} bb_cyclic_info;

/* A UDS session kept alive (blobly/uds keepalive.v): TesterPresent with the positive response
 * suppressed (3E 80) every `period_ms` (250 .. 60000) from a thread of its own, while handle u
 * holds a session a 0x10 answer established on it that is not the default one, and nothing else
 * went to the ECU for that long — never inside a call on the handle. Each one listens 200 ms for a
 * refusal: a negative answer forgets the session (nothing more is sent until a 0x10 is answered),
 * a 0x78 or a carrier failure is a failure; none is the handle's bb_uds_last. period_ms 0 stops
 * it. bb_uds_keep_alive_failure copies the failure since the previous one it copied (its length;
 * 0 when there is none new; one cut short by `cap` is kept for the next call), which the Python
 * client says at its next call — a failure of a keep-alive stopped since included. */
typedef struct bb_keep_alive {
	int32_t  period_ms;  /* 0: none */
	uint64_t sent;
	uint64_t failures;
	uint8_t  running;
} bb_keep_alive;
#ifndef BB_FROM_V
int bb_cyclic_start(int row, const bb_frame *f, int period_ms);           /* >= 0: the handle */
int bb_cyclic_start_message(int row, int m, int n, const char *const *signals,
                            const double *values, int e2e, int format,
                            int period_ms);                 /* >= 0: the handle */
int bb_cyclic_data(int c, const uint8_t *data, int len);
int bb_cyclic_signals(int c, int n, const char *const *signals, const double *values);
int bb_cyclic_period(int c, int period_ms);
int bb_cyclic_status(int c, bb_cyclic_info *out);
int bb_cyclic_error(int c, char *buf, int cap);  /* >= 0: the length of the last refusal's words */
int bb_cyclic_stop(int c);
int bb_cyclic_free(int c);
int bb_uds_keep_alive(int u, int period_ms);
int bb_uds_keep_alive_status(int u, bb_keep_alive *out);
int bb_uds_keep_alive_failure(int u, char *buf, int cap);
#endif /* BB_FROM_V */

/* J1939 on a row's frames (cmd/libblobly/j1939.v, blobly/j1939): the transport protocol (BAM and
 * RTS/CTS) rejoined and the address directory, read from the frames a bus handle reads — a frame
 * is still consumed once, by whoever reads it, and what the handle sends is never in it. A
 * LISTENER, which claims no address; but after bb_j1939_answer(h, address) it answers RTS/CTS
 * connections aimed at `address` (0x00..0xFD; -1 none) as the node holding it, from inside
 * bb_bus_recv on the handle — a CTS per window, the end-of-message acknowledgement once the last
 * packet is in, an abort when packets stop (T2 1250 ms after a CTS, T1 750 ms between packets) or
 * come out of sequence — so a connection is answered only while the handle is read. The message
 * arrives through bb_j1939_take_message as any other. BB_ERR_STATE on a handle not attached.
 *
 * bb_j1939_attach binds handle h to row `row` of the run (BB_ERR_STATE before bb_start): every
 * frame bb_bus_recv reads on it from then on is fed to the listener, and a receive that finds
 * nothing queued (BB_NONE) times the stalled transfers out (T1 750 ms for a BAM, T3 1250 ms for a
 * connection). Nothing decides a bus IS J1939, so it is opt-in: with force 0 it attaches only where
 * the row's wire says so — a row of the project on it, enabled or not, ticked `j1939:` or with a
 * database that declares J1939 (VFrameFormat J1939PG), the GUI's per-wire census — and answers 0
 * elsewhere; with force 1 it
 * attaches on any CAN row. 1: listening. Attaching a handle already listening in this run keeps
 * what it has.
 *
 * bb_j1939_take_message takes the oldest completed message (BB_NONE when none waits): its parameter
 * group, addresses and data, and its decode by the trace's rule over the row's database FILES
 * (candb.pgn_message_in: the message at exactly that PGN and source address, else by PGN alone,
 * nothing where definitions disagree — `note` says why), mapped into the row's merged catalog —
 * `message` its position there (bb_message_info), none where the catalog holds another layout,
 * values[k] / active[k] its signals as bb_decode gives them (cap at least its signal count, else
 * BB_ERR with the message kept). bb_j1939_take_fault takes the oldest fault. A listener keeps 1024 of
 * each untaken; past that the oldest is dropped, and bb_j1939_dropped counts them.
 * bb_j1939_address_count / bb_j1939_address_info are the directory as it stands, by address: who
 * claimed which source address with which NAME, contention settled by J1939-81 (the lower NAME
 * keeps it), a Cannot Claim releasing it. All on the thread that uses the handle. */
#define BB_J1939_MAX 1785      /* the longest transport-protocol message, in bytes */
#define BB_J1939_TEXT 256      /* bb_j1939_fault's texts and bb_j1939_message.note, NUL included */
typedef struct bb_j1939_message {
	uint32_t pgn;
	uint8_t  sa;
	uint8_t  da;          /* 0xFF for a BAM */
	uint8_t  priority;    /* the announcement's */
	uint8_t  bam;         /* 1 a BAM, 0 an RTS/CTS connection */
	int32_t  len;
	int32_t  message;     /* its position in the row's databases (bb_message_info), -1 none */
	int64_t  t_start_ns;  /* when the announcement and the last packet were read (bb_now_ns) */
	int64_t  t_end_ns;
	uint8_t  data[BB_J1939_MAX];
	char     note[BB_J1939_TEXT]; /* why it is not decoded where definitions disagree, else "" */
} bb_j1939_message;
/* What went wrong with a transfer (j1939.FaultKind). */
enum bb_j1939_fault_kind {
	BB_J1939_ORPHAN = 0,     /* a data frame with no transfer to belong to */
	BB_J1939_SEQUENCE = 1,   /* a packet out of sequence (dropped or repeated): transfer abandoned */
	BB_J1939_RESTARTED = 2,  /* a new announcement on a pair still mid-transfer */
	BB_J1939_ABORTED = 3,    /* a Connection Abort, its reason in the detail */
	BB_J1939_TIMEOUT = 4,    /* nothing within T1 / T3 */
	BB_J1939_MALFORMED = 5,  /* a control frame J1939-21 does not permit */
	BB_J1939_OVERFLOW = 6,   /* more transfers open than the listener keeps (64) */
	BB_J1939_PADDING = 7,    /* the last packet not padded with 0xFF (the message is kept) */
	BB_J1939_OFF_SPEC = 8,   /* a reserved control byte not 0xFF (the frame is read as ever) */
	BB_J1939_TRUNCATED = 9   /* still open when the observation ended */
};
typedef struct bb_j1939_fault {
	int32_t  kind;        /* an enum bb_j1939_fault_kind */
	uint8_t  sa;
	uint8_t  da;
	uint8_t  announced;   /* the transfer announced its parameter group: pgn is it */
	uint32_t pgn;
	char     detail[BB_J1939_TEXT];
	char     text[BB_J1939_TEXT]; /* the whole fault in words, the line the GUI's Log writes */
} bb_j1939_fault;
/* A held source address and the NAME that claimed it (j1939.Name, J1939-81's fields). */
typedef struct bb_j1939_address {
	uint8_t  sa;
	uint64_t name;        /* the 64-bit NAME as claimed */
	uint32_t identity;
	uint16_t manufacturer;
	uint8_t  ecu_instance;
	uint8_t  function_instance;
	uint8_t  function;
	uint8_t  vehicle_system;
	uint8_t  vehicle_system_instance;
	uint8_t  industry_group;
	uint8_t  arbitrary_address_capable;
	int64_t  t_ns;        /* when the claim was read (bb_now_ns) */
} bb_j1939_address;
#ifndef BB_FROM_V
int bb_j1939_attach(int h, int row, int force);    /* 1 listening, 0 not (force 0, a row that
                                                      does not say J1939) */
int bb_j1939_take_message(int h, bb_j1939_message *out, double *values, uint8_t *active, int cap);
int bb_j1939_take_fault(int h, bb_j1939_fault *out);
int bb_j1939_dropped(int h);                       /* >= 0 */
int bb_j1939_answer(int h, int address);
int bb_j1939_address_count(int h);                 /* >= 0 */
int bb_j1939_address_info(int h, int k, bb_j1939_address *out);
int bb_j1939_function_name(int function, char *buf, int cap); /* >= 0: the length of the global
                                                      function's name; "" for one J1939 names
                                                      per industry, or past the 32 global ones */
#endif /* BB_FROM_V */

/* A message sent whole (cmd/libblobly/message.v): a bb_payload carries a message of a row's
 * databases of any length its DBC gives it, up to BB_J1939_MAX, where bb_frame stops at 64.
 * bb_encode_payload is bb_encode into one (its `format` the one its database states, as bb_encode
 * sets it), bb_e2e_stamp_payload is bb_e2e_stamp on one.
 * bb_message_send sends message m of row `row` as payload p on handle h, in the format p states (an
 * enum bb_format), as bb_bus_send sends a frame — but where the row's databases declare m J1939
 * (bb_message.j1939) and it is 9 .. 1785 bytes going out classic (the row's or wire's declared
 * format, or BB_FORMAT_CLASSIC stated), as the transport protocol's broadcast (j1939.message_frames):
 * one TP.CM BAM and its TP.DT packets from the message's source address, priority 7, 50 ms apart,
 * the last padded with 0xFF. The call returns once the last is sent — 50 ms a packet, so up to
 * 12.75 s for 1785 bytes — or a bb_bus_close from another thread ends it, the rest unsent, as does
 * bb_message_cancel (from any thread), after which it answers BB_ERR_CANCELLED; a cancel asked before
 * the send began is not its. A BAM waits first for any other sender of this process broadcasting
 * from the same source address on the wire, since J1939-21 lets a node have one in progress. A
 * J1939 message to one node (a PDU1 group whose destination is not 0xFF) of 9 .. 1785 bytes going
 * out classic is an RTS/CTS connection (j1939.send_connection): the RTS, the packets each CTS
 * clears (a hold of zero packets respected), and the call returns once the node has acknowledged
 * the message; each answer (a CTS, the acknowledgement) is waited for timeout_ms (0: J1939-21's T3,
 * 1250 ms; a hold waits T4, 1050 ms, for the next CTS), and an answer that does not come is
 * BB_ERR_TIMEOUT, the connection aborted; an abort from the node is BB_ERR naming its reason. The
 * answers are read from a handle of the connection's own on the wire, so h's reader still gets
 * every frame. A cancel or a close ends it as it ends a BAM, the connection aborted. One connection
 * from a source address to a destination at a time in this process. timeout_ms past an hour, or
 * negative, is BB_ERR. On the handle's own thread. */
typedef struct bb_payload {
	uint32_t id;
	uint8_t  ext;
	uint8_t  format;   /* an enum bb_format, on a send; bb_encode_payload's is the declared one */
	uint16_t len;
	uint8_t  data[BB_J1939_MAX];
} bb_payload;
#ifndef BB_FROM_V
int bb_encode_payload(int row, int m, int n, const char *const *signals, const double *values,
                      bb_payload *out);
int bb_e2e_stamp_payload(int row, int m, bb_payload *p);
int bb_message_send(int h, int row, int m, const bb_payload *p, int timeout_ms);
int bb_message_cancel(int h);
#endif /* BB_FROM_V */

/* Network management on a row's frames (cmd/libblobly/nm.v, blobly/nm): who reports in on the
 * row's NM cluster and who keeps the network awake, read from the frames a bus handle reads — a
 * frame is still consumed once, by whoever reads it, and what the handle sends is never in it. A
 * LISTENER: the reading sends nothing.
 *
 * bb_nm_attach binds handle h to row `row` of the run (BB_ERR_STATE before bb_start) by the row's
 * wire's NM configuration, nm.configure's rule, the Network Management panel's: the system model's
 * bus named like a row on the wire, else the wire's ARXML NM-PDU frames, else a row's own `nm:`.
 * 1: listening; 0: the wire has none, and nothing guesses a frame is NM. Attaching a handle already
 * listening in this run by that configuration keeps what it has; one reading a stated range goes
 * back to the wire's, a new reading. bb_nm_attach_range binds it to a range the host states
 * instead (lo..hi inclusive, 29-bit where hi > 0x7FF or ext; a timeout of 1..60000 ms), declaring no
 * node, and begins a new reading. Every frame bb_bus_recv reads from then on is fed to it at its
 * receive time (bb_frame.t_ns), and a receive that finds nothing queued (BB_NONE) moves the reading
 * on to then.
 *
 * bb_nm_read_view takes the reading AS OF THE HANDLE'S LATEST READ (t_ns), never the wall clock's now: a
 * handle nobody has read for a while reads as it was then, not as asleep, since what the bus
 * carried meanwhile is still queued. bb_nm_node_info gives row k of that reading: the reporters in the
 * order first heard, then the declared nodes never heard (missing). All on the thread that uses
 * the handle.
 *
 * bb_nm_request acts on the simulation, not the reading: the nodes simulated on row `row` that
 * announce NM (a cluster with a cycle, and a node it declares or one with its own nm: entry) stop
 * announcing (request 0) or announce again at once (1). It answers how many; BB_ERR where none
 * announces, BB_ERR_STATE before bb_start. Any thread; a bb_start requests the network for all. */
#define BB_NM_TEXT 256      /* the texts of bb_nm_view and bb_nm_node, NUL included */
enum bb_nm_state {
	BB_NM_ASLEEP = 0,       /* nothing heard within the timeout (or nothing yet) */
	BB_NM_AWAKE = 1,        /* a node heard within the timeout asks for the network */
	BB_NM_RELEASING = 2     /* every node heard within the timeout is ready to sleep */
};
enum bb_nm_source {
	BB_NM_SYSTEM = 0,       /* the system model (system.toml) */
	BB_NM_ARXML = 1,        /* the wire's ARXML NM-PDU frames */
	BB_NM_PROJECT = 2,      /* a row's own nm: setting */
	BB_NM_SCRIPT = 3,       /* bb_nm_attach_range */
	BB_NM_DBC = 4           /* the wire's DBC NM attributes (NmAsrMessage and its kin) */
};
typedef struct bb_nm_view {
	int32_t  state;           /* an enum bb_nm_state */
	int32_t  nodes;           /* the rows bb_nm_node_info gives */
	int32_t  keepers;         /* how many keep the network awake (bb_nm_node.keeper >= 0) */
	int32_t  woke;            /* the row whose frame ended the last silence, -1 none */
	uint8_t  woke_active;     /* that frame said active wake-up */
	uint8_t  heard;           /* an NM frame has been read */
	uint8_t  timeout_default; /* the configuration states no timeout; timeout_ms is the default */
	int32_t  timeout_ms;
	int32_t  source;          /* an enum bb_nm_source */
	int64_t  t_ns;            /* the moment the reading is of (bb_now_ns); 0 before any read */
	int64_t  woke_ns;         /* when `woke` was read, 0 none */
	int64_t  last_ns;         /* the last NM frame, 0 none */
	uint64_t frames;          /* NM frames read */
	uint64_t malformed;       /* frames in the cluster that did not parse */
	uint64_t dropped;         /* frames from reporters past the 256 a reading keeps */
	char     origin[BB_NM_TEXT];      /* what the configuration was read from */
	char     frames_text[BB_NM_TEXT]; /* the cluster's frames in words: "NM ids 0x500..0x53F" */
	char     last_error[BB_NM_TEXT];  /* why the last malformed frame did not parse */
} bb_nm_view;
typedef struct bb_nm_node {
	char     name[BB_NM_TEXT]; /* its declaration's name, else "NID 0x13" */
	uint32_t id;               /* its CAN id (has_id) */
	uint8_t  ext;
	uint8_t  has_id;           /* 0: a missing node declared with no id */
	int32_t  nid;              /* -1 not known */
	uint8_t  missing;          /* declared, never heard */
	uint8_t  unknown;          /* heard, and the configuration declares its members and not it */
	uint8_t  live;             /* heard within the timeout */
	int32_t  keeper;           /* its place among those keeping the network awake (declared order,
	                              then first heard), -1 not one */
	uint8_t  repeater;         /* live, and its latest frame asks for a repeat message */
	uint8_t  cbv;              /* its latest control bit vector: 0x01 repeat-message request, 0x08
	                              ready to sleep, 0x10 active wake-up, 0x40 PN info */
	uint8_t  has_pn;           /* its latest frame requests partial networks: pn is the mask */
	uint8_t  has_cbv;          /* its latest frame carried a control bit vector (a 1-byte PDU, the
	                              node id alone, carries none: cbv is 0); 0 for a missing node */
	uint64_t pn;
	uint64_t count;            /* its frames read */
	int64_t  last_ns;          /* when it was last heard, 0 missing */
	double   cadence_ms;       /* the mean interval within the timeout, 0 before two */
	double   last_interval_ms; /* the latest interval, 0 before two */
} bb_nm_node;
#ifndef BB_FROM_V
int bb_nm_attach(int h, int row);  /* 1 listening, 0 the row's wire has no NM configuration */
int bb_nm_attach_range(int h, int row, int64_t lo, int64_t hi, int ext, int timeout_ms);
int bb_nm_read_view(int h, bb_nm_view *out);
int bb_nm_node_info(int h, int k, bb_nm_node *out);
int bb_nm_request(int row, int request);  /* how many nodes */
#endif /* BB_FROM_V */

/* LIN (cmd/libblobly/lin.v, blobly/lin; docs/lin.md). A LIN bus is a row of the project
 * (`adapter: lin`), whose bb_channel_kind is BB_KIND_LIN; it carries no bb_frame, and every
 * bb_bus_* call refuses it: its frames are bb_lin_frame, through the calls below.
 *
 * bb_lin_count, bb_lin_info and bb_lin_text are the run's LIN buses (its enabled LIN rows, in row
 * order) — indexed among themselves, NOT by bb_channel_* row index: in a project of CAN1 then BODY,
 * BODY is channel 1 and LIN bus 0; find a bus by its name (bb_lin_info), from bb_start until bb_stop (BB_ERR_STATE otherwise); strings
 * go into the caller's buffer as bb_message_name's.
 *
 * bb_lin_open answers a handle (>= 0). With row >= 0 it is a tap on the run's LIN bus `row`: every
 * frame the bus carries from then on, and the bus's controls as its role allows; the project
 * states its role, LDF and rate, so address and ldf are NULL, role BB_LIN_ROLE_PROJECT and baud 0
 * (anything else is refused). Such a handle answers BB_ERR_STATE once its run has stopped; close it,
 * and open another in the next run. With row -1 it is a LIN bus of the handle's own on `address`
 * (inproc:<name>; on Linux tty:<path>[@baud] and pty:<path>[@baud]), with or without a project
 * loaded: `role` an enum bb_lin_role, `ldf` the description file's path (NULL: none, which reads
 * frames by what they carry), `baud` 0 for the address's rate, else the LDF's LIN_speed, else
 * 19200 (or 1000..20000); bb_lin_close stops it.
 * Handles as a bus handle's: a table under the library's lock, ONE THREAD at a time uses one, and
 * bb_lin_close may come from another, ending a recv in progress there (BB_ERR_HANDLE) within 20 ms.
 *
 * bb_lin_recv waits at most timeout_ms (0: one look at what is queued; < 0 until a frame or a
 * close) for the next frame: 0 and *out, or BB_NONE when none came. A frame has its id, the
 * protected identifier read, its data (len bytes; for a response cut short, every byte read), the
 * checksum byte read and its model, what went wrong as BB_LIN_ERR_* bits (0: an error-free frame),
 * what it is (an enum bb_lin_event: a wakeup pulse carries no id) and who sent it (an enum
 * bb_lin_origin, the trace's origin column), and t_ns, when it was read (bb_now_ns's clock).
 *
 * bb_lin_decode reads a frame through the bus's LDF, as the Lua lin.recv does: 0 with *signals the
 * signals decoded — none for a frame with an error flag or a wakeup — or BB_NONE where the LDF
 * names no frame of its id (or the bus has none). The decode is kept on the handle until its next
 * one: bb_lin_frame_name is the frame's LDF name, bb_lin_signal_info / _signal_text / _signal_bytes
 * signal k of it (0 .. *signals - 1): its raw value, its physical value where its encoding has a
 * physical range for that raw value, its logical value's or an ascii / bcd array's text, its unit,
 * and a byte array's bytes. bb_lin_frame_id is the id of the LDF frame `name`.
 *
 * The controls, each refused (BB_ERR, nothing sent) where the bus's role may not make it — a
 * monitor makes none, a slave no header and no go-to-sleep:
 *   bb_lin_header       one header for frame id 0..63 (master);
 *   bb_lin_set_signal   what a node this bus simulates publishes for `signal`, from its next
 *                       response: BB_LIN_VALUE_NUMBER `value` (physical where the signal's encoding
 *                       has a physical range, else raw), BB_LIN_VALUE_RAW `value` (a whole number,
 *                       0 .. 2^53), BB_LIN_VALUE_TEXT the `len` bytes of `data` as a logical value's
 *                       or an ascii / bcd array's text, BB_LIN_VALUE_BYTES them as a byte array;
 *   bb_lin_schedule     the LDF schedule table `name` started, or switched to at the slot boundary;
 *   bb_lin_stop_schedule  0 once no header follows, BB_RELEASING when the scheduler was still inside
 *                       a header call at its bound;
 *   bb_lin_wakeup       a wakeup pulse;
 *   bb_lin_sleep        the go-to-sleep command (master).
 *
 * bb_lin_read_status takes the bus's view now and keeps it on the handle: bb_lin_status_id gives row k
 * of its frame ids (in id order) and bb_lin_status_text its texts (k for a note or a frame id's
 * name). bb_lin_diagnostics is the bus's own handle's counts, the frames this handle's queue lost
 * added to `dropped`. */
enum bb_lin_role {
	BB_LIN_ROLE_PROJECT = -1,  /* bb_lin_open of a run's bus: the project's */
	BB_LIN_ROLE_MASTER = 0,
	BB_LIN_ROLE_SLAVE = 1,
	BB_LIN_ROLE_MONITOR = 2    /* reads, sends nothing */
};
enum bb_lin_event {
	BB_LIN_EVENT_FRAME = 0,
	BB_LIN_EVENT_WAKEUP = 1,   /* a wakeup pulse */
	BB_LIN_EVENT_SLEEP = 2     /* the go-to-sleep command: a MasterReq whose first byte is 0x00 */
};
enum bb_lin_origin {
	BB_LIN_ORIGIN_RX = 0,      /* a node outside this app */
	BB_LIN_ORIGIN_TX = 1,      /* this app's tester */
	BB_LIN_ORIGIN_TX_S = 2     /* this app's simulated node */
};
enum bb_lin_model {
	BB_LIN_MODEL_CLASSIC = 0,  /* the checksum over the data */
	BB_LIN_MODEL_ENHANCED = 1  /* over the protected identifier too */
};
enum bb_lin_state {
	BB_LIN_STATE_ACTIVE = 0,
	BB_LIN_STATE_SLEEP = 1,
	BB_LIN_STATE_SHORT = 2     /* the bus is shorted (hardware only) */
};
enum bb_lin_value {
	BB_LIN_VALUE_NUMBER = 0,
	BB_LIN_VALUE_RAW = 1,
	BB_LIN_VALUE_TEXT = 2,
	BB_LIN_VALUE_BYTES = 3
};
/* bb_lin_frame.errs */
#define BB_LIN_ERR_SYNC        0x001  /* the byte after the break was not 0x55 */
#define BB_LIN_ERR_PARITY      0x002  /* the protected identifier's parity bits were wrong */
#define BB_LIN_ERR_CHECKSUM    0x004  /* the checksum did not match the data */
#define BB_LIN_ERR_FRAMING     0x008  /* a byte was read with a framing error */
#define BB_LIN_ERR_SHORT       0x010  /* fewer bytes than the frame's length */
#define BB_LIN_ERR_NO_RESPONSE 0x020  /* a header nobody answered */
#define BB_LIN_ERR_COLLISION   0x040  /* this bus's response lost arbitration to another publisher's */
#define BB_LIN_ERR_BIT         0x080  /* a publisher read back a bit other than the one it sent */
#define BB_LIN_ERR_LONG        0x100  /* more bytes than the frame's length */
typedef struct bb_lin_bus {
	int32_t role;    /* an enum bb_lin_role */
	int32_t baud;    /* the rate it runs at */
} bb_lin_bus;
enum bb_lin_text {
	BB_LIN_TEXT_NAME = 0,
	BB_LIN_TEXT_ADDRESS = 1,
	BB_LIN_TEXT_LDF = 2      /* the description file's path as the run read it; "" none */
};
typedef struct bb_lin_frame {
	uint8_t  id;
	uint8_t  pid;
	uint8_t  len;
	uint8_t  checksum;
	uint8_t  data[8];
	int32_t  model;    /* an enum bb_lin_model */
	uint32_t errs;     /* BB_LIN_ERR_* bits */
	int32_t  event;    /* an enum bb_lin_event */
	int32_t  origin;   /* an enum bb_lin_origin */
	int64_t  t_ns;
} bb_lin_frame;
typedef struct bb_lin_signal {
	uint64_t raw;          /* a scalar's raw value (0 for a byte array) */
	double   physical;     /* has_physical: raw on the encoding's physical scale */
	uint8_t  has_physical;
	uint8_t  is_array;     /* a byte array: bb_lin_signal_bytes */
	int32_t  bytes;        /* a byte array's length */
} bb_lin_signal;
enum bb_lin_signal_text {
	BB_LIN_SIGNAL_NAME = 0,
	BB_LIN_SIGNAL_TEXT = 1,  /* a logical value's text, an ascii / bcd array's; "" none */
	BB_LIN_SIGNAL_UNIT = 2   /* a physical value's unit; "" none */
};
typedef struct bb_lin_status {
	int32_t  role;           /* an enum bb_lin_role */
	int32_t  state;          /* an enum bb_lin_state */
	int32_t  frames;         /* the frame ids seen: bb_lin_status_id's rows */
	int32_t  notes;          /* what the bus did not take as written (LDF notes, unsent slots) */
	double   load;           /* percent of the bus time frames took in the last whole second */
	uint64_t dropped;        /* frames every handle's queue on the bus lost */
	uint64_t sched_sent;     /* the schedule's headers sent */
	uint64_t sched_failed;   /* headers the bus refused */
	uint64_t sched_late;     /* slots that started late, the grid taken up again from them */
	uint8_t  sched_running;
} bb_lin_status;
typedef struct bb_lin_id {
	uint8_t  id;
	uint64_t count;          /* frames seen */
	uint64_t errors;         /* those with an error flag */
	double   cadence_ms;     /* between the last two error-free frames, 0 before two */
} bb_lin_id;
enum bb_lin_status_text {
	BB_LIN_STATUS_NAME = 0,
	BB_LIN_STATUS_ADDRESS = 1,
	BB_LIN_STATUS_SCHEDULE = 2,  /* the table running; "" none */
	BB_LIN_STATUS_NOTE = 3,      /* note k */
	BB_LIN_STATUS_FRAME = 4      /* row k's LDF name; "" none */
};
#ifndef BB_FROM_V
int bb_lin_count(void);                                          /* >= 0 */
int bb_lin_info(int row, bb_lin_bus *out);
int bb_lin_text(int row, int which, char *buf, int cap);         /* which: enum bb_lin_text */
int bb_lin_open(int row, const char *address, int role, const char *ldf, int baud); /* >= 0: the handle */
int bb_lin_recv(int h, int timeout_ms, bb_lin_frame *out);
int bb_lin_decode(int h, const bb_lin_frame *f, int *signals);
int bb_lin_frame_name(int h, char *buf, int cap);
int bb_lin_frame_id(int h, const char *name);                    /* >= 0: the id */
int bb_lin_signal_info(int h, int k, bb_lin_signal *out);
int bb_lin_signal_text(int h, int k, int which, char *buf, int cap); /* which: enum bb_lin_signal_text */
int bb_lin_signal_bytes(int h, int k, uint8_t *buf, int cap);    /* >= 0: the length */
int bb_lin_header(int h, int id);
int bb_lin_set_signal(int h, const char *signal, int kind, double value, const uint8_t *data, int len);
int bb_lin_schedule(int h, const char *name);
int bb_lin_stop_schedule(int h);
int bb_lin_wakeup(int h);
int bb_lin_sleep(int h);
int bb_lin_read_status(int h, bb_lin_status *out);
int bb_lin_status_id(int h, int k, bb_lin_id *out);
int bb_lin_status_text(int h, int which, int k, char *buf, int cap); /* which: enum bb_lin_status_text */
int bb_lin_diagnostics(int h, bb_diagnostics *out);
int bb_lin_close(int h);
#endif /* BB_FROM_V */

/* A rest bus created from its databases (docs/rest_bus.md): the project file of a rest bus — one
 * CAN bus per `bus=` line, at the rates and CAN-FD setting its databases state, with every node
 * they give a message to send simulated but the ECU under test (the project's `under_test:`).
 * `plan` is one key=value a line:
 *   under_test=<ECU>                                once per ECU that is real on the bench
 *   bus=<name>|<interface>|<database>[|<database>]  once per bus; an empty name is the first
 *                                                   database's file name, an empty interface an
 *                                                   in-process bus named after the bus
 *   name=<the project's name>                       optional
 *   recording=<file>                                optional: a recording (.mf4, candump .log) each
 *                                                   bus learns from what its databases do not
 *                                                   state — a cycle, a signal's usual value
 *   recorded=<bus name>|<recorded bus>              optional, after that bus's line: the recorded
 *                                                   bus it learns from; else the one whose ids its
 *                                                   databases define
 *   diagnostics=<yes|no>                            optional: whether each node the ECU under test
 *                                                   sends UDS requests to gets a server that
 *                                                   answers them (yes, the default)
 * A database is a .dbc or an .arxml[#Cluster], as the caller reaches it; the file holds references
 * to them from its own directory. With a recording, what a bus learned is a file of its own in a
 * folder beside the project named after it (bench.blobnet: bench/<bus>.yaml), which the bus's
 * row names as `learned:`, and the frames of its messages that came on no cycle a track beside
 * that file (bench/<bus>.log). Refused (BB_ERR) with nothing written: no bus, no ECU under
 * test, a database that does not load, an ECU under test no database names, two buses of one
 * name or on one wire, an interface that is not a CAN one or carries a rate, a recording that
 * cannot be read, a `recorded=` naming no bus of the plan or of the recording, and a file
 * that exists — the project's, a learned one's or a track's — unless `overwrite`. No loaded
 * project and no
 * run is touched; called from one thread at a time. bb_restbus_note is what the last call said,
 * one line each (what the reader said of a database, a rate none states, what each bus simulates,
 * what it learned and from which recorded bus), valid until the next call.
 *
 * bb_restbus_cancel, from any thread, has the create in progress give up: asked as the rows of
 * its recording are read (a recording loaded whole, once it is loaded) and once more before a
 * file is written, after which the create answers BB_ERR_CANCELLED with nothing written. A
 * create already writing its files finishes, and answers as it would have. One asked before the
 * create began is forgotten, so a host asks again until its call has returned. */
#ifndef BB_FROM_V
int         bb_restbus_create(const char *path, const char *plan, int overwrite);
int         bb_restbus_cancel(void);
int         bb_restbus_note_count(void);
const char *bb_restbus_note(int i);
#endif /* BB_FROM_V */

#ifdef __cplusplus
}
#endif

#endif /* BLOBLY_BB_H */
