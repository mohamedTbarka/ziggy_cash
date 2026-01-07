const std = @import("std");
const net = std.net;
const protocol = @import("protocol.zig");
const commands = @import("commands.zig");
const Store = @import("store.zig").Store;
const Allocator = std.mem.Allocator;

pub const Server = struct {
    allocator: Allocator,
    store: *Store,
    listener: ?net.Server,
    data_file: []const u8,

    pub fn init(allocator: Allocator, store: *Store, data_file: []const u8) Server {
        return .{
            .allocator = allocator,
            .store = store,
            .listener = null,
            .data_file = data_file,
        };
    }

    pub fn listen(self: *Server, port: u16) !void {
        const address = net.Address.initIp4(.{ 0, 0, 0, 0 }, port);
        self.listener = try address.listen(.{
            .reuse_address = true,
        });
        std.log.info("Ziggy Cash server listening on port {d}", .{port});
    }

    pub fn run(self: *Server) !void {
        var listener = self.listener orelse return error.NotListening;

        while (true) {
            const connection = listener.accept() catch |err| {
                std.log.err("Failed to accept connection: {}", .{err});
                continue;
            };

            self.handleConnection(connection) catch |err| {
                std.log.err("Connection error: {}", .{err});
            };
        }
    }

    fn handleConnection(self: *Server, connection: net.Server.Connection) !void {
        defer connection.stream.close();

        const client_addr = connection.address;
        std.log.info("Client connected: {}", .{client_addr});
        defer std.log.info("Client disconnected: {}", .{client_addr});

        var buffer: [64 * 1024]u8 = undefined;
        var read_pos: usize = 0;

        while (true) {
            const bytes_read = connection.stream.read(buffer[read_pos..]) catch |err| {
                if (err == error.ConnectionResetByPeer or err == error.BrokenPipe) {
                    return;
                }
                return err;
            };

            if (bytes_read == 0) {
                return; // Client disconnected
            }

            read_pos += bytes_read;

            // Try to parse and execute commands
            var consumed: usize = 0;
            while (consumed < read_pos) {
                var parser = protocol.Parser.init(self.allocator, buffer[consumed..read_pos]);
                const value = parser.parse() catch |err| {
                    if (err == protocol.ParseError.UnexpectedEof) {
                        // Need more data
                        break;
                    }
                    // Invalid protocol, send error and reset
                    const err_response = "-ERR protocol error\r\n";
                    _ = connection.stream.write(err_response) catch return;
                    consumed = read_pos;
                    break;
                };
                defer {
                    var v = value;
                    v.deinit(self.allocator);
                }

                consumed += parser.bytesConsumed();

                // Execute command
                const cmd_array = switch (value) {
                    .array => |arr| arr orelse {
                        const err_response = "-ERR empty command\r\n";
                        _ = connection.stream.write(err_response) catch return;
                        continue;
                    },
                    else => {
                        const err_response = "-ERR expected array\r\n";
                        _ = connection.stream.write(err_response) catch return;
                        continue;
                    },
                };

                var response = commands.execute(
                    self.allocator,
                    self.store,
                    cmd_array,
                    self.data_file,
                ) catch {
                    const err_response = "-ERR internal error\r\n";
                    _ = connection.stream.write(err_response) catch return;
                    continue;
                };
                defer response.deinit();

                _ = connection.stream.write(response.getResponse()) catch return;
            }

            // Move unconsumed data to start of buffer
            if (consumed > 0) {
                if (consumed < read_pos) {
                    std.mem.copyForwards(u8, &buffer, buffer[consumed..read_pos]);
                }
                read_pos -= consumed;
            }

            // Buffer overflow protection
            if (read_pos >= buffer.len) {
                const err_response = "-ERR command too large\r\n";
                _ = connection.stream.write(err_response) catch return;
                read_pos = 0;
            }
        }
    }

    pub fn deinit(self: *Server) void {
        if (self.listener) |*l| {
            l.deinit();
        }
    }
};
