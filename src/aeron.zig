const std = @import("std");
const aeronC = @import("aeronc.zig");

pub const FragmentHandler = aeronC.aeron_fragment_handler_t;
pub const Header = aeronC.aeron_header_t;
pub const DataHeader = aeronC.aeron_data_header_t;
pub const CncConstants = aeronC.aeron_cnc_constants_t;
pub const CounterReaderForeachFunc = aeronC.aeron_counters_reader_foreach_counter_func_t;

pub const PublicationResult = enum(c_long) {
    not_connected = aeronC.AERON_PUBLICATION_NOT_CONNECTED,
    back_pressured = aeronC.AERON_PUBLICATION_BACK_PRESSURED,
    admin_action = aeronC.AERON_PUBLICATION_ADMIN_ACTION,
    closed = aeronC.AERON_PUBLICATION_CLOSED,
    max_position_exceeded = aeronC.AERON_PUBLICATION_MAX_POSITION_EXCEEDED,
    other_error = aeronC.AERON_PUBLICATION_ERROR,
    _,

    pub fn isError(self: PublicationResult) bool {
        return @backingInt(self) < 0;
    }
};

fn err(e: c_int) !void {
    if (e < 0) {
        return error.AeronError;
    }
}

pub fn versionFull() [*c]const u8 {
    return aeronC.aeron_version_full();
}

pub fn versionText() [*c]const u8 {
    return aeronC.aeron_version_text();
}

pub fn errMsg() [*:0]const u8 {
    return aeronC.aeron_errmsg();
}

fn agentStartFunc(state: ?*anyopaque, role_name: [*c]const u8) callconv(.c) void {
    if (state != null) {
        const cpu: u8 = @intCast(@intFromPtr(state));
        _ = aeronC.aeron_thread_set_affinity(role_name, cpu);
    }
    _ = aeronC.aeron_thread_set_name("aeron-conductor");
}

pub const CountersReader = struct {
    reader: ?*aeronC.aeron_counters_reader_t,

    pub fn foreach(self: *CountersReader, f: CounterReaderForeachFunc, clientd: ?*anyopaque) void {
        aeronC.aeron_counters_reader_foreach_counter(self.reader.?, f, clientd);
    }
};

pub const Cnc = struct {
    cnc: *aeronC.aeron_cnc_t,

    pub fn init(dir: [*:0]const u8, timeout: i64) !Cnc {
        var cnc: ?*aeronC.aeron_cnc_t = undefined;
        try err(aeronC.aeron_cnc_init(&cnc, dir, timeout));
        return .{ .cnc = cnc.? };
    }

    pub fn heartbeat(self: *Cnc) i64 {
        return aeronC.aeron_cnc_to_driver_heartbeat(self.cnc);
    }

    pub fn constants(self: *Cnc) !CncConstants {
        var c: CncConstants = undefined;
        try err(aeronC.aeron_cnc_constants(self.cnc, &c));
        return c;
    }

    pub fn countersReader(self: *Cnc) !CountersReader {
        return CountersReader{
            .reader = aeronC.aeron_cnc_counters_reader(@ptrCast(self.cnc)),
        };
    }

    pub fn deinit(self: *Cnc) void {
        aeronC.aeron_cnc_close(self.cnc);
    }
};

pub const Context = struct {
    ctx: *aeronC.aeron_context_t,

    pub fn init() !Context {
        var ctx: ?*aeronC.aeron_context_t = undefined;
        try err(aeronC.aeron_context_init(&ctx));
        return Context{ .ctx = ctx.? };
    }

    pub fn setConductorCPU(self: Context, cpu: ?u8) !void {
        self.ctx.agent_on_start_func = agentStartFunc;
        self.ctx.agent_on_start_state = if (cpu != null) @ptrFromInt(cpu.?) else null;
    }

    pub fn setDir(self: Context, dir: [*:0]const u8) !void {
        return err(aeronC.aeron_context_set_dir(self.ctx, dir));
    }

    pub fn setClientName(self: Context, client_name: [*:0]const u8) !void {
        return err(aeronC.aeron_context_set_client_name(self.ctx, client_name));
    }

    pub fn setPreTouchMappedMemory(self: Context, value: bool) !void {
        return err(aeronC.aeron_context_set_pre_touch_mapped_memory(self.ctx, value));
    }

    pub fn deinit(self: Context) !void {
        return err(aeronC.aeron_context_close(self.ctx));
    }
};

