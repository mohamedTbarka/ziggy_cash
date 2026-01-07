# Ziggy Cash

A simple Redis-compatible server written in Zig.

## Features

- **RESP2 Protocol** - Compatible with `redis-cli` and standard Redis clients
- **String Operations** - GET, SET, DEL
- **TTL Support** - EXPIRE, TTL, SET with EX/PX options
- **Persistence** - JSON file dump via SAVE command
- **Utility Commands** - PING, KEYS, DBSIZE, EXISTS, FLUSHDB

## Building

Requires Zig 0.13.0 or later.

```bash
zig build
```

## Running

```bash
# Default port 6379
./zig-out/bin/ziggy_cash

# Custom port
./zig-out/bin/ziggy_cash --port 6380
```

## Usage

Connect with `redis-cli`:

```bash
redis-cli -p 6379
```

### Supported Commands

| Command | Syntax | Description |
|---------|--------|-------------|
| PING | `PING [message]` | Returns PONG or echoes message |
| SET | `SET key value [EX seconds]` | Set a key with optional TTL |
| GET | `GET key` | Get a key's value |
| DEL | `DEL key [key ...]` | Delete one or more keys |
| EXPIRE | `EXPIRE key seconds` | Set TTL on existing key |
| TTL | `TTL key` | Get remaining TTL (-1 = no TTL, -2 = not found) |
| EXISTS | `EXISTS key [key ...]` | Check if keys exist |
| KEYS | `KEYS pattern` | List all keys (pattern ignored) |
| DBSIZE | `DBSIZE` | Return number of keys |
| FLUSHDB | `FLUSHDB` | Delete all keys |
| SAVE | `SAVE` | Persist data to ziggy_cash.json |

### Examples

```bash
127.0.0.1:6379> SET hello world
OK
127.0.0.1:6379> GET hello
"world"
127.0.0.1:6379> SET session abc123 EX 3600
OK
127.0.0.1:6379> TTL session
(integer) 3599
127.0.0.1:6379> EXPIRE hello 60
(integer) 1
127.0.0.1:6379> KEYS *
1) "hello"
2) "session"
127.0.0.1:6379> SAVE
OK
```

## Architecture

```
src/
├── main.zig        # Entry point, CLI parsing
├── server.zig      # TCP server, connection handling
├── protocol.zig    # RESP parser/serializer
├── store.zig       # Key-value store with TTL
├── commands.zig    # Command dispatcher
└── persistence.zig # JSON save/load
```

## Persistence

Data is saved to `ziggy_cash.json` when the `SAVE` command is issued. On startup, the server automatically loads data from this file if it exists.

## License

MIT
