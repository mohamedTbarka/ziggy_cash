const std = @import("std");
const Allocator = std.mem.Allocator;

pub const RespValue = union(enum) {
    simple_string: []const u8,
    error_msg: []const u8,
    integer: i64,
    bulk_string: ?[]const u8,
    array: ?[]RespValue,

    pub fn deinit(self: *RespValue, allocator: Allocator) void {
        switch (self.*) {
            .simple_string, .error_msg => |s| allocator.free(s),
            .bulk_string => |maybe_s| if (maybe_s) |s| allocator.free(s),
            .array => |maybe_arr| {
                if (maybe_arr) |arr| {
                    for (arr) |*item| {
                        item.deinit(allocator);
                    }
                    allocator.free(arr);
                }
            },
            .integer => {},
        }
    }
};

pub const ParseError = error{
    InvalidFormat,
    UnexpectedEof,
    InvalidLength,
    OutOfMemory,
};

pub const Parser = struct {
    data: []const u8,
    pos: usize,
    allocator: Allocator,

    pub fn init(allocator: Allocator, data: []const u8) Parser {
        return .{
            .data = data,
            .pos = 0,
            .allocator = allocator,
        };
    }

    pub fn parse(self: *Parser) ParseError!RespValue {
        if (self.pos >= self.data.len) {
            return ParseError.UnexpectedEof;
        }

        const type_byte = self.data[self.pos];
        self.pos += 1;

        return switch (type_byte) {
            '+' => self.parseSimpleString(),
            '-' => self.parseError(),
            ':' => self.parseInteger(),
            '$' => self.parseBulkString(),
            '*' => self.parseArray(),
            else => ParseError.InvalidFormat,
        };
    }

    fn parseSimpleString(self: *Parser) ParseError!RespValue {
        const line = try self.readLine();
        const copy = try self.allocator.dupe(u8, line);
        return RespValue{ .simple_string = copy };
    }

    fn parseError(self: *Parser) ParseError!RespValue {
        const line = try self.readLine();
        const copy = try self.allocator.dupe(u8, line);
        return RespValue{ .error_msg = copy };
    }

    fn parseInteger(self: *Parser) ParseError!RespValue {
        const line = try self.readLine();
        const value = std.fmt.parseInt(i64, line, 10) catch return ParseError.InvalidFormat;
        return RespValue{ .integer = value };
    }

    fn parseBulkString(self: *Parser) ParseError!RespValue {
        const len_line = try self.readLine();
        const len = std.fmt.parseInt(i64, len_line, 10) catch return ParseError.InvalidFormat;

        if (len < 0) {
            return RespValue{ .bulk_string = null };
        }

        const ulen: usize = @intCast(len);
        if (self.pos + ulen + 2 > self.data.len) {
            return ParseError.UnexpectedEof;
        }

        const str = self.data[self.pos .. self.pos + ulen];
        self.pos += ulen + 2; // skip string + \r\n

        const copy = try self.allocator.dupe(u8, str);
        return RespValue{ .bulk_string = copy };
    }

    fn parseArray(self: *Parser) ParseError!RespValue {
        const len_line = try self.readLine();
        const len = std.fmt.parseInt(i64, len_line, 10) catch return ParseError.InvalidFormat;

        if (len < 0) {
            return RespValue{ .array = null };
        }

        const ulen: usize = @intCast(len);
        const items = try self.allocator.alloc(RespValue, ulen);
        errdefer self.allocator.free(items);

        var initialized: usize = 0;
        errdefer {
            for (items[0..initialized]) |*item| {
                item.deinit(self.allocator);
            }
        }

        for (items) |*item| {
            item.* = try self.parse();
            initialized += 1;
        }

        return RespValue{ .array = items };
    }

    fn readLine(self: *Parser) ParseError![]const u8 {
        const start = self.pos;
        while (self.pos < self.data.len) {
            if (self.pos + 1 < self.data.len and
                self.data[self.pos] == '\r' and
                self.data[self.pos + 1] == '\n')
            {
                const line = self.data[start..self.pos];
                self.pos += 2;
                return line;
            }
            self.pos += 1;
        }
        return ParseError.UnexpectedEof;
    }

    pub fn bytesConsumed(self: *const Parser) usize {
        return self.pos;
    }
};

// Serializer for responses
pub fn serializeSimpleString(writer: anytype, str: []const u8) !void {
    try writer.writeByte('+');
    try writer.writeAll(str);
    try writer.writeAll("\r\n");
}

pub fn serializeError(writer: anytype, msg: []const u8) !void {
    try writer.writeByte('-');
    try writer.writeAll(msg);
    try writer.writeAll("\r\n");
}

pub fn serializeInteger(writer: anytype, value: i64) !void {
    try writer.writeByte(':');
    try std.fmt.formatInt(value, 10, .lower, .{}, writer);
    try writer.writeAll("\r\n");
}

pub fn serializeBulkString(writer: anytype, str: ?[]const u8) !void {
    if (str) |s| {
        try writer.writeByte('$');
        try std.fmt.formatInt(s.len, 10, .lower, .{}, writer);
        try writer.writeAll("\r\n");
        try writer.writeAll(s);
        try writer.writeAll("\r\n");
    } else {
        try writer.writeAll("$-1\r\n");
    }
}

pub fn serializeArray(writer: anytype, items: ?[]const []const u8) !void {
    if (items) |arr| {
        try writer.writeByte('*');
        try std.fmt.formatInt(arr.len, 10, .lower, .{}, writer);
        try writer.writeAll("\r\n");
        for (arr) |item| {
            try serializeBulkString(writer, item);
        }
    } else {
        try writer.writeAll("*-1\r\n");
    }
}