pub const Aeron = struct {
    client: *aeronC.aeron_t,

    pub fn init(ctx: Context) !Aeron {
        var client: ?*aeronC.aeron_t = undefined;
        try err(aeronC.aeron_init(&client, ctx.ctx));
        return Aeron{ .client = client.? };
    }

    pub fn start(self: Aeron) !void {
        return err(aeronC.aeron_start(self.client));
    }

    pub fn countersReader(self: Aeron) !CountersReader {
        return .{ .reader = aeronC.aeron_counters_reader(self.client) orelse return error.AeronError };
    }

    pub fn addSubscription(self: Aeron, uri: [*:0]const u8, stream_id: i32) !Subscription {
        return self.addSubscriptionWithCallbacks(uri, stream_id, null, null, null);
    }

    /// Adds a subscription that reports images becoming available or unavailable to `handlers`.
    /// See `ImageHandlers` for the threading rules the callbacks must follow.
    /// `handlers` must outlive the subscription. Closing completes asynchronously on the client
    /// conductor, so keeping `handlers` alive until `Aeron.deinit` is the safe choice.
    pub fn addSubscriptionWithImageHandlers(self: Aeron, uri: [*:0]const u8, stream_id: i32, handlers: *const ImageHandlers) !Subscription {
        return self.addSubscriptionWithCallbacks(
            uri,
            stream_id,
            if (handlers.on_available != null) imageTrampoline(.on_available) else null,
            if (handlers.on_unavailable != null) imageTrampoline(.on_unavailable) else null,
            @constCast(handlers),
        );
    }

    fn addSubscriptionWithCallbacks(
        self: Aeron,
        uri: [*:0]const u8,
        stream_id: i32,
        on_available: aeronC.aeron_on_available_image_t,
        on_unavailable: aeronC.aeron_on_unavailable_image_t,
        clientd: ?*anyopaque,
    ) !Subscription {
        var as: ?*aeronC.aeron_async_add_subscription_t = undefined;
        try err(aeronC.aeron_async_add_subscription(&as, self.client, uri, stream_id, on_available, clientd, on_unavailable, clientd));

        var subscription: ?*aeronC.aeron_subscription_t = null;
        while (subscription == null) {
            try err(aeronC.aeron_async_add_subscription_poll(&subscription, as));
            if (std.os.linux.sched_yield() < 0) return error.AeronError;
        }
        return Subscription{ .subscription = subscription.? };
    }

    pub fn addPublication(self: Aeron, uri: [*:0]const u8, stream_id: i32) !Publication {
        var ap: ?*aeronC.aeron_async_add_publication_t = undefined;
        try err(aeronC.aeron_async_add_publication(&ap, self.client, uri, stream_id));

        var publication: ?*aeronC.aeron_publication_t = null;
        while (publication == null) {
            try err(aeronC.aeron_async_add_publication_poll(&publication, ap));
            if (std.os.linux.sched_yield() < 0) return error.AeronError;
        }
        return Publication{ .publication = publication.? };
    }

    pub fn addExclusivePublication(self: Aeron, uri: [*:0]const u8, stream_id: i32) !ExclusivePublication {
        var ap: ?*aeronC.aeron_async_add_exclusive_publication_t = undefined;
        try err(aeronC.aeron_async_add_exclusive_publication(&ap, self.client, uri, stream_id));

        var publication: ?*aeronC.aeron_exclusive_publication_t = null;
        while (publication == null) {
            try err(aeronC.aeron_async_add_exclusive_publication_poll(&publication, ap));
            if (std.os.linux.sched_yield() < 0) return error.AeronError;
        }
        return ExclusivePublication{ .publication = publication.? };
    }

    pub fn deinit(self: Aeron) !void {
        return err(aeronC.aeron_close(self.client));
    }
};

pub const Subscription = struct {
    subscription: *aeronC.aeron_subscription_t,

    pub fn poll(self: Subscription, handler: FragmentHandler, clientd: ?*anyopaque, limit: usize) i32 {
        return aeronC.aeron_subscription_poll(self.subscription, handler, clientd, limit);
    }

    /// Returns true if the subscription has at least one connected image.
    pub fn isConnected(self: Subscription) bool {
        return aeronC.aeron_subscription_is_connected(self.subscription);
    }

    /// Returns the number of images (one per publisher session) the subscription currently has.
    pub fn imageCount(self: Subscription) !usize {
        const count = aeronC.aeron_subscription_image_count(self.subscription);
        try err(count);
        return @intCast(count);
    }

    /// Returns true if the image for `session_id` exists and is not closed.
    /// Allocation-free, so it is safe to call from the polling thread.
    pub fn isImageConnected(self: Subscription, session_id: i32) bool {
        const image = aeronC.aeron_subscription_image_by_session_id(self.subscription, session_id) orelse return false;
        // The lookup takes a reference on the image, which must be released or the image leaks.
        defer _ = aeronC.aeron_subscription_image_release(self.subscription, image);
        return !aeronC.aeron_image_is_closed(image);
    }

    pub fn deinit(self: Subscription) !void {
        return err(aeronC.aeron_subscription_close(self.subscription, null, null));
    }
};

/// A single publisher session's stream on a subscription.
/// When passed to an `ImageHandler`, it is only valid for the duration of that callback.
pub const Image = struct {
    image: *aeronC.aeron_image_t,

    /// Returns the session ID of the publication this image belongs to.
    pub fn sessionId(self: Image) !i32 {
        var constants: aeronC.aeron_image_constants_t = undefined;
        try err(aeronC.aeron_image_constants(self.image, &constants));
        return constants.session_id;
    }
};

