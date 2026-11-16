package tigerbeetle

import "base:runtime"
import "core:dynlib"
import "core:strings"
import "core:sync"
import "core:time"

CLIENT_VERSION :: "0.17.9"
Account :: struct {
	id,
	debits_pending,
	debits_posted,
	credits_pending,
	credits_posted,
	user_data_128: u128,
	user_data_64:                                                                      u64,
	user_data_32,
	reserved,
	ledger:                                                    u32,
	code:                                                                              u16,
	flags: Account_Flags,
	timestamp:                                                                         u64,
}
Transfer :: struct {
	id,
	debit_account_id,
	credit_account_id,
	amount,
	pending_id,
	user_data_128: u128,
	user_data_64:                                                               u64,
	user_data_32,
	timeout,
	ledger:                                              u32,
	code:                                                                       u16,
	flags:                                                                      Transfer_Flags,
	timestamp:                                                                  u64,
}
Account_Flag :: enum {
	Linked,
	Debits_Must_Not_Exceed_Credits,
	Credits_Must_Not_Exceed_Debits,
	History,
	Imported,
	Closed,
}
Account_Flags :: bit_set[Account_Flag;u16]
Transfer_Flag :: enum {
	Linked,
	Pending,
	Post_Pending_Transfer,
	Void_Pending_Transfer,
	Balancing_Debit,
	Balancing_Credit,
	Closing_Debit,
	Closing_Credit,
	Imported,
}
Transfer_Flags :: bit_set[Transfer_Flag;u16]
Create_Account_Result :: struct {
	timestamp: u64,
	status:    Create_Account_Status,
	reserved:  u32,
}
Create_Transfer_Result :: struct {
	timestamp: u64,
	status:    Create_Transfer_Status,
	reserved:  u32,
}
Operation :: enum u8 {
	Lookup_Accounts  = 140,
	Lookup_Transfers = 141,
	Create_Accounts  = 146,
	Create_Transfers = 147,
}
Packet :: struct {
	user_data, data: rawptr,
	data_size:       u32,
	user_tag:        u16,
	operation:       Operation,
	status:          Packet_Status,
	opaque:          [64]u8,
}
Handle :: struct {
	opaque: [4]u64,
}
Completion :: #type proc "c" (
	user: uintptr,
	packet: ^Packet,
	timestamp: u64,
	result: [^]u8,
	size: u32,
)
Init :: #type proc "c" (
	client: ^Handle,
	cluster: [^]u8,
	addresses: [^]u8,
	size: u32,
	user: uintptr,
	complete: Completion,
) -> Init_Status
Submit :: #type proc "c" (
	client: ^Handle,
	packet: ^Packet,
) -> Client_Status
Deinit :: #type proc "c" (client: ^Handle) -> Client_Status
Error_Kind :: enum {
	None,
	Invalid_Config,
	Library_Unavailable,
	ABI_Unavailable,
	Initialization_Failed,
	Closed,
	Submit_Failed,
	Timed_Out,
	Packet_Failed,
	Invalid_Response,
}
Error :: struct {
	kind:   Error_Kind,
	init:   Init_Status,
	packet: Packet_Status,
}
// Pinned after open: never copy/move this value. Each client serializes requests.
Client :: struct {
	cluster_id: u128,
	handle:     Handle,
	library:    dynlib.Library,
	submit:     Submit,
	deinit:     Deinit,
	mutex:      sync.Mutex,
	open:       bool,
	timeout:    time.Duration,
}
Request :: struct {
	packet:   Packet,
	output:   []u8,
	count:    int,
	overflow: bool,
	done:     bool,
}
#assert(size_of(Account) == 128)
#assert(size_of(Transfer) == 128)
#assert(size_of(Packet) == 88)
#assert(size_of(Handle) == 32)
#assert(size_of(Create_Account_Result) == 16)
#assert(size_of(Create_Transfer_Result) == 16)
#assert(offset_of(Transfer, ledger) == 112)

