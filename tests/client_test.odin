package tests

import tb "shared:tigerbeetle"
import "core:sync"
import "core:testing"
import "core:time"

@(test)
abi_struct_sizes_and_offsets_match_tb_client_header :: proc(t: ^testing.T) {
	testing.expect_value(t, size_of(tb.Account), 128)
	testing.expect_value(t, size_of(tb.Transfer), 128)
	testing.expect_value(t, size_of(tb.Packet), 88)
	testing.expect_value(t, size_of(tb.Handle), 32)
	testing.expect_value(t, size_of(tb.Create_Account_Result), 16)
	testing.expect_value(t, size_of(tb.Create_Transfer_Result), 16)
	testing.expect_value(t, size_of(tb.Account_Flags), 2)
	testing.expect_value(t, size_of(tb.Transfer_Flags), 2)

	testing.expect_value(t, offset_of(tb.Account, user_data_128), 80)
	testing.expect_value(t, offset_of(tb.Account, user_data_64), 96)
	testing.expect_value(t, offset_of(tb.Account, user_data_32), 104)
	testing.expect_value(t, offset_of(tb.Account, ledger), 112)
	testing.expect_value(t, offset_of(tb.Account, code), 116)
	testing.expect_value(t, offset_of(tb.Account, flags), 118)
	testing.expect_value(t, offset_of(tb.Account, timestamp), 120)

	testing.expect_value(t, offset_of(tb.Transfer, user_data_128), 80)
	testing.expect_value(t, offset_of(tb.Transfer, user_data_64), 96)
	testing.expect_value(t, offset_of(tb.Transfer, user_data_32), 104)
	testing.expect_value(t, offset_of(tb.Transfer, timeout), 108)
	testing.expect_value(t, offset_of(tb.Transfer, ledger), 112)
	testing.expect_value(t, offset_of(tb.Transfer, code), 116)
	testing.expect_value(t, offset_of(tb.Transfer, flags), 118)
	testing.expect_value(t, offset_of(tb.Transfer, timestamp), 120)

	testing.expect_value(t, offset_of(tb.Packet, data), 8)
	testing.expect_value(t, offset_of(tb.Packet, data_size), 16)
	testing.expect_value(t, offset_of(tb.Packet, user_tag), 20)
	testing.expect_value(t, offset_of(tb.Packet, operation), 22)
	testing.expect_value(t, offset_of(tb.Packet, status), 23)
	testing.expect_value(t, offset_of(tb.Packet, opaque), 24)

	testing.expect_value(t, offset_of(tb.Create_Account_Result, status), 8)
	testing.expect_value(t, offset_of(tb.Create_Transfer_Result, status), 8)
}

@(test)
abi_enums_and_flag_bits_match_tb_client_header :: proc(t: ^testing.T) {
	testing.expect_value(t, u8(tb.Operation.Lookup_Accounts), 140)
	testing.expect_value(t, u8(tb.Operation.Lookup_Transfers), 141)
	testing.expect_value(t, u8(tb.Operation.Create_Accounts), 146)
	testing.expect_value(t, u8(tb.Operation.Create_Transfers), 147)

	testing.expect_value(t, transmute(u16)tb.Account_Flags{.Linked}, 1)
	testing.expect_value(t, transmute(u16)tb.Account_Flags{.Closed}, 1 << 5)
	testing.expect_value(t, transmute(u16)tb.Transfer_Flags{.Pending}, 1 << 1)
	testing.expect_value(t, transmute(u16)tb.Transfer_Flags{.Imported}, 1 << 8)

	testing.expect_value(t, u32(tb.Create_Account_Status.Created), 0xFFFFFFFF)
	testing.expect_value(t, u32(tb.Create_Transfer_Status.Created), 0xFFFFFFFF)
	testing.expect_value(t, u32(tb.Create_Transfer_Status.Exceeds_Debits), 55)
	testing.expect_value(t, u8(tb.Packet_Status.Invalid_Data_Size), 7)
	testing.expect_value(t, i32(tb.Init_Status.Network_Subsystem), 6)
	testing.expect_value(t, i32(tb.Client_Status.Invalid), 1)
}

@(test)
bytes_views_a_slice_as_its_backing_octets :: proc(t: ^testing.T) {
	ids := [2]u128{1, 2}
	view := tb.bytes(ids[:])

	testing.expect_value(t, len(view), 32)
	testing.expect_value(t, view[0], 1)
	testing.expect_value(t, view[16], 2)
}

@(test)
transfer_matches_ignores_only_the_server_timestamp :: proc(t: ^testing.T) {
	a := tb.Transfer {
		id     = 1,
		amount = 5,
		ledger = 1,
		code   = 2,
	}
	b := a
	b.timestamp = 99
	testing.expect(t, tb.transfer_matches(a, b))

	b.amount = 6
	testing.expect(t, !tb.transfer_matches(a, b))
}

