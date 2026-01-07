const std = @import("std");
const Server = @import("server.zig").Server;
const Store = @import("store.zig").Store;
const persistence = @import("persistence.zig");

pub const std_options = .{
    .log_level = .info,
};

const DEFAULT_PORT: u16 = 6379;
const DATA_FILE = "ziggy_cash.json";

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Parse command line arguments
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);

    var port: u16 = DEFAULT_PORT;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--port") or std.mem.eql(u8, args[i], "-p")) {
            if (i + 1 < args.len) {
                port = std.fmt.parseInt(u16, args[i + 1], 10) catch DEFAULT_PORT;
                i += 1;
            }
        } else if (std.mem.eql(u8, args[i], "--help") or std.mem.eql(u8, args[i], "-h")) {
            printUsage();
            return;
        }
    }

    // Initialize store
    var store = Store.init(allocator);
    defer store.deinit();

    // Load persisted data
    persistence.load(&store, allocator, DATA_FILE) catch |err| {
        std.log.warn("Failed to load data: {}", .{err});
    };

    const loaded_count = store.dbsize();
    if (loaded_count > 0) {
        std.log.info("Loaded {d} keys from {s}", .{ loaded_count, DATA_FILE });
    }

    // Initialize and run server
    var server = Server.init(allocator, &store, DATA_FILE);
    defer server.deinit();

    try server.listen(port);

    printBanner(port);

    try server.run();
}

fn printBanner(port: u16) void {
    std.debug.print(
        \\
        \\  _______ _                    _____          _
        \\ |___  (_) |                  / ____|        | |
        \\    / / _| | __ _ _   _      | |     __ _ ___| |__
        \\   / / | | |/ _` | | | |     | |    / _` / __| '_ \
        \\  / /__| | | (_| | |_| |     | |___| (_| \__ \ | | |
        \\ /_____|_|_|\__, |\__, |      \_____\__,_|___/_| |_|
        \\             __/ | __/ |
        \\            |___/ |___/
        \\
        \\ Simple Redis server in Zig
        \\ Port: {d}
        \\
        \\ Ready to accept connections.
        \\ Use redis-cli to connect: redis-cli -p {d}
        \\
        \\
    , .{ port, port });
}

fn printUsage() void {
    std.debug.print(
        \\Ziggy Cash - Simple Redis server in Zig
        \\
        \\Usage: ziggy_cash [options]
        \\
        \\Options:
        \\  -p, --port <port>    Port to listen on (default: 6379)
        \\  -h, --help           Show this help message
        \\
    , .{});
}
