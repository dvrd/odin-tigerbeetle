package tests

import tb "shared:tigerbeetle"
import "base:runtime"
import "core:sync"
import "core:thread"
import "core:time"

Mode :: enum {
	Reply_Inline,
	Reply_Later,
	Never_Reply,
	Reject_Submit,
}

// Stands in for libtb_client: one per test, reached through Handle.opaque[0].
Fake :: struct {
	mode:    Mode,
	reply:   []u8,
	status:  tb.Packet_Status,
	delay:   time.Duration,
	submits: int,
	deinits: int,
	worker:  ^thread.Thread,
	packet:  ^tb.Packet,
}

fake_client :: proc(fake: ^Fake, timeout: time.Duration = time.Second) -> tb.Client {
	client := tb.Client {
		submit  = fake_submit,
		deinit  = fake_deinit,
		open    = true,
		timeout = timeout,
	}

	client.handle.opaque[0] = u64(uintptr(fake))

	return client
}

fake_of :: proc "contextless" (handle: ^tb.Handle) -> ^Fake {
	return cast(^Fake)uintptr(handle.opaque[0])
}

fake_complete :: proc "contextless" (fake: ^Fake, packet: ^tb.Packet) {
	packet.status = fake.status
	result: [^]u8
	if len(fake.reply) > 0 {
		result = raw_data(fake.reply)
	}

	tb.client_complete(0, packet, 0, result, u32(len(fake.reply)))
}

fake_submit :: proc "c" (handle: ^tb.Handle, packet: ^tb.Packet) -> tb.Client_Status {
	context = runtime.default_context()
	fake := fake_of(handle)
	sync.atomic_add(&fake.submits, 1)

	switch fake.mode {
	case .Reject_Submit:
		return .Invalid
	case .Never_Reply:
	case .Reply_Inline:
		fake_complete(fake, packet)
	case .Reply_Later:
		fake.packet = packet
		fake.worker = thread.create_and_start_with_data(fake, proc(data: rawptr) {
				fake := cast(^Fake)data
				time.sleep(fake.delay)
				fake_complete(fake, fake.packet)
			})
	}

	return .OK
}

fake_deinit :: proc "c" (handle: ^tb.Handle) -> tb.Client_Status {
	sync.atomic_add(&fake_of(handle).deinits, 1)

	return .OK
}

fake_finish :: proc(fake: ^Fake) {
	if fake.worker != nil {
		thread.join(fake.worker)
		thread.destroy(fake.worker)
		fake.worker = nil
	}
}