@(test)
client_complete_copies_the_result_and_posts_the_semaphore :: proc(t: ^testing.T) {
	output: [4]u8
	request := tb.Request {
		output = output[:],
	}
	packet := tb.Packet {
		user_data = &request,
	}
	reply := [3]u8{7, 8, 9}

	testing.expect(t, !sync.sema_wait_with_timeout(&request.done, time.Millisecond), "not posted before completion")

	tb.client_complete(0, &packet, 0, raw_data(reply[:]), 3)

	testing.expect(t, sync.sema_wait_with_timeout(&request.done, time.Second), "posted by completion")
	testing.expect_value(t, request.count, 3)
	testing.expect(t, !request.overflow)
	testing.expect_value(t, output[0], 7)
	testing.expect_value(t, output[2], 9)
}

@(test)
client_complete_flags_overflow_and_null_results :: proc(t: ^testing.T) {
	output: [2]u8
	request := tb.Request {
		output = output[:],
	}
	packet := tb.Packet {
		user_data = &request,
	}
	reply := [3]u8{1, 2, 3}

	tb.client_complete(0, &packet, 0, raw_data(reply[:]), 3)
	testing.expect(t, request.overflow, "reply larger than the output buffer")
	testing.expect_value(t, output[0], 0)

	request = {
		output = output[:],
	}
	tb.client_complete(0, &packet, 0, nil, 1)
	testing.expect(t, request.overflow, "non-empty size with a null result")
	testing.expect(t, sync.sema_wait_with_timeout(&request.done, time.Second))
}

@(test)
create_accounts_returns_the_per_event_results :: proc(t: ^testing.T) {
	results_in := [2]tb.Create_Account_Result{{timestamp = 1, status = .Created}, {timestamp = 2, status = .Exists}}
	fake := Fake {
		reply = tb.bytes(results_in[:]),
	}
	client := fake_client(&fake)
	accounts := [2]tb.Account{{id = 1, ledger = 1, code = 1}, {id = 2, ledger = 1, code = 1}}
	results: [2]tb.Create_Account_Result

	error := tb.create_accounts(&client, accounts[:], results[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, results[0].status, tb.Create_Account_Status.Created)
	testing.expect_value(t, results[1].status, tb.Create_Account_Status.Exists)
	testing.expect_value(t, results[1].timestamp, 2)
	testing.expect_value(t, fake.submits, 1)
}

@(test)
create_transfers_returns_the_per_event_results :: proc(t: ^testing.T) {
	results_in := [1]tb.Create_Transfer_Result{{timestamp = 5, status = .Exceeds_Credits}}
	fake := Fake {
		reply = tb.bytes(results_in[:]),
	}
	client := fake_client(&fake)
	transfers := [1]tb.Transfer{{id = 9, debit_account_id = 1, credit_account_id = 2, amount = 1, ledger = 1, code = 1}}
	results: [1]tb.Create_Transfer_Result

	error := tb.create_transfers(&client, transfers[:], results[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, results[0].status, tb.Create_Transfer_Status.Exceeds_Credits)
}

@(test)
create_batches_reject_a_reply_that_does_not_cover_every_event :: proc(t: ^testing.T) {
	one := [1]tb.Create_Account_Result{{status = .Created}}
	fake := Fake {
		reply = tb.bytes(one[:]),
	}
	client := fake_client(&fake)
	accounts := [2]tb.Account{{id = 1}, {id = 2}}
	results: [2]tb.Create_Account_Result

	testing.expect_value(
		t,
		tb.create_accounts(&client, accounts[:], results[:]).kind,
		tb.Error_Kind.Invalid_Response,
	)

	ragged := [20]u8{}
	fake.reply = ragged[:]
	testing.expect_value(
		t,
		tb.create_accounts(&client, accounts[:], results[:]).kind,
		tb.Error_Kind.Invalid_Response,
	)
}

@(test)
lookup_accounts_and_transfers_return_whole_record_counts :: proc(t: ^testing.T) {
	found := [1]tb.Account{{id = 4, ledger = 3, code = 2}}
	fake := Fake {
		reply = tb.bytes(found[:]),
	}
	client := fake_client(&fake)
	ids := [2]u128{4, 5}
	accounts: [2]tb.Account

	count, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, accounts[0].id, 4)
	testing.expect_value(t, accounts[0].ledger, 3)

	moved := [2]tb.Transfer{{id = 8, amount = 3}, {id = 9, amount = 4}}
	fake.reply = tb.bytes(moved[:])
	transfers: [2]tb.Transfer

	count, error = tb.lookup_transfers(&client, ids[:], transfers[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, count, 2)
	testing.expect_value(t, transfers[1].amount, 4)

	fake.reply = tb.bytes(moved[:])[:100]
	_, error = tb.lookup_transfers(&client, ids[:], transfers[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Response)

	fake.reply = nil
	count, error = tb.lookup_accounts(&client, ids[:], accounts[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, count, 0)
}

@(test)
reply_larger_than_the_result_buffer_is_an_invalid_response :: proc(t: ^testing.T) {
	found := [2]tb.Account{{id = 1}, {id = 2}}
	fake := Fake {
		reply = tb.bytes(found[:]),
	}
	client := fake_client(&fake)
	ids := [1]u128{1}
	accounts: [1]tb.Account

	_, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Response)
}

@(test)
packet_failure_reports_the_native_status :: proc(t: ^testing.T) {
	fake := Fake {
		status = .Client_Evicted,
	}
	client := fake_client(&fake)
	ids := [1]u128{1}
	accounts: [1]tb.Account

	_, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.Packet_Failed)
	testing.expect_value(t, error.packet, tb.Packet_Status.Client_Evicted)
	testing.expect(t, client.open, "a failed packet leaves the client open")
}

@(test)
submit_rejection_is_reported_without_waiting :: proc(t: ^testing.T) {
	fake := Fake {
		mode = .Reject_Submit,
	}
	client := fake_client(&fake, 10 * time.Second)
	ids := [1]u128{1}
	accounts: [1]tb.Account
	started := time.tick_now()

	_, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.Submit_Failed)
	testing.expect(t, time.tick_since(started) < 5 * time.Second)
}

@(test)
completion_from_another_thread_wakes_the_waiting_request :: proc(t: ^testing.T) {
	found := [1]tb.Account{{id = 1}}
	fake := Fake {
		mode  = .Reply_Later,
		reply = tb.bytes(found[:]),
		delay = 20 * time.Millisecond,
	}
	client := fake_client(&fake, 5 * time.Second)
	defer fake_finish(&fake)
	ids := [1]u128{1}
	accounts: [1]tb.Account
	started := time.tick_now()

	count, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.None)
	testing.expect_value(t, count, 1)
	testing.expect(t, time.tick_since(started) >= 20 * time.Millisecond, "waited for the completion")
	testing.expect(t, time.tick_since(started) < 4 * time.Second, "did not run to the timeout")
	testing.expect_value(t, fake.deinits, 0)
}

