const std = @import("std");
const protocol = @import("protocol.zig");
const Store = @import("store.zig").Store;
const persistence = @import("persistence.zig");
const Allocator = std.mem.Allocator;

pub const CommandError = error{
    InvalidCommand,
    WrongNumberOfArguments,
    InvalidArgument,
    OutOfMemory,
    PersistenceError,
};

pub const Response = struct {
    data: std.ArrayList(u8),

    pub fn init(allocator: Allocator) Response {
        return .{ .data = std.ArrayList(u8).init(allocator) };
    }

    pub fn deinit(self: *Response) void {
        self.data.deinit();
    }

    pub fn writer(self: *Response) std.ArrayList(u8).Writer {
        return self.data.writer();
    }

    pub fn getResponse(self: *const Response) []const u8 {
        return self.data.items;
    }
};

pub fn execute(
    allocator: Allocator,
    store: *Store,
    command: []const protocol.RespValue,
    data_file: []const u8,
) !Response {
    var response = Response.init(allocator);
    errdefer response.deinit();

    if (command.len == 0) {
        try protocol.serializeError(response.writer(), "ERR empty command");
        return response;
    }

    const cmd_name = switch (command[0]) {
        .bulk_string => |s| s orelse {
            try protocol.serializeError(response.writer(), "ERR invalid command");
            return response;
        },
        else => {
            try protocol.serializeError(response.writer(), "ERR invalid command format");
            return response;
        },
    };

    const upper_cmd = try allocator.alloc(u8, cmd_name.len);
    defer allocator.free(upper_cmd);
    for (cmd_name, 0..) |c, i| {
        upper_cmd[i] = std.ascii.toUpper(c);
    }

    if (std.mem.eql(u8, upper_cmd, "PING")) {
        try handlePing(response.writer(), command);
    } else if (std.mem.eql(u8, upper_cmd, "GET")) {
        try handleGet(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "SET")) {
        try handleSet(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "DEL")) {
        try handleDel(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "EXPIRE")) {
        try handleExpire(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "TTL")) {
        try handleTtl(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "EXISTS")) {
        try handleExists(response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "KEYS")) {
        try handleKeys(allocator, response.writer(), store, command);
    } else if (std.mem.eql(u8, upper_cmd, "DBSIZE")) {
        try handleDbsize(response.writer(), store);
    } else if (std.mem.eql(u8, upper_cmd, "FLUSHDB") or std.mem.eql(u8, upper_cmd, "FLUSHALL")) {
        try handleFlush(response.writer(), store);
    } else if (std.mem.eql(u8, upper_cmd, "SAVE")) {
        try handleSave(response.writer(), store, data_file);
    } else if (std.mem.eql(u8, upper_cmd, "COMMAND")) {
        // redis-cli sends COMMAND DOCS on connect, just return empty array
        try response.writer().writeAll("*0\r\n");
    } else {
        try protocol.serializeError(response.writer(), "ERR unknown command");
    }

    return response;
}

fn handlePing(writer: anytype, command: []const protocol.RespValue) !void {
    if (command.len > 1) {
        const msg = getBulkString(command[1]) orelse {
            try protocol.serializeSimpleString(writer, "PONG");
            return;
        };
        try protocol.serializeBulkString(writer, msg);
    } else {
        try protocol.serializeSimpleString(writer, "PONG");
    }
}

fn handleGet(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len != 2) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'get' command");
        return;
    }

    const key = getBulkString(command[1]) orelse {
        try protocol.serializeError(writer, "ERR invalid key");
        return;
    };

    if (store.get(key)) |value| {
        try protocol.serializeBulkString(writer, value);
    } else {
        try protocol.serializeBulkString(writer, null);
    }
}

