const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    value: []const u8,
    expires_at: ?i64, // milliseconds timestamp, null = no expiration

    pub fn isExpired(self: *const Entry) bool {
        if (self.expires_at) |exp| {
            return std.time.milliTimestamp() > exp;
        }
        return false;
    }
};

pub const Store = struct {
    data: std.StringHashMap(Entry),
    allocator: Allocator,

    pub fn init(allocator: Allocator) Store {
        return .{
            .data = std.StringHashMap(Entry).init(allocator),
            .allocator = allocator,
        };
    }

    pub fn deinit(self: *Store) void {
        var it = self.data.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.value);
        }
        self.data.deinit();
    }

    pub fn get(self: *Store, key: []const u8) ?[]const u8 {
        if (self.data.getPtr(key)) |entry| {
            if (entry.isExpired()) {
                _ = self.deleteInternal(key);
                return null;
            }
            return entry.value;
        }
        return null;
    }

    pub fn set(self: *Store, key: []const u8, value: []const u8) !void {
        // Remove old entry if exists
        if (self.data.fetchRemove(key)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value.value);
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);

        try self.data.put(key_copy, Entry{
            .value = value_copy,
            .expires_at = null,
        });
    }

    pub fn setWithTtl(self: *Store, key: []const u8, value: []const u8, ttl_seconds: i64) !void {
        if (self.data.fetchRemove(key)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value.value);
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);

        const expires_at = std.time.milliTimestamp() + (ttl_seconds * 1000);

        try self.data.put(key_copy, Entry{
            .value = value_copy,
            .expires_at = expires_at,
        });
    }

    pub fn delete(self: *Store, key: []const u8) bool {
        return self.deleteInternal(key);
    }

    fn deleteInternal(self: *Store, key: []const u8) bool {
        if (self.data.fetchRemove(key)) |old| {
            self.allocator.free(old.key);
            self.allocator.free(old.value.value);
            return true;
        }
        return false;
    }

    pub fn expire(self: *Store, key: []const u8, ttl_seconds: i64) bool {
        if (self.data.getPtr(key)) |entry| {
            if (entry.isExpired()) {
                _ = self.deleteInternal(key);
                return false;
            }
            entry.expires_at = std.time.milliTimestamp() + (ttl_seconds * 1000);
            return true;
        }
        return false;
    }

    pub fn ttl(self: *Store, key: []const u8) i64 {
        if (self.data.getPtr(key)) |entry| {
            if (entry.isExpired()) {
                _ = self.deleteInternal(key);
                return -2; // Key does not exist
            }
            if (entry.expires_at) |exp| {
                const remaining = exp - std.time.milliTimestamp();
                if (remaining < 0) {
                    _ = self.deleteInternal(key);
                    return -2;
                }
                return @divFloor(remaining, 1000);
            }
            return -1; // Key exists but has no TTL
        }
        return -2; // Key does not exist
    }

    pub fn exists(self: *Store, key: []const u8) bool {
        if (self.data.getPtr(key)) |entry| {
            if (entry.isExpired()) {
                _ = self.deleteInternal(key);
                return false;
            }
            return true;
        }
        return false;
    }

    pub fn keys(self: *Store, allocator: Allocator) ![][]const u8 {
        var result = std.ArrayList([]const u8).init(allocator);
        errdefer {
            for (result.items) |item| {
                allocator.free(item);
            }
            result.deinit();
        }

        var expired_keys = std.ArrayList([]const u8).init(self.allocator);
        defer expired_keys.deinit();

        var it = self.data.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.isExpired()) {
                try expired_keys.append(entry.key_ptr.*);
            } else {
                const key_copy = try allocator.dupe(u8, entry.key_ptr.*);
                try result.append(key_copy);
            }
        }

        // Clean up expired keys
        for (expired_keys.items) |key| {
            _ = self.deleteInternal(key);
        }

        return result.toOwnedSlice();
    }

    pub fn dbsize(self: *Store) usize {
        var count: usize = 0;
        var expired_keys = std.ArrayList([]const u8).init(self.allocator);
        defer expired_keys.deinit();

        var it = self.data.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.isExpired()) {
                expired_keys.append(entry.key_ptr.*) catch {};
            } else {
                count += 1;
            }
        }

        // Clean up expired keys
        for (expired_keys.items) |key| {
            _ = self.deleteInternal(key);
        }

        return count;
    }

    pub fn flush(self: *Store) void {
        var it = self.data.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.value);
        }
        self.data.clearRetainingCapacity();
    }

    // For persistence
    pub fn getAllEntries(self: *Store) std.StringHashMap(Entry) {
        return self.data;
    }

    pub fn loadEntry(self: *Store, key: []const u8, value: []const u8, expires_at: ?i64) !void {
        // Skip if already expired
        if (expires_at) |exp| {
            if (std.time.milliTimestamp() > exp) {
                return;
            }
        }

        const key_copy = try self.allocator.dupe(u8, key);
        errdefer self.allocator.free(key_copy);
        const value_copy = try self.allocator.dupe(u8, value);
        errdefer self.allocator.free(value_copy);

        try self.data.put(key_copy, Entry{
            .value = value_copy,
            .expires_at = expires_at,
        });
    }
};
