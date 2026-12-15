// Shared types for the onaz:net/dns package.
package dns

import "core:net"
import "core:time"

// Defaults matching resolv.conf(5) when the file does not override them.
DEFAULT_NDOTS :: 1
DEFAULT_TIMEOUT :: 5 * time.Second
DEFAULT_ATTEMPTS :: 2

// Wire limits from RFC 1035.
MAX_NAME_LEN :: 255
MAX_LABEL_LEN :: 63

// EDNS0 UDP payload size advertised in queries (RFC 6891 / DNS flag day).
EDNS0_UDP_SIZE :: 1232
MAX_QUERY_PACKET :: 512

// Fixed capacities used by the allocation-free decoder and state machine.
MAX_PARSED_RECORDS :: 32
MAX_ANSWER_RECORDS :: 32
NAME_STORE_SIZE :: 4096
MAX_CNAME_CHAIN :: 16
MAX_SEARCH_CANDIDATES :: 32

// Error is the result code of every fallible DNS operation. None is success.
Error :: enum {
	None,
	Invalid_Name,
	Label_Too_Long,
	Name_Too_Long,
	Buffer_Too_Small,
	Truncated,
	Bad_Header,
	Bad_Label,
	Compression_Loop,
	Compression_Bounds,
	Bad_Record,
	Too_Many_Records,
	Not_Response,
	Id_Mismatch,
	Question_Mismatch,
	Invalid_Config,
	No_Nameservers,
	Host_Not_Found,
	Timed_Out,
	Server_Failure,
	Io,
	Read_Conf,
	Read_Hosts,
	Platform_Unsupported,
	No_Memory,
}

// Rcode is the 4-bit DNS response code from the header (RFC 1035 / RFC 6895).
Rcode :: enum u8 {
	No_Error = 0,
	Form_Error = 1,
	Server_Failure = 2,
	Name_Error = 3,
	Not_Implemented = 4,
	Refused = 5,
	YX_Domain = 6,
	YX_RRSet = 7,
	NX_RRSet = 8,
	Not_Auth = 9,
	Not_Zone = 10,
}

// Record_Type is the DNS RR TYPE field (RFC 1035, 3596, 6891).
Record_Type :: enum u16 {
	A = 1,
	NS = 2,
	CNAME = 5,
	SOA = 6,
	PTR = 12,
	MX = 15,
	TXT = 16,
	AAAA = 28,
	SRV = 33,
	OPT = 41,
}

// CLASS_IN is the Internet class used by all records this package queries.
CLASS_IN :: u16(1)

// Family is the address family requested by a query.
Family :: enum u8 {
	IP4,
	IP6,
}

// Family_Mask selects which address families a query asks for.
Family_Mask :: bit_set[Family; u8]

FAMILY_IP4 :: Family_Mask{.IP4}
FAMILY_IP6 :: Family_Mask{.IP6}
FAMILY_BOTH :: Family_Mask{.IP4, .IP6}

// Transport is the DNS wire transport the caller should use for a send.
// TCP uses DNS two-byte length framing around the message.
Transport :: enum {
	UDP,
	TCP,
}

// Status is the outcome of feeding an event to the resolver state machine.
Status :: enum {
	Pending,
	Answered,
	NotFound,
	Failed,
}

// Header is the decoded 12-byte DNS header.
Header :: struct {
	id:                  u16,
	flags:               u16,
	is_response:         bool,
	opcode:              u8,
	authoritative:       bool,
	truncated:           bool,
	recursion_desired:   bool,
	recursion_available: bool,
	rcode:               Rcode,
	question_count:      u16,
	answer_count:        u16,
	authority_count:     u16,
	additional_count:    u16,
}

// Parsed_Record is one decoded answer record. Names are stored in the owning
// Parsed_Message's name buffer; use message_record_name / message_record_target.
Parsed_Record :: struct {
	name_off:   u16,
	name_len:   u16,
	rtype:      Record_Type,
	class:      u16,
	ttl:        u32,
	address:    net.Address, // A or AAAA address, nil otherwise
	target_off: u16,         // CNAME target in Parsed_Message.name_buf
	target_len: u16,
}

// Parsed_Message is a fixed-storage decode of one DNS response. It borrows no
// memory from the input packet and has a valid zero value.
Parsed_Message :: struct {
	header:           Header,
	has_question:     bool,
	question_name_off: u16,
	question_name_len: u16,
	question_type:    Record_Type,
	question_class:   u16,
	answers:          [MAX_PARSED_RECORDS]Parsed_Record,
	answer_count:     int,
	name_buf:         [NAME_STORE_SIZE]u8,
	name_len:         int,
}

// Config holds the resolver configuration. Slices are owned by the caller and
// must be freed with config_destroy when obtained from parse_resolv_conf or
// load_config. Zero timeout/attempts fields fall back to the defaults.
Config :: struct {
	nameservers: []net.Endpoint,
	search:      []string,
	ndots:       int,
	timeout:     time.Duration,
	attempts:    int,
}

// Hosts_Entry is one name-to-address mapping from an OS hosts file.
Hosts_Entry :: struct {
	address: net.Address,
	name:    string,
}

// Answer_Record is one resolved address and its TTL.
Answer_Record :: struct {
	address: net.Address,
	ttl:     u32,
}

// Answer is a borrowed view of the addresses collected by a Query. It stays
// valid until the Query is reused or destroyed.
Answer :: struct {
	records: []Answer_Record,
	min_ttl: u32,
}

// Resolv_Conf is an alias for Config used by the resolv.conf parser.
Resolv_Conf :: Config
