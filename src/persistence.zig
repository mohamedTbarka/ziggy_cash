const std = @import("std");
const Store = @import("store.zig").Store;
const Entry = @import("store.zig").Entry;

pub const PersistenceError = error{
    FileError,
    ParseError,
    OutOfMemory,
};

pub fn save(store: *Store, file_path: []const u8) !void {
    const file = std.fs.cwd().createFile(file_path, .{}) catch return PersistenceError.FileError;
    defer file.close();

    var writer = std.io.bufferedWriter(file.writer());
    var json_writer = std.json.writeStream(writer.writer(), .{});

    json_writer.beginArray() catch return PersistenceError.FileError;

    var it = store.getAllEntries().iterator();
    while (it.next()) |entry| {
        // Skip expired entries
        if (entry.value_ptr.isExpired()) continue;

        json_writer.beginObject() catch return PersistenceError.FileError;

        json_writer.objectField("key") catch return PersistenceError.FileError;
        json_writer.write(entry.key_ptr.*) catch return PersistenceError.FileError;

        json_writer.objectField("value") catch return PersistenceError.FileError;
        json_writer.write(entry.value_ptr.value) catch return PersistenceError.FileError;

        json_writer.objectField("expires_at") catch return PersistenceError.FileError;
        if (entry.value_ptr.expires_at) |exp| {
            json_writer.write(exp) catch return PersistenceError.FileError;
        } else {
            json_writer.write(null) catch return PersistenceError.FileError;
        }

        json_writer.endObject() catch return PersistenceError.FileError;
    }

    json_writer.endArray() catch return PersistenceError.FileError;
    writer.flush() catch return PersistenceError.FileError;
}

pub fn load(store: *Store, allocator: std.mem.Allocator, file_path: []const u8) !void {
    const file = std.fs.cwd().openFile(file_path, .{}) catch |err| {
        if (err == error.FileNotFound) {
            return; // No data file, start fresh
        }
        return PersistenceError.FileError;
    };
    defer file.close();

    const content = file.readToEndAlloc(allocator, 1024 * 1024 * 100) catch return PersistenceError.FileError; // 100MB max
    defer allocator.free(content);

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, content, .{}) catch return PersistenceError.ParseError;
    defer parsed.deinit();

    const arr = switch (parsed.value) {
        .array => |a| a,
        else => return PersistenceError.ParseError,
    };

    for (arr.items) |item| {
        const obj = switch (item) {
            .object => |o| o,
            else => continue,
        };

        const key_val = obj.get("key") orelse continue;
        const value_val = obj.get("value") orelse continue;
        const expires_val = obj.get("expires_at");

        const key = switch (key_val) {
            .string => |s| s,
            else => continue,
        };

        const value = switch (value_val) {
            .string => |s| s,
            else => continue,
        };

        var expires_at: ?i64 = null;
        if (expires_val) |ev| {
            expires_at = switch (ev) {
                .integer => |i| i,
                .null => null,
                else => null,
            };
        }

        store.loadEntry(key, value, expires_at) catch continue;
    }
}
