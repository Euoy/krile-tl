const std = @import("std");

// JSON 讀進來的
const RawSig = struct {
    pattern: []const u8,
    opcode_len: usize,
};

const RawConfig = struct {
    framework: RawSig,
    atk_stage: RawSig,
    chat: struct {
        ui_module: []const u8,
        index_start: []const u8,
        index_end: []const u8,
        text_start: []const u8,
    },
    talk: struct {
        unit_manager: []const u8,
        loaded_units_entries: []const u8,
        loaded_units_count: []const u8,
        unit_name: []const u8,
    },
};

// 實際用的
pub const Sig = struct {
    pattern: []const ?u8,
    opcode_len: usize,
};

pub const ChatOffsets = struct {
    ui_module: usize,
    index_start: usize,
    index_end: usize,
    text_start: usize,
};

pub const TalkOffsets = struct {
    unit_manager: usize,
    loaded_units_entries: usize,
    loaded_units_count: usize,
    unit_name: usize,
};

pub const Config = struct {
    framework: Sig,
    atk_stage: Sig,
    chat: ChatOffsets,
    talk: TalkOffsets,
};

pub fn parse_pattern(allocater: std.mem.Allocator, text: []const u8) ![]const ?u8 {
    var count: usize = 0;
    var count_it = std.mem.tokenizeScalar(u8, text, ' ');
    while (count_it.next() != null) count += 1;

    const parsed = try allocater.alloc(?u8, count);
    var it = std.mem.tokenizeScalar(u8, text, ' ');
    var i: usize = 0;
    while (it.next()) |tok| : (i += 1) {
        if (std.mem.eql(u8, tok, "??") or std.mem.eql(u8, tok, "**")) {
            parsed[i] = null;
        } else {
            parsed[i] = try std.fmt.parseInt(u8, tok, 16);
        }
    }
    return parsed;
}

pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Config {
    const content = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(64 * 1024));
    const json = try std.json.parseFromSlice(RawConfig, allocator, content, .{ .ignore_unknown_fields = true });
    const data = json.value;

    return .{
        .framework = .{
            .pattern = try parse_pattern(allocator, data.framework.pattern),
            .opcode_len = data.framework.opcode_len,
        },
        .atk_stage = .{
            .pattern = try parse_pattern(allocator, data.atk_stage.pattern),
            .opcode_len = data.atk_stage.opcode_len,
        },
        .chat = .{
            .ui_module = try std.fmt.parseInt(usize, data.chat.ui_module, 0),
            .index_start = try std.fmt.parseInt(usize, data.chat.index_start, 0),
            .index_end = try std.fmt.parseInt(usize, data.chat.index_end, 0),
            .text_start = try std.fmt.parseInt(usize, data.chat.text_start, 0),
        },
        .talk = .{
            .unit_manager = try std.fmt.parseInt(usize, data.talk.unit_manager, 0),
            .loaded_units_entries = try std.fmt.parseInt(usize, data.talk.loaded_units_entries, 0),
            .loaded_units_count = try std.fmt.parseInt(usize, data.talk.loaded_units_count, 0),
            .unit_name = try std.fmt.parseInt(usize, data.talk.unit_name, 0),
        },
    };
}