client_open :: proc(
	client: ^Client,
	library_path: string,
	cluster: u128,
	addresses: string,
	timeout: time.Duration = 10 * time.Second,
) -> Error {
	if client == nil ||
	   client.open ||
	   client.library != nil ||
	   library_path == "" ||
	   addresses == "" ||
	   len(addresses) > 4096 ||
	   strings.contains_rune(addresses, 0) ||
	   timeout <= 0 ||
	   timeout > 60 * time.Second {
		return {kind = .Invalid_Config}
	}
	lib, ok := dynlib.load_library(library_path)
	if !ok {
		return {kind = .Library_Unavailable}
	}
	init_symbol, io := dynlib.symbol_address(lib, "tb_client_init")
	submit_symbol, so := dynlib.symbol_address(
		lib,
		"tb_client_submit",
	)
	deinit_symbol, deinit_ok := dynlib.symbol_address(
		lib,
		"tb_client_deinit",
	)
	if !io || !so || !deinit_ok {
		dynlib.unload_library(lib); return {kind = .ABI_Unavailable}
	}
	init := cast(Init)init_symbol
	cluster_bytes: [16]u8
	for i in 0 ..< 16 {cluster_bytes[i] = cast(u8)(cluster >> cast(uint)(i * 8))}
	status := init(
		&client.handle,
		raw_data(cluster_bytes[:]),
		raw_data(addresses),
		cast(u32)len(addresses),
		0,
		client_complete,
	)
	if status != .Success {
		dynlib.unload_library(lib)
		return {kind = .Initialization_Failed, init = status}
	}
	client.cluster_id = cluster
	client.library, client.submit, client.deinit, client.timeout, client.open =
		lib,
		cast(Submit)submit_symbol,
		cast(Deinit)deinit_symbol,
		timeout,
		true
	return {}
}
client_close :: proc(client: ^Client) {
	if client == nil {
		return
	}
	sync.mutex_lock(&client.mutex)
	defer sync.mutex_unlock(&client.mutex)
	client_close_locked(client)
}
client_close_locked :: proc(client: ^Client) {
	if client.open {
		client.deinit(&client.handle); client.open = false
	}
	if client.library != nil {
		dynlib.unload_library(client.library); client.library = nil
	}
	client.submit, client.deinit = nil, nil
}
client_complete :: proc "c" (
	user: uintptr,
	packet: ^Packet,
	timestamp: u64,
	result: [^]u8,
	size: u32,
) {
	context = runtime.default_context()
	request := cast(^Request)packet.user_data
	request.count = cast(int)size
	request.overflow =
		request.count > len(request.output) ||
		size > 0 && result == nil
	if !request.overflow && size > 0 {
		copy(request.output, result[:size])
	}
	// The packet and copied result must be visible before the caller continues.
	sync.atomic_store(&request.done, true)
}
bytes :: proc(items: []$T) -> []u8 {
	return (cast([^]u8)raw_data(items))[:len(items) * size_of(T)]
}
request :: proc(
	client: ^Client,
	operation: Operation,
	input, output: []u8,
) -> (
	int,
	Error,
) {
	if client == nil ||
	   len(input) == 0 ||
	   len(input) > 1 << 20 ||
	   len(output) > 1 << 20 {
		return 0, {kind = .Invalid_Config}
	}
	sync.mutex_lock(&client.mutex)
	defer sync.mutex_unlock(&client.mutex)
	if !client.open {
		return 0, {kind = .Closed}
	}
	r := Request {
		output = output,
	}
	r.packet = {
		user_data = &r,
		data      = raw_data(input),
		data_size = cast(u32)len(input),
		operation = operation,
	}
	if client.submit(&client.handle, &r.packet) != .OK {
		return 0, {kind = .Submit_Failed}
	}
	started := time.tick_now()
	for !sync.atomic_load(&r.done) {
		if time.tick_since(started) >= client.timeout {
			// Deinit joins native callbacks before the request's stack/data expire.
			// A timeout is uncertain: callers must recover using persisted IDs.
			client_close_locked(client)
			return 0, {kind = .Timed_Out}
		}
		time.sleep(time.Millisecond)
	}
	if r.packet.status != .OK {
		return 0, {kind = .Packet_Failed, packet = r.packet.status}
	}
	if r.overflow {
		return 0, {kind = .Invalid_Response}
	}
	return r.count, {}
}
create_accounts :: proc(
	client: ^Client,
	accounts: []Account,
	results: []Create_Account_Result,
) -> Error {
	if len(accounts) == 0 || len(results) < len(accounts) {
		return {kind = .Invalid_Config}
	}
	n, e := request(
		client,
		.Create_Accounts,
		bytes(accounts),
		bytes(results[:len(accounts)]),
	)
	if e.kind != .None {
		return e
	}
	if n != len(accounts) * size_of(Create_Account_Result) {
		return {kind = .Invalid_Response}
	}
	return {}
}
create_transfers :: proc(
	client: ^Client,
	transfers: []Transfer,
	results: []Create_Transfer_Result,
) -> Error {
	if len(transfers) == 0 || len(results) < len(transfers) {
		return {kind = .Invalid_Config}
	}
	n, e := request(
		client,
		.Create_Transfers,
		bytes(transfers),
		bytes(results[:len(transfers)]),
	)
	if e.kind != .None {
		return e
	}
	if n != len(transfers) * size_of(Create_Transfer_Result) {
		return {kind = .Invalid_Response}
	}
	return {}
}
lookup_accounts :: proc(
	client: ^Client,
	ids: []u128,
	results: []Account,
) -> (
	int,
	Error,
) {
	if len(ids) == 0 || len(results) < len(ids) {
		return 0, {kind = .Invalid_Config}
	}
	n, e := request(
		client,
		.Lookup_Accounts,
		bytes(ids),
		bytes(results[:len(ids)]),
	)
	if e.kind != .None {
		return 0, e
	}
	if n % size_of(Account) != 0 {
		return 0, {kind = .Invalid_Response}
	}
	return n / size_of(Account), {}
}
lookup_transfers :: proc(
	client: ^Client,
	ids: []u128,
	results: []Transfer,
) -> (
	int,
	Error,
) {
	if len(ids) == 0 || len(results) < len(ids) {
		return 0, {kind = .Invalid_Config}
	}
	n, e := request(
		client,
		.Lookup_Transfers,
		bytes(ids),
		bytes(results[:len(ids)]),
	)
	if e.kind != .None {
		return 0, e
	}
	if n % size_of(Transfer) != 0 {
		return 0, {kind = .Invalid_Response}
	}
	return n / size_of(Transfer), {}
}
// Compare immutable input fields; timestamp is assigned by the server.
transfer_matches :: proc(expected, actual: Transfer) -> bool {
	a, b := expected, actual; a.timestamp, b.timestamp = 0, 0
	return a == b
}