fn handleSet(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len < 3) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'set' command");
        return;
    }

    const key = getBulkString(command[1]) orelse {
        try protocol.serializeError(writer, "ERR invalid key");
        return;
    };

    const value = getBulkString(command[2]) orelse {
        try protocol.serializeError(writer, "ERR invalid value");
        return;
    };

    // Check for EX option (expiration in seconds)
    var ttl: ?i64 = null;
    var i: usize = 3;
    while (i < command.len) : (i += 1) {
        const opt = getBulkString(command[i]) orelse continue;
        if (std.ascii.eqlIgnoreCase(opt, "EX") and i + 1 < command.len) {
            const ttl_str = getBulkString(command[i + 1]) orelse continue;
            ttl = std.fmt.parseInt(i64, ttl_str, 10) catch null;
            i += 1;
        } else if (std.ascii.eqlIgnoreCase(opt, "PX") and i + 1 < command.len) {
            const ttl_str = getBulkString(command[i + 1]) orelse continue;
            const ms = std.fmt.parseInt(i64, ttl_str, 10) catch null;
            if (ms) |m| {
                ttl = @divFloor(m, 1000);
            }
            i += 1;
        }
    }

    if (ttl) |t| {
        store.setWithTtl(key, value, t) catch {
            try protocol.serializeError(writer, "ERR failed to set key");
            return;
        };
    } else {
        store.set(key, value) catch {
            try protocol.serializeError(writer, "ERR failed to set key");
            return;
        };
    }

    try protocol.serializeSimpleString(writer, "OK");
}

fn handleDel(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len < 2) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'del' command");
        return;
    }

    var deleted: i64 = 0;
    for (command[1..]) |arg| {
        const key = getBulkString(arg) orelse continue;
        if (store.delete(key)) {
            deleted += 1;
        }
    }

    try protocol.serializeInteger(writer, deleted);
}

fn handleExpire(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len != 3) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'expire' command");
        return;
    }

    const key = getBulkString(command[1]) orelse {
        try protocol.serializeError(writer, "ERR invalid key");
        return;
    };

    const ttl_str = getBulkString(command[2]) orelse {
        try protocol.serializeError(writer, "ERR invalid TTL");
        return;
    };

    const ttl_seconds = std.fmt.parseInt(i64, ttl_str, 10) catch {
        try protocol.serializeError(writer, "ERR value is not an integer or out of range");
        return;
    };

    if (store.expire(key, ttl_seconds)) {
        try protocol.serializeInteger(writer, 1);
    } else {
        try protocol.serializeInteger(writer, 0);
    }
}

fn handleTtl(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len != 2) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'ttl' command");
        return;
    }

    const key = getBulkString(command[1]) orelse {
        try protocol.serializeError(writer, "ERR invalid key");
        return;
    };

    const ttl_value = store.ttl(key);
    try protocol.serializeInteger(writer, ttl_value);
}

fn handleExists(writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    if (command.len < 2) {
        try protocol.serializeError(writer, "ERR wrong number of arguments for 'exists' command");
        return;
    }

    var count: i64 = 0;
    for (command[1..]) |arg| {
        const key = getBulkString(arg) orelse continue;
        if (store.exists(key)) {
            count += 1;
        }
    }

    try protocol.serializeInteger(writer, count);
}

fn handleKeys(allocator: Allocator, writer: anytype, store: *Store, command: []const protocol.RespValue) !void {
    _ = command; // pattern matching not implemented, return all keys

    const all_keys = try store.keys(allocator);
    defer {
        for (all_keys) |k| {
            allocator.free(k);
        }
        allocator.free(all_keys);
    }

    try protocol.serializeArray(writer, all_keys);
}

fn handleDbsize(writer: anytype, store: *Store) !void {
    const size = store.dbsize();
    try protocol.serializeInteger(writer, @intCast(size));
}

fn handleFlush(writer: anytype, store: *Store) !void {
    store.flush();
    try protocol.serializeSimpleString(writer, "OK");
}

fn handleSave(writer: anytype, store: *Store, data_file: []const u8) !void {
    persistence.save(store, data_file) catch {
        try protocol.serializeError(writer, "ERR failed to save data");
        return;
    };
    try protocol.serializeSimpleString(writer, "OK");
}

fn getBulkString(value: protocol.RespValue) ?[]const u8 {
    return switch (value) {
        .bulk_string => |s| s,
        .simple_string => |s| s,
        else => null,
    };
}