/// Callback invoked when an image becomes available or unavailable on a subscription.
pub const ImageHandler = *const fn (clientd: ?*anyopaque, subscription: Subscription, image: Image) void;

/// Image callbacks for `Aeron.addSubscriptionWithImageHandlers`.
///
/// The callbacks run on the Aeron client conductor thread, not the polling thread. Hand state
/// to the polling thread through atomics, and do not block or poll inside a callback. The
/// `Image` is only valid for the duration of the callback.
pub const ImageHandlers = struct {
    /// Called when a new publisher session's image joins the subscription.
    on_available: ?ImageHandler = null,
    /// Called when a publisher session's image leaves the subscription.
    on_unavailable: ?ImageHandler = null,
    /// Passed unchanged to both callbacks.
    clientd: ?*anyopaque = null,
};

/// Returns a C callback that receives an `ImageHandlers` as its clientd and forwards to the
/// handler selected by `handler`.
fn imageTrampoline(
    comptime handler: std.meta.FieldEnum(ImageHandlers),
) fn (?*anyopaque, ?*aeronC.aeron_subscription_t, ?*aeronC.aeron_image_t) callconv(.c) void {
    return struct {
        fn call(clientd: ?*anyopaque, subscription: ?*aeronC.aeron_subscription_t, image: ?*aeronC.aeron_image_t) callconv(.c) void {
            const handlers: *const ImageHandlers = @ptrCast(@alignCast(clientd orelse return));
            const callback = @field(handlers, @tagName(handler)) orelse return;
            callback(
                handlers.clientd,
                .{ .subscription = subscription orelse return },
                .{ .image = image orelse return },
            );
        }
    }.call;
}

pub const Publication = extern struct {
    publication: *aeronC.aeron_publication_t,

    pub fn tryClaim(self: Publication, length: usize, claim: *BufferClaim) PublicationResult {
        return @fromBackingInt(@intCast(aeronC.aeron_publication_try_claim(self.publication, length, &claim.claim)));
    }

    pub fn deinit(self: Publication) !void {
        return err(aeronC.aeron_publication_close(self.publication, null, null));
    }
};

pub const ExclusivePublication = struct {
    publication: *aeronC.aeron_exclusive_publication_t,

    pub fn tryClaim(self: ExclusivePublication, length: usize, claim: *BufferClaim) PublicationResult {
        return @fromBackingInt(@intCast(aeronC.aeron_exclusive_publication_try_claim(self.publication, length, &claim.claim)));
    }

    pub fn deinit(self: ExclusivePublication) !void {
        return err(aeronC.aeron_exclusive_publication_close(self.publication, null, null));
    }
};

pub const BufferClaim = struct {
    claim: aeronC.aeron_buffer_claim_t,

    pub fn commit(self: *BufferClaim) !void {
        return err(aeronC.aeron_buffer_claim_commit(&self.claim));
    }

    pub fn abort(self: *BufferClaim) !void {
        return err(aeronC.aeron_buffer_claim_abort(&self.claim));
    }
};

test "ImageHandlers defaults to no callbacks" {
    const handlers: ImageHandlers = .{};
    try std.testing.expectEqual(null, handlers.on_available);
    try std.testing.expectEqual(null, handlers.on_unavailable);
    try std.testing.expectEqual(null, handlers.clientd);
}

test "image trampolines match the C handler typedefs" {
    comptime {
        std.debug.assert(@TypeOf(&imageTrampoline(.on_available)) == @typeInfo(aeronC.aeron_on_available_image_t).optional.child);
        std.debug.assert(@TypeOf(&imageTrampoline(.on_unavailable)) == @typeInfo(aeronC.aeron_on_unavailable_image_t).optional.child);
    }
}

test "image trampolines forward to the matching handler" {
    const Recorder = struct {
        available: ?*aeronC.aeron_image_t = null,
        unavailable: ?*aeronC.aeron_image_t = null,

        fn onAvailable(clientd: ?*anyopaque, _: Subscription, image: Image) void {
            const self: *@This() = @ptrCast(@alignCast(clientd.?));
            self.available = image.image;
        }

        fn onUnavailable(clientd: ?*anyopaque, _: Subscription, image: Image) void {
            const self: *@This() = @ptrCast(@alignCast(clientd.?));
            self.unavailable = image.image;
        }
    };

    var recorder: Recorder = .{};
    const handlers: ImageHandlers = .{
        .on_available = Recorder.onAvailable,
        .on_unavailable = Recorder.onUnavailable,
        .clientd = &recorder,
    };
    // The trampolines only forward these pointers, so placeholder addresses are enough.
    const subscription: *aeronC.aeron_subscription_t = @ptrFromInt(0x1000);
    const first: *aeronC.aeron_image_t = @ptrFromInt(0x2000);
    const second: *aeronC.aeron_image_t = @ptrFromInt(0x3000);

    imageTrampoline(.on_available)(@constCast(&handlers), subscription, first);
    imageTrampoline(.on_unavailable)(@constCast(&handlers), subscription, second);

    try std.testing.expectEqual(first, recorder.available.?);
    try std.testing.expectEqual(second, recorder.unavailable.?);
}