@(test)
timeout_closes_the_client_and_later_requests_see_it_closed :: proc(t: ^testing.T) {
	fake := Fake {
		mode = .Never_Reply,
	}
	client := fake_client(&fake, 30 * time.Millisecond)
	ids := [1]u128{1}
	accounts: [1]tb.Account
	started := time.tick_now()

	_, error := tb.lookup_accounts(&client, ids[:], accounts[:])

	testing.expect_value(t, error.kind, tb.Error_Kind.Timed_Out)
	testing.expect(t, time.tick_since(started) >= 30 * time.Millisecond)
	testing.expect(t, !client.open)
	testing.expect_value(t, fake.deinits, 1)
	testing.expect(t, client.submit == nil && client.deinit == nil)

	_, error = tb.lookup_accounts(&client, ids[:], accounts[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.Closed)
	testing.expect_value(t, fake.submits, 1)

	tb.client_close(&client)
	testing.expect_value(t, fake.deinits, 1)
}

@(test)
invalid_arguments_are_rejected_before_any_submit :: proc(t: ^testing.T) {
	fake := Fake{}
	client := fake_client(&fake)
	ids := [2]u128{1, 2}
	accounts: [2]tb.Account
	one: [1]tb.Account
	empty: []u128

	_, error := tb.lookup_accounts(&client, empty, accounts[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Config)

	_, error = tb.lookup_accounts(&client, ids[:], one[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Config)

	_, error = tb.lookup_transfers(nil, ids[:], nil)
	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Config)

	testing.expect_value(t, tb.create_accounts(&client, nil, nil).kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.create_transfers(&client, nil, nil).kind, tb.Error_Kind.Invalid_Config)

	_, error = tb.lookup_accounts(nil, ids[:], accounts[:])
	testing.expect_value(t, error.kind, tb.Error_Kind.Invalid_Config)

	testing.expect_value(t, fake.submits, 0)
}

@(test)
client_open_validates_its_configuration_before_loading_anything :: proc(t: ^testing.T) {
	client: tb.Client

	testing.expect_value(t, tb.client_open(nil, "lib", 0, "3000").kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.client_open(&client, "", 0, "3000").kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.client_open(&client, "lib", 0, "").kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.client_open(&client, "lib", 0, "30\x0000").kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.client_open(&client, "lib", 0, "3000", 0).kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(t, tb.client_open(&client, "lib", 0, "3000", 61 * time.Second).kind, tb.Error_Kind.Invalid_Config)
	testing.expect_value(
		t,
		tb.client_open(&client, "/nonexistent/libtb_client.so", 0, "3000").kind,
		tb.Error_Kind.Library_Unavailable,
	)
	testing.expect(t, !client.open)
}