Create_Account_Status :: enum u32 {
	Created                                   = 0xFFFFFFFF,
	Linked_Event_Failed                       = 1,
	Linked_Event_Chain_Open                   = 2,
	Imported_Event_Expected                   = 22,
	Imported_Event_Not_Expected               = 23,
	Timestamp_Must_Be_Zero                    = 3,
	Imported_Event_Timestamp_Out_Of_Range     = 24,
	Imported_Event_Timestamp_Must_Not_Advance = 25,
	Reserved_Field                            = 4,
	Reserved_Flag                             = 5,
	Id_Must_Not_Be_Zero                       = 6,
	Id_Must_Not_Be_Int_Max                    = 7,
	Exists_With_Different_Flags               = 15,
	Exists_With_Different_User_Data_128       = 16,
	Exists_With_Different_User_Data_64        = 17,
	Exists_With_Different_User_Data_32        = 18,
	Exists_With_Different_Ledger              = 19,
	Exists_With_Different_Code                = 20,
	Exists                                    = 21,
	Flags_Are_Mutually_Exclusive              = 8,
	Debits_Pending_Must_Be_Zero               = 9,
	Debits_Posted_Must_Be_Zero                = 10,
	Credits_Pending_Must_Be_Zero              = 11,
	Credits_Posted_Must_Be_Zero               = 12,
	Ledger_Must_Not_Be_Zero                   = 13,
	Code_Must_Not_Be_Zero                     = 14,
	Imported_Event_Timestamp_Must_Not_Regress = 26,
}
Create_Transfer_Status :: enum u32 {
	Created                                               = 0xFFFFFFFF,
	Linked_Event_Failed                                   = 1,
	Linked_Event_Chain_Open                               = 2,
	Imported_Event_Expected                               = 56,
	Imported_Event_Not_Expected                           = 57,
	Timestamp_Must_Be_Zero                                = 3,
	Imported_Event_Timestamp_Out_Of_Range                 = 58,
	Imported_Event_Timestamp_Must_Not_Advance             = 59,
	Reserved_Flag                                         = 4,
	Id_Must_Not_Be_Zero                                   = 5,
	Id_Must_Not_Be_Int_Max                                = 6,
	Exists_With_Different_Flags                           = 36,
	Exists_With_Different_Pending_Id                      = 40,
	Exists_With_Different_Timeout                         = 44,
	Exists_With_Different_Debit_Account_Id                = 37,
	Exists_With_Different_Credit_Account_Id               = 38,
	Exists_With_Different_Amount                          = 39,
	Exists_With_Different_User_Data_128                   = 41,
	Exists_With_Different_User_Data_64                    = 42,
	Exists_With_Different_User_Data_32                    = 43,
	Exists_With_Different_Ledger                          = 67,
	Exists_With_Different_Code                            = 45,
	Exists                                                = 46,
	Id_Already_Failed                                     = 68,
	Flags_Are_Mutually_Exclusive                          = 7,
	Debit_Account_Id_Must_Not_Be_Zero                     = 8,
	Debit_Account_Id_Must_Not_Be_Int_Max                  = 9,
	Credit_Account_Id_Must_Not_Be_Zero                    = 10,
	Credit_Account_Id_Must_Not_Be_Int_Max                 = 11,
	Accounts_Must_Be_Different                            = 12,
	Pending_Id_Must_Be_Zero                               = 13,
	Pending_Id_Must_Not_Be_Zero                           = 14,
	Pending_Id_Must_Not_Be_Int_Max                        = 15,
	Pending_Id_Must_Be_Different                          = 16,
	Timeout_Reserved_For_Pending_Transfer                 = 17,
	Closing_Transfer_Must_Be_Pending                      = 64,
	Ledger_Must_Not_Be_Zero                               = 19,
	Code_Must_Not_Be_Zero                                 = 20,
	Debit_Account_Not_Found                               = 21,
	Credit_Account_Not_Found                              = 22,
	Accounts_Must_Have_The_Same_Ledger                    = 23,
	Transfer_Must_Have_The_Same_Ledger_As_Accounts        = 24,
	Pending_Transfer_Not_Found                            = 25,
	Pending_Transfer_Not_Pending                          = 26,
	Pending_Transfer_Has_Different_Debit_Account_Id       = 27,
	Pending_Transfer_Has_Different_Credit_Account_Id      = 28,
	Pending_Transfer_Has_Different_Ledger                 = 29,
	Pending_Transfer_Has_Different_Code                   = 30,
	Exceeds_Pending_Transfer_Amount                       = 31,
	Pending_Transfer_Has_Different_Amount                 = 32,
	Pending_Transfer_Already_Posted                       = 33,
	Pending_Transfer_Already_Voided                       = 34,
	Pending_Transfer_Expired                              = 35,
	Imported_Event_Timestamp_Must_Not_Regress             = 60,
	Imported_Event_Timestamp_Must_Postdate_Debit_Account  = 61,
	Imported_Event_Timestamp_Must_Postdate_Credit_Account = 62,
	Imported_Event_Timeout_Must_Be_Zero                   = 63,
	Debit_Account_Already_Closed                          = 65,
	Credit_Account_Already_Closed                         = 66,
	Overflows_Debits_Pending                              = 47,
	Overflows_Credits_Pending                             = 48,
	Overflows_Debits_Posted                               = 49,
	Overflows_Credits_Posted                              = 50,
	Overflows_Debits                                      = 51,
	Overflows_Credits                                     = 52,
	Overflows_Timeout                                     = 53,
	Exceeds_Credits                                       = 54,
	Exceeds_Debits                                        = 55,
}
Packet_Status :: enum u8 {
	OK                      = 0,
	Too_Much_Data           = 1,
	Client_Evicted          = 2,
	Client_Release_Too_Low  = 3,
	Client_Release_Too_High = 4,
	Client_Shutdown         = 5,
	Invalid_Operation       = 6,
	Invalid_Data_Size       = 7,
}
Init_Status :: enum i32 {
	Success                = 0,
	Unexpected             = 1,
	Out_Of_Memory          = 2,
	Address_Invalid        = 3,
	Address_Limit_Exceeded = 4,
	System_Resources       = 5,
	Network_Subsystem      = 6,
}
Client_Status :: enum i32 {
	OK      = 0,
	Invalid = 1,
}
